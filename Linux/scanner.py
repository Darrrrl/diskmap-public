"""Read-only, same-device disk accounting for Diskmap."""
import heapq
import os
import stat
from dataclasses import dataclass
from threading import Event


@dataclass(slots=True)
class Item:
    path: str
    folder: bool
    allocated: int = 0
    logical: int = 0
    children: list | None = None
    modified: float = 0  # newest change here or below
    key: tuple = ()  # device and inode, to notice swapped folders later
    parent_key: tuple = ()
    incomplete: bool = False

    @property
    def name(self):
        return os.path.basename(self.path) or "/"


class Cancelled(Exception):
    pass


def scan(path, stop: Event, progress=lambda count: None):
    root = Item(os.path.abspath(path), True, children=[])
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    links = set()
    seen = set()
    count = skipped = 0
    # Keep one descriptor per ancestor. Never reopen a discovered directory
    # through its absolute path, even if a parent is renamed mid-scan.
    stack = []

    def enter(node, fd):
        try:
            meta = os.fstat(fd)
            key = meta.st_dev, meta.st_ino
            if key in seen or (stack and meta.st_dev != device):
                return False
            entries = sorted(os.listdir(fd))
            seen.add(key)
            node.key, node.modified = key, meta.st_mtime
            node.parent_key = stack[-1][0].key if stack else ()
            stack.append((node, fd, iter(entries)))
            fd = None
            return True
        finally:
            if fd is not None:
                os.close(fd)

    try:
        enter(root, os.open(root.path, flags))
        device = os.fstat(stack[0][1]).st_dev
        while stack:
            if stop.is_set():
                raise Cancelled
            parent, fd, entries = stack[-1]
            name = next(entries, None)
            if name is None:
                stack.pop()
                os.close(fd)
                parent.children.sort(key=lambda child: -child.allocated)
                if stack:
                    ancestor = stack[-1][0]
                    ancestor.allocated += parent.allocated
                    ancestor.logical += parent.logical
                    ancestor.modified = max(ancestor.modified, parent.modified)
                    ancestor.incomplete |= parent.incomplete
                continue
            count += 1
            if count % 1024 == 0:
                progress(count)
            try:
                meta = os.stat(name, dir_fd=fd, follow_symlinks=False)
                full = os.path.join(parent.path, name)
                if meta.st_dev != device:
                    skipped += 1
                    parent.incomplete = True
                elif stat.S_ISDIR(meta.st_mode):
                    folder = Item(full, True, children=[])
                    if enter(folder, os.open(name, flags, dir_fd=fd)):
                        parent.children.append(folder)
                    else:
                        skipped += 1
                        parent.incomplete = True
                elif stat.S_ISREG(meta.st_mode):
                    if meta.st_nlink > 1:
                        key = meta.st_dev, meta.st_ino
                        if key in links:
                            skipped += 1
                            continue
                        links.add(key)
                    item = Item(full, False, meta.st_blocks * 512, meta.st_size, modified=meta.st_mtime)
                    parent.children.append(item)
                    parent.allocated += item.allocated
                    parent.logical += item.logical
                    parent.modified = max(parent.modified, item.modified)
                else:
                    skipped += 1
            except OSError:
                skipped += 1
                parent.incomplete = True
    finally:
        for _, fd, _ in stack:
            os.close(fd)
    return root, count, skipped


def largest(root, query, limit=200, kind=None, size=0, before=None):
    """kind: "files", "folders" or None, which means files, plus folders once there is a query."""
    needle = query.casefold()

    def matches():
        pending = [root]
        while pending:
            for item in pending.pop().children:
                if item.folder:
                    pending.append(item)
                wanted = item.folder == (kind == "folders") if kind else (needle or not item.folder)
                if wanted and needle in item.name.casefold() and item.allocated >= size and (
                        before is None or item.modified <= before):
                    yield item

    return heapq.nlargest(limit, matches(), key=lambda item: item.allocated)


def tiles(items, x, y, width, height):
    """Split the longer axis near half the allocated space."""
    if not items or width < 1 or height < 1:
        return
    if len(items) == 1:
        yield items[0], x, y, width, height
        return
    total = sum(item.allocated for item in items)
    if not total:
        return
    left = 0
    for index, item in enumerate(items, 1):
        left += item.allocated
        if left * 2 >= total:
            break
    if width >= height:
        split = width * left / total
        yield from tiles(items[:index], x, y, split, height)
        yield from tiles(items[index:], x + split, y, width - split, height)
    else:
        split = height * left / total
        yield from tiles(items[:index], x, y, width, split)
        yield from tiles(items[index:], x, y + split, width, height - split)
