"""Exercise the installed package with a virtual display. Optional argument: folder for screenshots."""
import os
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, "/usr/share/diskmap")
from diskmap import Gtk, Window
from gi.repository import Gdk, GLib

errors = []
sys.excepthook = lambda *exc: errors.append(exc)
shots = Path(sys.argv[1]) if len(sys.argv) > 1 else None


def shot(window, name):
    if shots:
        shots.mkdir(exist_ok=True)
        width, height = window.get_size()
        Gdk.pixbuf_get_from_window(window.get_window(), 0, 0, width, height).savev(str(shots / name), "png", [], [])


def until(done):
    deadline = time.monotonic() + 10
    while not done() and time.monotonic() < deadline and not errors:
        Gtk.main_iteration_do(False)
        time.sleep(.01)
    if errors:
        raise errors[0][1].with_traceback(errors[0][2])
    assert done()


def views(widget, kind):
    found = [widget] if isinstance(widget, kind) else []
    for child in widget.get_children() if isinstance(widget, Gtk.Container) else []:
        found += views(child, kind)
    return found


def answer(accept):
    """Act as the person at the two cleanup dialogs."""
    seen = []

    def step():
        dialogs = {d.get_title(): d for d in Gtk.Window.list_toplevels() if isinstance(d, Gtk.Dialog) and d.get_visible()}
        if "Move to Trash" in dialogs:
            dialog = dialogs["Move to Trash"]
            buffer = views(dialog, Gtk.TextView)[0].get_buffer()
            seen.append(buffer.get_text(buffer.get_start_iter(), buffer.get_end_iter(), False))
            shot(dialog, "confirm.png")
            dialog.response(Gtk.ResponseType.OK if accept else Gtk.ResponseType.CANCEL)
            return False
        if "Clean up" in dialogs and not seen:
            dialog = dialogs["Clean up"]
            view = views(dialog, Gtk.TreeView)[0]
            toggle = view.get_column(0).get_cells()[0]
            rows = view.get_model()
            for index in range(len(rows)):
                toggle.emit("toggled", str(index))
            seen.append([(row[0], row[4]) for row in rows])
            GLib.timeout_add(300, lambda: (shot(dialog, "cleanup.png"), dialog.response(Gtk.ResponseType.OK))[0])
        return True

    GLib.timeout_add(100, step)
    return seen


with tempfile.TemporaryDirectory() as tmp:
    tmp = os.path.realpath(tmp)
    os.environ["HOME"] = tmp
    os.environ.pop("XDG_DATA_HOME", None)
    folder = Path(tmp) / "folder"
    modules = folder / "node_modules"
    modules.mkdir(parents=True)
    (folder / "test.txt").write_text("hello")
    app = Window()
    app.show_all()
    app.start(tmp)
    until(lambda: app.rectangles)
    assert len(app.rectangles) == 1 and len(app.rows) == 1
    app.activate(app.rectangles[0][0])
    assert app.current.path == str(folder)
    app.up.clicked()
    assert app.current == app.root
    app.search.set_text("TEST")
    app.populate()
    assert app.rows[0][2].name == "test.txt"
    app.search.set_text("")
    kind, smallest, _ = (combo for combo, _ in app.filters)
    kind.set_active(2)
    assert [row[2].name for row in app.rows][0] == "folder"
    smallest.set_active(1)
    assert len(app.rows) == 0
    kind.set_active(0)
    smallest.set_active(0)

    # Clean up: cancel first, then move, then undo.
    (folder / "package.json").write_text("{}")
    (modules / "lib.js").write_bytes(b"x" * 300_000)
    (Path(tmp) / "package.json").write_text("{}")
    (Path(tmp) / "node_modules").mkdir()
    (Path(tmp) / "node_modules" / "x").write_text("protected")
    app.refresh.clicked()
    until(lambda: app.clean.get_sensitive() and len(app.root.children) == 3)
    assert not app.undo.get_sensitive()
    shot(app, "map.png")
    seen = answer(False)
    app.clean.clicked()
    until(lambda: len(seen) == 2 and app.clean.get_sensitive())
    assert [row[0] for row in seen[0]] == [True, False], seen
    assert "folder/node_modules" in seen[1] and len(seen[1].splitlines()) == 1, seen
    assert modules.exists()
    seen = answer(True)
    app.clean.clicked()
    until(lambda: not modules.exists() and app.undo.get_sensitive())
    assert (Path(tmp) / ".local/share/Trash/files/node_modules/lib.js").exists()
    assert (Path(tmp) / "node_modules/x").exists()
    app.undo.clicked()
    until(lambda: app.clean.get_sensitive())
    assert (modules / "lib.js").stat().st_size == 300_000 and not app.undo.get_sensitive()
    app.destroy()
    assert not errors, errors
print("smoke passed")
