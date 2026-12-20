"""Find rebuildable folders and old projects, and move chosen folders to the Trash.

Moves are plain renames into the home Trash (FreeDesktop Trash specification 1.0).
Nothing here copies, overwrites or deletes user files.
"""
import ctypes
import errno
import os
import subprocess
import time
from dataclasses import dataclass
from urllib.parse import quote

DAY = 86400
MARKERS = {".git", "cargo.toml", "package.json", "go.mod", "pyproject.toml", "package.swift", "cmakelists.txt"}
DOTNET = (".csproj", ".vbproj", ".fsproj")
MODELS = {"huggingface", "lm-studio"}
libc = ctypes.CDLL(None, use_errno=True)


class Refused(Exception):
    """The move or restore did not happen."""


@dataclass
class Finding:
    item: object
    kind: str
    detail: str
    movable: bool


def has(folder, name, directory=False):
    return any(child.name == name and child.folder == directory for child in folder.children)


def ends(folder, *endings):
    return any(not child.folder and child.name.lower().endswith(endings) for child in folder.children)


def gradle(folder):
    return any(not c.folder and c.name.startswith(("build.gradle", "settings.gradle")) for c in folder.children)


def rule(item, parent, home):
    """Why this folder can be rebuilt, or None."""
    name = item.name
    if not item.folder or parent is None:
        return None
    if name == "node_modules" and has(parent, "package.json"):
        return "JavaScript packages. Your package manager installs them again."
    if name == "target" and has(parent, "Cargo.toml") and (
            has(item, "CACHEDIR.TAG") or has(item, "debug", True) or has(item, "release", True)):
        return "Rust build output. Cargo builds it again."
    if name in ("bin", "obj") and ends(parent, *DOTNET):
        return ".NET build output. The next build makes it again."
    if name in ("build", ".gradle") and gradle(parent):
        return "Gradle build output. Gradle builds it again."
    if name == "__pycache__" and item.children and all(not c.folder and c.name.endswith(".pyc") for c in item.children):
        return "Python bytecode. Python makes it again."
    if item.path == os.path.join(home, ".npm", "_cacache"):
        return "npm download cache. Packages may download again."
    if parent.path == os.path.join(home, ".cache"):
        if name in MODELS:
            return "AI models. Remove them in the app that downloaded them."
        return "App cache. Quit the app first. It fills the cache again."
    return None


def project(folder):
    return any(c.name.lower() in MARKERS for c in folder.children) or ends(folder, *DOTNET, ".sln") or gradle(folder)


def protected(item, home):
    """Why a folder must stay where it is, or None."""
    relative = os.path.relpath(item.path, home)
    parts = relative.split(os.sep)
    if parts[0] == "..":
        return "outside your home folder"
    if len(parts) < 2 or ".git" in parts or item.path.startswith(trash_folder(home) + os.sep):
        return "protected location"
    if parts[0] == ".cache" and len(parts) == 2 and parts[1] in MODELS:
        return "may hold models that exist only here"
    if item.incomplete:
        return "some contents could not be scanned"
    return None


def git(folder, *args):
    """Run Git offline, without hooks, filters or user configuration."""
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    env.update(GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1", GIT_NO_LAZY_FETCH="1",
               GIT_TERMINAL_PROMPT="0", GIT_ALLOW_PROTOCOL="", GIT_OPTIONAL_LOCKS="0", LC_ALL="C")
    done = subprocess.run(["git", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-C", folder, *args],
                          env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=15)
    if done.returncode:
        raise OSError("git failed")
    return done.stdout


UNSAFE = (b"include", b"filter.", b"core.worktree", b"extensions.", b"alternaterefscommand")


def git_state(item):
    if not (has(item, ".git", True) or has(item, ".git")):
        return "No Git repository at the project root"
    unknown = "Git status unavailable. Check it yourself"
    config = os.path.join(item.path, ".git", "config")
    if not os.path.isfile(config) or os.path.exists(os.path.join(item.path, ".git", "commondir")):
        return unknown
    try:
        keys = git(item.path, "config", "--file", config, "--no-includes", "--name-only", "--list").lower()
        if any(key in keys for key in UNSAFE):
            return unknown
        dirty = git(item.path, "status", "--porcelain", "--ignore-submodules=all")
        local = git(item.path, "rev-list", "--max-count=1", "HEAD", "--branches", "--not", "--remotes")
    except (OSError, subprocess.SubprocessError):
        return unknown
    return ("Uncommitted changes" if dirty else "Clean worktree") + (
        ", possibly unpushed commits" if local else ", no local-only commits found")


def tracked(path):
    """True when Git tracks files in the folder, or when a repository above it cannot be checked."""
    above = os.path.dirname(path)
    while not os.path.lexists(os.path.join(above, ".git")):
        if above == "/":
            return False
        above = os.path.dirname(above)
    try:
        return bool(git(above, "ls-files", "-z", "--", os.path.relpath(path, above)))
    except (OSError, subprocess.SubprocessError):
        return True


def find(root, home, now=None, stop=None):
    now = now or time.time()
    trash = trash_folder(home)
    found = []
    pending = [(root, None, False)]
    while pending:
        item, parent, nested = pending.pop()
        if stop and stop.is_set():
            return []
        if not item.folder or item.name == ".git" or item.path == trash:
            continue
        reason = rule(item, parent, home)
        if reason:
            if item.allocated:
                why = protected(item, home)
                found.append(Finding(item, "Developer files" if parent.path != os.path.join(home, ".cache") else "Caches",
                                     f"Review only: {why}. {reason}" if why else reason, why is None))
            continue
        if not nested and project(item):
            nested = True
            if item.modified <= now - 90 * DAY:
                found.append(Finding(item, "Old projects", git_state(item), False))
        pending.extend((child, item, nested) for child in item.children if child.folder)
    return sorted(found, key=lambda f: -f.item.allocated)


# ---------- Trash ----------

@dataclass
class Receipt:
    item: object
    stored: str
    info: str


def trash_folder(home):
    data = os.environ.get("XDG_DATA_HOME", "")
    return os.path.join(data if os.path.isabs(data) else os.path.join(home, ".local", "share"), "Trash")


def rename(old, new):
    """Rename that fails instead of replacing anything at the destination."""
    if libc.renameat2(-100, os.fsencode(old), -100, os.fsencode(new), 1):  # AT_FDCWD, RENAME_NOREPLACE
        code = ctypes.get_errno()
        raise OSError(code, os.strerror(code), old)


def identity(path):
    meta = os.lstat(path)
    return meta.st_dev, meta.st_ino


def check_parent(item):
    above = os.path.dirname(item.path)
    if os.path.realpath(above) != above or identity(above) != item.parent_key:
        raise Refused("The folder around it changed. Scan again first.")


def move(finding, home):
    item = finding.item
    if not finding.movable or protected(item, home):
        raise Refused("This folder is review only.")
    try:
        check_parent(item)
        meta = os.lstat(item.path)
        if (meta.st_dev, meta.st_ino) != item.key or meta.st_mtime > item.modified:
            raise Refused("The folder changed. Scan again first.")
        if tracked(item.path):
            raise Refused("Git tracks files in this folder, or its status could not be checked.")
        trash = trash_folder(home)
        files, infos = os.path.join(trash, "files"), os.path.join(trash, "info")
        for folder in (trash, files, infos):
            os.makedirs(folder, mode=0o700, exist_ok=True)
            if os.path.islink(folder):
                raise Refused("The Trash folder is a link.")
        if os.stat(files).st_dev != meta.st_dev:
            raise Refused("This drive has no Trash that Diskmap can use.")
        text = "[Trash Info]\nPath={}\nDeletionDate={}\n".format(
            quote(os.fsencode(item.path)), time.strftime("%Y-%m-%dT%H:%M:%S"))
        for number in range(1, 10000):
            name = item.name if number == 1 else f"{item.name}.{number}"
            info, stored = os.path.join(infos, name + ".trashinfo"), os.path.join(files, name)
            try:
                with open(info, "x", encoding="ascii") as stream:
                    stream.write(text)
            except FileExistsError:
                continue
            try:
                rename(item.path, stored)
            except OSError as error:
                os.unlink(info)
                if error.errno == errno.EEXIST:
                    continue
                raise
            return Receipt(item, stored, info)
        raise Refused("The Trash has too many folders with this name.")
    except OSError as error:
        raise Refused(error.strerror or str(error)) from error


def restore(receipt):
    try:
        check_parent(receipt.item)
        if identity(receipt.stored) != receipt.item.key:
            raise Refused("The folder in the Trash is not the one that was moved.")
        rename(receipt.stored, receipt.item.path)
    except FileExistsError as error:
        raise Refused("Something new is in its place. Move that aside first.") from error
    except OSError as error:
        raise Refused(error.strerror or str(error)) from error
    try:
        os.unlink(receipt.info)
    except OSError:
        pass  # The folder is back. A leftover note in the Trash is harmless.
