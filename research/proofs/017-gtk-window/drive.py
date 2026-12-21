#!/usr/bin/env python3
"""Real keystrokes, on a compositor nobody is looking at.

Starts sway with no screen attached, opens the window in it, and sends keys
the way a keyboard would, with `wtype`. `grim` takes the pictures. Prints
what the window reported. No mouse is used: this setup has no virtual one.

    zig build && python3 drive.py [--shots DIR]
"""
import os, re, shutil, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
EXE = os.path.join(HERE, "zig-out", "bin", "gtk-window")
STRATEGIES = ("naive", "restore", "diff", "follow")
SHOTS = sys.argv[sys.argv.index("--shots") + 1] if "--shots" in sys.argv else None


class Desktop:
    """A private sway with no outputs but a virtual one."""

    def __init__(self):
        for tool in ("sway", "swaymsg", "wtype", "grim"):
            if not shutil.which(tool):
                sys.exit(f"{tool} is needed and was not found")
        # Socket paths are limited to about 100 characters, so keep this short.
        self.dir = tempfile.mkdtemp(prefix="zk17-")
        self.env = dict(os.environ, XDG_RUNTIME_DIR=self.dir, WLR_BACKENDS="headless", WLR_LIBINPUT_NO_DEVICES="1")
        for name in ("WAYLAND_DISPLAY", "DISPLAY", "SWAYSOCK"):
            self.env.pop(name, None)
        config = os.path.join(self.dir, "config")
        with open(config, "w") as f:
            f.write("output HEADLESS-1 resolution 1000x700\ndefault_border none\n")
        self.sway = subprocess.Popen(["sway", "-c", config], env=self.env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        for _ in range(50):
            time.sleep(0.1)
            sockets = [n for n in os.listdir(self.dir) if n.startswith("sway-ipc")]
            if sockets and os.path.exists(os.path.join(self.dir, "wayland-1")):
                break
        else:
            sys.exit("sway did not start")
        self.env.update(WAYLAND_DISPLAY="wayland-1", SWAYSOCK=os.path.join(self.dir, sockets[0]), GDK_BACKEND="wayland")

    def run(self, *argv):
        subprocess.run(argv, env=self.env, check=True, stdout=subprocess.DEVNULL)

    def close(self):
        self.sway.terminate()
        self.sway.wait()
        shutil.rmtree(self.dir, ignore_errors=True)


class Window:
    def __init__(self, desktop, *args):
        self.desktop = desktop
        self.log = tempfile.NamedTemporaryFile(prefix="zk17-log-", delete=False)
        self.app = subprocess.Popen([EXE, "--trace", *args], env=desktop.env, stdout=subprocess.DEVNULL, stderr=self.log)
        for _ in range(100):
            time.sleep(0.1)
            if "\nready\n" in self.text():
                break
        else:
            sys.exit("the window did not open:\n" + self.text())
        self.bounds = {m[1]: tuple(map(float, m.group(2, 3, 4, 5))) for m in re.finditer(r"^bounds (\S+) (\S+) (\S+) (\S+) (\S+)$", self.text(), re.M)}
        self.row_height = float(re.search(r"^rowheight (\S+)$", self.text(), re.M)[1])

    def text(self):
        with open(self.log.name, errors="replace") as f:
            return f.read()

    def settle(self):
        time.sleep(0.5)

    def state(self):
        """The window's last report of itself, as a dictionary."""
        self.settle()
        line = [l for l in self.text().splitlines() if l.startswith("state ")][-1]
        found = re.match(r'state zig="(.*)" field="(.*)" cursor=(\d+) bound=(\d+) shown=(\d+) of (\d+) zig-selected=(.*) gtk-selected=(.*) at=(-?\d+) scroll=(\d+) keyboard=(\S+)$', line)
        keys = ("zig", "field", "cursor", "bound", "shown", "total", "zig_selected", "gtk_selected", "at", "scroll", "keyboard")
        return dict(zip(keys, found.groups()))

    def count(self, event):
        return sum(1 for l in self.text().splitlines() if l.strip().startswith(". " + event))

    # Each wtype run makes a new virtual keyboard. Without the pause, the
    # compositor is still setting it up when the first key arrives, and that
    # key is lost.
    def type(self, text, delay_ms=20):
        self.desktop.run("wtype", "-s", "300", "-d", str(delay_ms), text)

    def keys(self, *names, shift=False):
        argv = ["wtype", "-s", "300", "-d", "30"]
        if shift:
            argv += ["-M", "shift"]
        for name in names:
            argv += ["-k", name]
        if shift:
            argv += ["-m", "shift"]
        self.desktop.run(*argv)
        self.settle()

    def alt(self, letter):
        """Press a button by its underlined letter."""
        self.desktop.run("wtype", "-s", "300", "-M", "alt", "-k", letter, "-m", "alt")
        self.settle()

    # The keyboard order is: field, two buttons, the checkbox, five buttons,
    # the list. This sway has no virtual mouse, so rows are chosen with the
    # arrow keys.
    def to_list_and_down(self, rows):
        self.keys(*["Tab"] * 9, *["Down"] * rows)

    def shot(self, name):
        if SHOTS:
            os.makedirs(SHOTS, exist_ok=True)
            self.settle()
            self.desktop.run("grim", os.path.join(SHOTS, name + ".png"))

    def close(self):
        self.app.terminate()
        self.app.wait()
        os.unlink(self.log.name)


def show(label, state, *keys):
    print(f"  {label}: " + ", ".join(f"{k}={state[k]!r}" for k in keys))


def typing(desktop):
    print("\n== Real keys: type \"pear\" into the field")
    w = Window(desktop)
    w.type("pear")
    show("after", w.state(), "zig", "field", "cursor", "shown")
    print(f"  the field's \"changed\" signal fired {w.count('field: \"changed\"')} times")
    w.shot("typed-pear")
    w.close()

    print("\n== Real keys while Zig upper-cases every change, for each way of writing the field")
    print("   Types \"red pear\", moves the cursor left 4 times, types \"x\". A correct field reads \"RED XPEAR\" with the cursor at 5.")
    for strategy in STRATEGIES:
        w = Window(desktop, "--upper", "--rows=200", f"--strategy={strategy}")
        w.type("red pear")
        first = w.state()
        w.keys(*["Left"] * 4)
        w.type("x")
        show(strategy, w.state(), "zig", "field", "cursor")
        print(f"      before moving the cursor: field={first['field']!r} cursor={first['cursor']}")
        w.close()

    letters = "the quick brown fox jumps over the lazy dog"
    print("\n== Real keys while a timer upper-cases the Zig string from code every 40 ms")
    print(f"   Types {letters!r}, one key every 25 ms. A correct field holds the same letters in the same order.")
    for strategy in STRATEGIES:
        w = Window(desktop, "--rows=200", "--code-set-ms=40", f"--strategy={strategy}")
        w.type(letters, delay_ms=25)
        s = w.state()
        verdict = "all letters in order" if s["field"].lower() == letters else "WRONG"
        print(f"  {strategy}: field={s['field']!r} cursor={s['cursor']} -> {verdict}")
        w.close()


def moving(desktop):
    print("\n== Real keys: select the fifth row with the arrow keys, then move it down 3 with a button")
    for label, letter, shot, args in (
        ("one splice", "s", "1-one-splice", ["--no-repair"]),
        ("remove then insert", "r", "2-remove-insert", ["--no-repair"]),
        ("remove then insert, and the program puts the selection back", "r", "3-remove-insert-put-back", []),
    ):
        w = Window(desktop, *args)
        w.to_list_and_down(4)
        before = w.state()
        w.shot("move-0-before")
        w.alt(letter)
        after = w.state()
        w.shot("move-" + shot)
        print(f"  {label}:")
        show("    before", before, "zig_selected", "gtk_selected", "at", "scroll", "keyboard")
        show("    after ", after, "zig_selected", "gtk_selected", "at", "scroll", "keyboard")
        # Where does the keyboard go next?
        w.keys("Down")
        show("    after pressing Down", w.state(), "gtk_selected", "at", "keyboard")
        w.shot("move-" + shot + "-then-down")
        w.close()


def editing(desktop):
    print("\n== Real keys: edit the selected row, then append two rows")
    w = Window(desktop)
    w.to_list_and_down(2)
    w.alt("e")
    show("after the edit", w.state(), "zig_selected", "shown", "total")
    w.alt("a")
    show("after the append", w.state(), "zig_selected", "shown", "total")
    w.shot("edited-and-appended")
    w.alt("f")
    w.type("edit")
    show("after typing \"edit\" in the field", w.state(), "field", "shown")
    w.shot("filtered-to-edit")
    w.close()


if __name__ == "__main__":
    if not os.path.exists(EXE):
        sys.exit("run `zig build` first")
    desktop = Desktop()
    try:
        typing(desktop)
        moving(desktop)
        editing(desktop)
    finally:
        desktop.close()
