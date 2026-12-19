import time, gi
gi.require_version('Gtk', '4.0')
from gi.repository import Gtk
Gtk.init()
# 1. Do programmatic sets fire the "user changed it" signals synchronously?
fired = []
cb = Gtk.CheckButton(); cb.connect('toggled', lambda w: fired.append('toggled'))
cb.set_active(True)
e = Gtk.Entry(); e.connect('changed', lambda w: fired.append('changed'))
e.set_text('hello')
sc = Gtk.Scale.new_with_range(Gtk.Orientation.HORIZONTAL, 0, 100, 1)
sc.connect('value-changed', lambda w: fired.append('value-changed'))
sc.set_value(42)
print('signals fired by programmatic set:', fired)
# 2. Cost of native widget operations (through Python; baseline subtracted)
def t(f, n):
    s = time.perf_counter_ns(); f(n); return (time.perf_counter_ns() - s) / n
lab = Gtk.Label(label='x')
base = t(lambda n: [lab.get_visible() for _ in range(n)], 100000)
setl = t(lambda n: [lab.set_label('v%d' % i) for i in range(n)], 100000)
box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
def make(n):
    for i in range(n):
        box.append(Gtk.Label(label='row %d' % i))
mk = t(make, 10000)
lw = Gtk.ListBox()
def lb(n):
    for i in range(n): lw.append(Gtk.Label(label='r%d' % i))
lbt = t(lb, 10000)
# measure (layout) cost of a 10,000-row box
s = time.perf_counter_ns(); box.measure(Gtk.Orientation.VERTICAL, 300); m1 = time.perf_counter_ns() - s
box.get_first_child().set_label('changed one row')
s = time.perf_counter_ns(); box.measure(Gtk.Orientation.VERTICAL, 300); m2 = time.perf_counter_ns() - s
print(f'python call baseline {base:.0f} ns; Label.set_label {setl:.0f} ns; create+append Label to Box {mk:.0f} ns; to ListBox {lbt:.0f} ns')
print(f'Box(10,000 labels).measure first {m1/1e6:.1f} ms; after changing one label {m2/1e6:.1f} ms')
