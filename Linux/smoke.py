"""Exercise the installed package with a virtual display."""
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, "/usr/share/diskmap")
from diskmap import Gtk, Window

errors = []
sys.excepthook = lambda *exc: errors.append(exc)
with tempfile.TemporaryDirectory() as tmp:
    folder = Path(tmp) / "folder"
    folder.mkdir()
    (folder / "test.txt").write_text("hello")
    app = Window()
    app.show_all()
    app.start(tmp)
    deadline = time.monotonic() + 10
    while not app.rectangles and time.monotonic() < deadline and not errors:
        Gtk.main_iteration_do(False)
        time.sleep(.01)
    if errors:
        raise errors[0][1]
    assert len(app.rectangles) == 1 and len(app.rows) == 1
    app.activate(app.rectangles[0][0])
    assert app.current.path == str(folder)
    app.up.clicked()
    assert app.current == app.root
    app.search.set_text("TEST")
    app.populate()
    assert app.rows[0][2].name == "test.txt"
    app.destroy()
    assert not errors, errors
