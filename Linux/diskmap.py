#!/usr/bin/python3 -I
import os
import sys
import threading
from pathlib import Path

import gi
gi.require_version("Gtk", "3.0")
from gi.repository import Gdk, Gio, GLib, Gtk, Pango, PangoCairo

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
from scanner import Cancelled, largest, scan, tiles


def size(value):
    return GLib.format_size_full(value, GLib.FormatSizeFlags.IEC_UNITS)


def display(text):
    return text.encode("utf8", "backslashreplace").decode().replace("\n", "\\n")


class Window(Gtk.Window):
    def __init__(self):
        super().__init__(title="Diskmap")
        self.set_default_size(1020, 650)
        self.set_border_width(12)
        self.stop = threading.Event()
        self.connect("destroy", self.close_app)
        self.root = self.current = None
        self.rectangles = []
        self.folders = {}
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10)
        self.add(box)
        bar = Gtk.Box(spacing=8)
        box.pack_start(bar, False, False, 0)

        def button(label, action, enabled=False):
            widget = Gtk.Button(label=label, sensitive=enabled)
            widget.connect("clicked", lambda _: action())
            bar.pack_start(widget, False, False, 0)
            return widget

        self.choose = button("Scan folder…", self.pick, True)
        self.cancel = button("Cancel", self.stop.set)
        self.refresh = button("Rescan", lambda: self.start(self.root.path))
        self.up = button("Up", lambda: self.visit(self.folders[os.path.dirname(self.current.path)]))
        self.open = button("Show in Files", self.reveal)
        self.search = Gtk.SearchEntry(placeholder_text="Search this folder and below")
        self.search.connect("search-changed", lambda _: self.populate())
        bar.pack_end(self.search, True, True, 0)
        self.summary = Gtk.Label(xalign=0, ellipsize=Pango.EllipsizeMode.MIDDLE)
        box.pack_start(self.summary, False, False, 0)
        pane = Gtk.Paned()
        pane.set_position(620)
        box.pack_start(pane, True, True, 0)
        self.map = Gtk.DrawingArea()
        self.map.add_events(Gdk.EventMask.BUTTON_PRESS_MASK | Gdk.EventMask.POINTER_MOTION_MASK)
        self.map.connect("draw", self.draw)
        self.map.connect("button-press-event", self.point)
        self.map.connect("motion-notify-event", self.point)
        pane.pack1(self.map, True, True)
        self.rows = Gtk.ListStore(str, str, object)
        view = Gtk.TreeView(model=self.rows)
        self.column = Gtk.TreeViewColumn("Largest files", Gtk.CellRendererText(
            ellipsize=Pango.EllipsizeMode.MIDDLE), text=0)
        self.column.set_expand(True)
        self.column.set_sizing(Gtk.TreeViewColumnSizing.FIXED)
        view.append_column(self.column)
        view.append_column(Gtk.TreeViewColumn("On disk", Gtk.CellRendererText(), text=1))
        view.connect("row-activated", lambda _, path, col: self.activate(self.rows[path][2]))
        view.get_selection().connect("changed", self.select)
        scroll = Gtk.ScrolledWindow()
        scroll.add(view)
        pane.pack2(scroll, False, True)
        self.detail = Gtk.Label(xalign=0, selectable=True, ellipsize=Pango.EllipsizeMode.MIDDLE)
        self.status = Gtk.Label(label="Choose a folder to see what takes up space.", xalign=0)
        for label in (self.detail, self.status):
            box.pack_start(label, False, False, 0)

    def close_app(self, *_):
        self.stop.set()
        if Gtk.main_level():
            Gtk.main_quit()

    def pick(self):
        dialog = Gtk.FileChooserDialog(title="Scan folder", transient_for=self,
                                       action=Gtk.FileChooserAction.SELECT_FOLDER)
        dialog.set_local_only(True)
        dialog.add_buttons("Cancel", Gtk.ResponseType.CANCEL, "Scan", Gtk.ResponseType.OK)
        if dialog.run() == Gtk.ResponseType.OK:
            self.start(dialog.get_filename())
        dialog.destroy()

    def start(self, path):
        self.cancel.set_sensitive(True)
        self.choose.set_sensitive(False)
        self.refresh.set_sensitive(False)
        self.stop.clear()
        self.status.set_text("Scanning…")

        def worker():
            try:
                result = scan(path, self.stop, lambda n: GLib.idle_add(
                    self.status.set_text, f"Scanning… {n:,} entries"))
                GLib.idle_add(self.finish, result, "")
            except Cancelled:
                GLib.idle_add(self.finish, None, "Scan cancelled")
            except OSError as error:
                GLib.idle_add(self.finish, None, display(str(error)))

        threading.Thread(target=worker, daemon=True).start()

    def finish(self, result, message):
        self.cancel.set_sensitive(False)
        self.choose.set_sensitive(True)
        if result:
            self.root, count, skipped = result
            self.folders = {}
            pending = [self.root]
            while pending:
                node = pending.pop()
                self.folders[node.path] = node
                pending.extend(child for child in node.children if child.folder)
            self.visit(self.root)
            message = f"{count:,} entries · {skipped:,} skipped · Click a folder to zoom in"
        self.status.set_text(message)
        self.refresh.set_sensitive(self.root is not None)

    def visit(self, node):
        self.current = node
        self.up.set_sensitive(node is not self.root)
        self.summary.set_text(f"{display(node.path)}    ·    {size(node.allocated)} on disk    ·    {size(node.logical)} logical")
        self.rectangles.clear()
        self.map.queue_draw()
        self.populate()

    def populate(self):
        if not self.current:
            return
        self.rows.clear()
        self.describe(self.current)
        query = self.search.get_text().strip()
        self.column.set_title("Matches (top 200)" if query else "Largest files (top 200)")
        for item in largest(self.current, query):
            path = os.path.relpath(item.path, self.current.path)
            self.rows.append([display(path) + ("/" if item.folder else ""), size(item.allocated), item])

    def describe(self, node):
        self.selected = node
        self.open.set_sensitive(True)
        self.detail.set_text(f"{display(node.path)}    ·    {size(node.allocated)} on disk    ·    {size(node.logical)} logical")

    def reveal(self):
        path = self.selected.path if self.selected.folder else os.path.dirname(self.selected.path)
        try:
            Gio.AppInfo.launch_default_for_uri(Path(path).as_uri(), None)
        except GLib.Error as error:
            self.status.set_text(error.message)

    def select(self, selection):
        model, row = selection.get_selected()
        if row is not None:
            self.describe(model[row][2])

    def activate(self, node):
        if node.folder:
            self.visit(node)
        else:
            self.describe(node)

    def point(self, widget, event):
        for node, x, y, w, h in self.rectangles:
            if x <= event.x < x+w and y <= event.y < y+h:
                if event.type == Gdk.EventType.BUTTON_PRESS:
                    self.activate(node)
                else:
                    widget.set_tooltip_text(display(node.name) + " · " + size(node.allocated))
                return

    def draw(self, widget, cr):
        if not self.current:
            return
        width, height = widget.get_allocated_width(), widget.get_allocated_height()
        items = [item for item in self.current.children if item.allocated]
        self.rectangles = list(tiles(items, 0, 0, width, height))
        if not items:
            Gtk.render_layout(widget.get_style_context(), cr, 10, 10,
                              widget.create_pango_layout("No allocated files here"))
        for index, (node, x, y, w, h) in enumerate(self.rectangles):
            shade = (index % 4) * .045
            cr.set_source_rgb(*((.05, .32+shade, .39) if node.folder else (.26+shade, .26, .57)))
            cr.rectangle(x, y, max(0, w-1), max(0, h-1))
            cr.fill()
            if w > 55 and h > 32:
                label = display(node.name) + ("/" if node.folder else "")
                if h > 55:
                    label += "\n" + size(node.allocated)
                layout = widget.create_pango_layout(label)
                layout.set_width(int(w-16) * Pango.SCALE)
                layout.set_ellipsize(Pango.EllipsizeMode.END)
                cr.save()
                cr.rectangle(x, y, w-1, h-1)
                cr.clip()
                cr.set_source_rgb(1, 1, 1)
                cr.move_to(x+8, y+6)
                PangoCairo.show_layout(cr, layout)
                cr.restore()


if __name__ == "__main__":
    window = Window()
    window.show_all()
    Gtk.main()
