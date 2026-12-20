#!/usr/bin/python3 -I
import os
import sys
import threading
import time
from pathlib import Path

import gi
gi.require_version("Gtk", "3.0")
from gi.repository import Gdk, Gio, GLib, Gtk, Pango, PangoCairo

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import cleanup
from scanner import Cancelled, largest, scan, tiles

KINDS = {"Any kind": None, "Files": "files", "Folders": "folders"}
SIZES = {"Any size": 0, "10 MiB or more": 10 << 20, "100 MiB or more": 100 << 20, "1 GiB or more": 1 << 30}
AGES = {"Any age": None, "Unchanged for 30 days": 30, "Unchanged for 90 days": 90, "Unchanged for a year": 365}


def size(value):
    return GLib.format_size_full(value, GLib.FormatSizeFlags.IEC_UNITS)


def display(text):
    return text.encode("utf8", "backslashreplace").decode().replace("\n", "\\n")


class Window(Gtk.Window):
    def __init__(self):
        super().__init__(title="Diskmap")
        self.set_default_size(1160, 680)
        self.home = os.path.realpath(os.path.expanduser("~"))
        self.receipts = []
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
        self.clean = button("Clean up…", self.review)
        self.undo = button("Undo", self.put_back)
        self.filters = []
        for options in (KINDS, SIZES, AGES):
            combo = Gtk.ComboBoxText()
            for label in options:
                combo.append_text(label)
            combo.set_active(0)
            combo.connect("changed", lambda _: self.populate())
            self.filters.append((combo, options))
        self.search = Gtk.SearchEntry(placeholder_text="Search this folder and below")
        self.search.connect("search-changed", lambda _: self.populate())
        bar.pack_end(self.search, True, True, 0)
        row = Gtk.Box(spacing=8)
        for combo, _ in self.filters:
            row.pack_start(combo, False, False, 0)
        box.pack_start(row, False, False, 0)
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

    def busy(self, busy):
        self.cancel.set_sensitive(busy)
        self.choose.set_sensitive(not busy)
        for widget in (self.refresh, self.clean):
            widget.set_sensitive(not busy and self.root is not None)
        self.undo.set_sensitive(not busy and bool(self.receipts))

    def start(self, path):
        self.busy(True)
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
        self.busy(False)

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
        kind, smallest, days = (options[combo.get_active_text()] for combo, options in self.filters)
        self.column.set_title("Matches (top 200)" if query else f"Largest {kind or 'files'} (top 200)")
        before = time.time() - days * cleanup.DAY if days else None
        for item in largest(self.current, query, kind=kind, size=smallest, before=before):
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

    def review(self):
        self.busy(True)
        self.stop.clear()
        self.status.set_text("Looking for build files and old projects…")
        root = self.root

        def worker():
            found = cleanup.find(root, self.home, stop=self.stop)
            GLib.idle_add(self.offer, found)

        threading.Thread(target=worker, daemon=True).start()

    def offer(self, found):
        self.busy(False)
        if self.stop.is_set():
            self.status.set_text("Stopped. Nothing was moved.")
            return
        if not found:
            self.status.set_text("No build files, caches or old projects here.")
            return
        self.status.set_text("Nothing moves until you confirm the second list.")
        chosen = self.choose_findings(found)
        if chosen and self.confirm(chosen):
            self.trash(chosen)

    def choose_findings(self, found):
        dialog = Gtk.Dialog(title="Clean up", transient_for=self, modal=True)
        dialog.set_default_size(1000, 520)
        dialog.add_buttons("Close", Gtk.ResponseType.CANCEL, "Review selection…", Gtk.ResponseType.OK)
        dialog.set_response_sensitive(Gtk.ResponseType.OK, False)
        rows = Gtk.ListStore(bool, bool, str, str, str, str, object)
        for item in found:
            rows.append([False, item.movable, item.kind, size(item.item.allocated), display(item.item.path), item.detail, item])
        view = Gtk.TreeView(model=rows, tooltip_column=5)
        check = Gtk.CellRendererToggle()

        def toggled(_, path):
            if rows[path][1]:
                rows[path][0] = not rows[path][0]
            dialog.set_response_sensitive(Gtk.ResponseType.OK, any(row[0] for row in rows))

        check.connect("toggled", toggled)
        view.append_column(Gtk.TreeViewColumn("Move", check, active=0, activatable=1, sensitive=1))
        for index, title in ((2, "Kind"), (3, "On disk"), (4, "Folder"), (5, "What it is")):
            column = Gtk.TreeViewColumn(title, Gtk.CellRendererText(), text=index, sensitive=1)
            column.set_resizable(True)
            view.append_column(column)
        scroll = Gtk.ScrolledWindow(vexpand=True)
        scroll.add(view)
        area = dialog.get_content_area()
        area.set_spacing(8)
        area.add(Gtk.Label(label="Grey rows are for information only. Old projects are never moved here.", xalign=0))
        area.add(scroll)
        dialog.show_all()
        accepted = dialog.run() == Gtk.ResponseType.OK
        chosen = [row[6] for row in rows if row[0] and accepted]
        dialog.destroy()
        return chosen

    def confirm(self, chosen):
        total = size(sum(found.item.allocated for found in chosen))
        dialog = Gtk.Dialog(title="Move to Trash", transient_for=self, modal=True)
        dialog.set_default_size(760, 420)
        dialog.add_buttons("Cancel", Gtk.ResponseType.CANCEL, f"Move {len(chosen)} to Trash ({total})", Gtk.ResponseType.OK)
        dialog.set_default_response(Gtk.ResponseType.CANCEL)
        text = Gtk.TextView(editable=False, cursor_visible=False, wrap_mode=Gtk.WrapMode.CHAR)
        text.get_buffer().set_text("\n".join(f"{size(f.item.allocated)}    {display(f.item.path)}" for f in chosen))
        scroll = Gtk.ScrolledWindow(vexpand=True)
        scroll.add(text)
        area = dialog.get_content_area()
        area.set_spacing(8)
        area.add(Gtk.Label(label="These folders move to the Trash with everything in them. "
                                 "The space is free once you empty the Trash.", xalign=0))
        area.add(scroll)
        dialog.show_all()
        answer = dialog.run()
        dialog.destroy()
        return answer == Gtk.ResponseType.OK

    def trash(self, chosen):
        self.report(chosen, lambda found: self.receipts.append(cleanup.move(found, self.home)),
                    lambda found: found.item.path)

    def put_back(self):
        receipts, self.receipts = self.receipts, []

        def back(receipt):
            try:
                cleanup.restore(receipt)
            except cleanup.Refused:
                self.receipts.append(receipt)
                raise

        self.report(receipts, back, lambda receipt: receipt.item.path)

    def report(self, items, action, path):
        problems = []
        for item in items:
            try:
                action(item)
            except cleanup.Refused as error:
                problems.append(f"{display(path(item))}\n{error}")
        if problems:
            self.alert("\n\n".join(problems[:10]))
        self.start(self.root.path)

    def alert(self, text):
        dialog = Gtk.MessageDialog(transient_for=self, modal=True, message_type=Gtk.MessageType.WARNING,
                                   buttons=Gtk.ButtonsType.CLOSE, text="Some folders did not move")
        dialog.format_secondary_text(text)
        dialog.run()
        dialog.destroy()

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
