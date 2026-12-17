import os
import tempfile
import unittest
from pathlib import Path
from threading import Event

from scanner import Cancelled, largest, scan, tiles


class Tests(unittest.TestCase):
    def test_accounting(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            folder = root / "child"
            folder.mkdir()
            file = folder / "Data"
            file.write_bytes(b"a" * 8192)
            os.link(file, root / "link")
            (folder / "loop").symlink_to(root)
            sparse = root / "sparse"
            with sparse.open("wb") as stream:
                stream.truncate(2**30)
            tree, count, skipped = scan(tmp, Event())
            self.assertEqual((count, skipped), (5, 2))
            self.assertEqual(tree.logical, 8192 + 2**30)
            self.assertEqual(tree.allocated, 512 * (file.stat().st_blocks + sparse.stat().st_blocks))
            self.assertEqual(largest(tree, "data")[0].path, str(file))
            self.assertEqual(len(largest(tree, "")), 2)
            with self.assertRaises(OSError):
                scan(folder / "loop", Event())
            stop = Event()
            stop.set()
            with self.assertRaises(Cancelled):
                scan(tmp, stop)

    def test_map(self):
        from scanner import Item
        nodes = [Item(str(n), False, n) for n in (6, 3, 1)]
        for node, x, y, w, h in tiles(nodes, 0, 0, 200, 100):
            self.assertAlmostEqual(w*h, node.allocated * 2000)
        self.assertEqual(len(list(tiles(nodes, 0, 0, 200, 100))), 3)


if __name__ == "__main__":
    unittest.main()
