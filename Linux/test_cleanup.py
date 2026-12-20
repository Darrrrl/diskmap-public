"""Cleanup rules, refusals, Trash and undo. Everything happens in a temporary home folder."""
import os
import subprocess
import tempfile
import time
import unittest
from pathlib import Path
from threading import Event
from urllib.parse import unquote

import cleanup
from scanner import scan


class Tests(unittest.TestCase):
    def setUp(self):
        os.environ.pop("XDG_DATA_HOME", None)
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.home = Path(os.path.realpath(temporary.name)) / "home"
        self.home.mkdir()
        self.trash = self.home / ".local/share/Trash"

    def write(self, *paths, text="x" * 5000):
        for path in paths:
            file = self.home / path
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text(text)

    def find(self, below="", **options):
        tree, _, _ = scan(self.home / below, Event())
        return {os.path.relpath(f.item.path, self.home): f for f in cleanup.find(tree, str(self.home), **options)}

    def git(self, *args):
        subprocess.run(["git", "-C", self.home / "repo", "-c", "user.name=t", "-c", "user.email=t@example.invalid", *args],
                       check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def test_rules(self):
        self.write("web/package.json", "web/node_modules/a/package.json", "web/node_modules/a/node_modules/b/x",
                   "rust/Cargo.toml", "rust/target/debug/x", "net/App.csproj", "net/bin/x", "net/obj/x",
                   "gradle/build.gradle.kts", "gradle/build/x", "py/__pycache__/a.pyc", ".npm/_cacache/x",
                   ".cache/app/x", ".cache/huggingface/x",
                   "wrong/node_modules/x", "wrong/target/debug/x", "wrong/bin/x", "wrong/build/x",
                   "wrong/__pycache__/mine.txt", "rust2/Cargo.toml", "rust2/target/photos/x",
                   ".local/share/Trash/files/old/package.json", ".local/share/Trash/files/old/node_modules/x")
        found = self.find()
        self.assertEqual({path for path, f in found.items() if f.movable},
                         {"web/node_modules", "rust/target", "net/bin", "net/obj", "gradle/build", "py/__pycache__",
                          ".npm/_cacache", ".cache/app"})
        self.assertEqual({path for path, f in found.items() if not f.movable}, {".cache/huggingface"})

    def test_protected(self):
        self.write("package.json", "node_modules/x", "../other/package.json", "../other/node_modules/x")
        tree, _, _ = scan(self.home.parent, Event())
        found = cleanup.find(tree, str(self.home))
        self.assertEqual([f.movable for f in found], [False, False])
        for finding in found:
            finding.movable = True
            with self.assertRaises(cleanup.Refused):
                cleanup.move(finding, str(self.home))
        self.assertTrue((self.home / "node_modules/x").exists() and (self.home / "../other/node_modules/x").exists())

    def test_move_and_restore(self):
        self.write("a b%ü/package.json", "a b%ü/node_modules/lib/x", "a b%ü/keep", "two/package.json", "two/node_modules/y")
        (self.home / "a b%ü/node_modules/link").symlink_to(self.home / "a b%ü/keep")
        found = self.find()
        one = cleanup.move(found["a b%ü/node_modules"], str(self.home))
        two = cleanup.move(found["two/node_modules"], str(self.home))
        self.assertFalse((self.home / "a b%ü/node_modules").exists())
        self.assertTrue((self.home / "a b%ü/keep").exists())
        self.assertEqual({p.name for p in (self.trash / "files").iterdir()}, {"node_modules", "node_modules.2"})
        lines = Path(one.info).read_text().splitlines()
        self.assertEqual((lines[0], unquote(lines[1])), ("[Trash Info]", f"Path={self.home}/a b%ü/node_modules"))
        time.strptime(lines[2], "DeletionDate=%Y-%m-%dT%H:%M:%S")

        self.write("a b%ü/node_modules/new")
        with self.assertRaises(cleanup.Refused):
            cleanup.restore(one)
        self.assertTrue((self.home / "a b%ü/node_modules/new").exists() and Path(one.stored, "lib/x").exists())
        os.rename(self.home / "a b%ü/node_modules", self.home / "aside")
        cleanup.restore(one)
        cleanup.restore(two)
        self.assertEqual((self.home / "a b%ü/node_modules/lib/x").read_text(), "x" * 5000)
        self.assertEqual([*(self.trash / "files").iterdir(), *(self.trash / "info").iterdir()], [])

    def test_refuses_changes(self):
        self.write("web/package.json", "web/node_modules/x")
        modules = self.home / "web/node_modules"

        def refused():
            with self.assertRaises(cleanup.Refused):
                cleanup.move(finding, str(self.home))
            self.assertTrue(modules.exists())

        finding = self.find()["web/node_modules"]
        os.utime(modules, (time.time() + 60,) * 2)
        refused()
        finding = self.find()["web/node_modules"]
        os.rename(modules, self.home / "web/real")
        self.write("web/node_modules/x")
        refused()
        finding = self.find()["web/node_modules"]
        os.rename(self.home / "web", self.home / "moved")
        (self.home / "web").symlink_to(self.home / "moved")
        refused()
        self.assertFalse((self.trash / "files").exists() and any((self.trash / "files").iterdir()))

    def test_refuses_linked_trash(self):
        self.write("web/package.json", "web/node_modules/x")
        self.trash.parent.mkdir(parents=True)
        (self.home / "elsewhere").mkdir()
        self.trash.symlink_to(self.home / "elsewhere")
        with self.assertRaises(cleanup.Refused):
            cleanup.move(self.find()["web/node_modules"], str(self.home))
        self.assertTrue((self.home / "web/node_modules/x").exists())

    def test_git(self):
        later = time.time() + 100 * cleanup.DAY
        self.write("plain/package.json", "repo/package.json", "repo/node_modules/x")
        remote = self.home / "remote.git"
        subprocess.run(["git", "init", "-q", "--bare", remote], check=True)
        self.git("init", "-q")
        self.git("add", "package.json")
        self.git("commit", "-q", "-m", "one")
        state = lambda: self.find("repo", now=later)["repo"].detail
        self.assertEqual(state(), "Uncommitted changes, possibly unpushed commits")
        self.write("repo/.gitignore", text="node_modules\n")
        self.git("add", ".gitignore")
        self.git("commit", "-q", "-m", "two")
        self.assertEqual(state(), "Clean worktree, possibly unpushed commits")
        self.git("remote", "add", "origin", str(remote))
        self.git("push", "-q", "origin", "HEAD:main")
        self.assertEqual(state(), "Clean worktree, no local-only commits found")
        old = self.find(now=later)
        self.assertEqual(old["plain"].detail, "No Git repository at the project root")
        self.assertFalse(old["plain"].movable or old["repo"].movable)
        self.assertNotIn("repo", self.find())

        # A filter could run a program, so Diskmap must not ask Git for the status.
        marker = self.home / "ran"
        self.git("config", "filter.evil.clean", f"touch {marker}")
        self.write("repo/.gitattributes", text="* filter=evil\n")
        self.assertEqual(state(), "Git status unavailable. Check it yourself")
        self.assertFalse(marker.exists())

        self.git("add", "-f", "node_modules/x")
        with self.assertRaises(cleanup.Refused):
            cleanup.move(self.find()["repo/node_modules"], str(self.home))
        self.assertTrue((self.home / "repo/node_modules/x").exists())


if __name__ == "__main__":
    unittest.main()
