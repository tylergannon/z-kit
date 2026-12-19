"""Run without a display. Compare two ways of moving the selected item."""
import gi
gi.require_version("Gtk", "4.0")
from gi.repository import Gio, Gtk

print("GTK", Gtk.get_major_version(), Gtk.get_minor_version(), Gtk.get_micro_version())
for mode in ("one splice", "remove + insert", "one splice, rebuilt objects"):
    def row(label):
        return Gtk.StringObject.new(label)
    model = Gio.ListStore.new(Gtk.StringObject)
    a, b, c = map(row, "ABC")
    model.splice(0, 0, [a, b, c])
    selection = Gtk.SingleSelection.new(model)
    selection.set_selected(1)
    def current():
        return ''.join(x.get_string() for x in model), selection.get_selected_item().get_string()
    events = []
    selection.connect("notify::selected-item", lambda *_: events.append(current()))
    assert current() == ("ABC", "B")
    if mode == "one splice":
        model.splice(1, 2, [c, b])
    elif mode == "remove + insert":
        model.remove(1)
        model.insert(2, b)
    else:
        model.splice(1, 2, [row("C"), row("B")])
    print(mode, "final", current(), "callbacks before return", events)

adj = Gtk.Adjustment.new(0, 0, 10, 1, 1, 0)
order = ["before"]
adj.connect("value-changed", lambda value: order.append(value.get_value()))
adj.set_value(15)
order.append("after")
print("set 15, max 10", order)
