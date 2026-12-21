#!/usr/bin/env python3
"""Real keystrokes on a compositor nobody is looking at, checked against a
separate model of the window.

Starts sway with no screen attached, opens the window in it and sends keys
with `wtype`, the way a keyboard would. There is no mouse: buttons are
pressed with Alt and their underlined letter.

    zig build
    python3 drive.py screens          pass lines A: the exact screen, step by step
    python3 drive.py typing           pass lines B: real typing into the two-way field
    python3 drive.py time [ROWS]      pass lines C: key press to painted frame
    python3 drive.py guard            what happens with the guard off
    python3 drive.py hidden           an edit to a row that has no widget
    python3 drive.py extras           GTK's 250 ms on a button press, and start-up times
    python3 drive.py coarse [ROWS]    timing when one view reads every title

The class `Oracle` is the separate model. It is written from the rules in
PASS.md and never reads the program's state.
"""
import json, os, re, shutil, signal, statistics, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
CHECKED = os.path.join(HERE, "zig-out", "bin", "window-checked")
FAST = os.path.join(HERE, "zig-out", "bin", "window-fast")
SHOTS = os.path.join(HERE, "evidence")
VERSIONS = (("store", []), ("control", ["--plain"]))


class Desktop:
    """A private sway with no outputs but a virtual one."""

    def __init__(self):
        for tool in ("sway", "wtype", "grim"):
            if not shutil.which(tool):
                sys.exit(f"{tool} is needed and was not found")
        # Socket paths are limited to about 100 characters, so keep this short.
        self.dir = tempfile.mkdtemp(prefix="zk18-")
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
    def __init__(self, desktop, exe, *args):
        self.desktop = desktop
        self.log = os.path.join(desktop.dir, "log")
        self.dump_path = os.path.join(desktop.dir, "dump.json")
        self.dumps = 0
        with open(self.log, "w") as log:
            self.app = subprocess.Popen([exe, "--dump=" + self.dump_path, *args], env=desktop.env, stdout=subprocess.DEVNULL, stderr=log)
        self.wait_for("\nready\n", "the window did not open")
        time.sleep(0.6)

    def text(self):
        with open(self.log, errors="replace") as f:
            return f.read()

    def wait_for(self, needle, complaint, seconds=20):
        for _ in range(seconds * 20):
            if needle in "\n" + self.text():
                return
            if self.app.poll() is not None:
                break
            time.sleep(0.05)
        sys.exit(complaint + ":\n" + self.text()[-3000:])

    # Each wtype run makes a new virtual keyboard. Without the pause the
    # compositor is still setting it up when the first key arrives, and that
    # key is lost.
    def type(self, text, delay_ms=20):
        self.desktop.run("wtype", "-s", "300", "-d", str(delay_ms), text)

    def keys(self, *names, gap_ms=30):
        argv = ["wtype", "-s", "300"]
        for name in names:
            argv += ["-k", name, "-s", str(gap_ms)]
        self.desktop.run(*argv)

    # GTK holds a keyboard press of a button for 250 ms before it reports the
    # click, and drops presses made in that time. Hence the long gap.
    def alt(self, letter, times=1, gap_ms=330):
        """Press a button, or go to a field or the list, by its underlined letter."""
        argv = ["wtype", "-s", "300", "-M", "alt"]
        for _ in range(times):
            argv += ["-k", letter, "-s", str(gap_ms)]
        self.desktop.run(*argv, "-m", "alt")

    FKEYS = {"select_next": "F2", "edit": "F3", "append": "F4", "remove": "F5", "move": "F6", "several": "F7", "both_ends": "F8"}

    def shortcut(self, command, times=1, gap_ms=30):
        """Run a command by its function key, with no wait inside GTK."""
        self.keys(*[self.FKEYS[command]] * times, gap_ms=gap_ms)

    def dump(self):
        """What GTK holds right now, once the frames have been drawn."""
        time.sleep(0.45)
        self.dumps += 1
        self.app.send_signal(signal.SIGUSR1)
        self.wait_for(f"\ndumped {self.dumps}\n", "the window did not answer")
        with open(self.dump_path) as f:
            return json.load(f)

    def shot(self, name):
        os.makedirs(SHOTS, exist_ok=True)
        time.sleep(0.3)
        self.desktop.run("grim", os.path.join(SHOTS, name + ".png"))

    def lats(self):
        out = []
        for line in self.text().splitlines():
            if line.startswith("lat "):
                fields = dict(part.split("=") for part in line.split()[1:])
                out.append({k: (v if k == "kind" else int(v)) for k, v in fields.items()})
        return out

    def complaints(self):
        """Lines on the error output that are not the program's own reports."""
        own = ("startup ", "ready", "dumped ", "lat ")
        return [l for l in self.text().splitlines() if l.strip() and not l.startswith(own)]

    def close(self):
        if self.app.poll() is None:
            self.app.terminate()
        self.app.wait()


# --------------------------------------------------------------- the oracle

ADJECTIVES = "red green blue amber violet grey pale dark bright quiet".split()
NOUNS = "pear plum apple cherry quince fig lemon melon peach olive grape".split()


def first_title(i):
    return f"{ADJECTIVES[i % 10]} {NOUNS[i % 11]} {i}"


class Oracle:
    """The window as PASS.md describes it. Shares no code with the program."""

    def __init__(self, rows, upper=False):
        self.order = list(range(rows))
        self.titles = {i: first_title(i) for i in self.order}
        self.next_id = rows
        self.edits = 0
        self.selected = None
        self.note = ""
        self.cursor = 0
        self.filter = ""
        self.upper = upper

    def passes(self, key):
        return self.filter.lower() in self.titles[key].lower()

    def shown(self):
        return [k for k in self.order if self.passes(k)]

    # The fields.
    def type_note(self, text):
        self.note = self.note[: self.cursor] + text + self.note[self.cursor :]
        self.cursor += len(text)
        if self.upper:
            self.note = self.note.upper()

    def left(self, n):
        self.cursor -= n

    def type_filter(self, text):
        self.filter += text

    def backspace_filter(self, n):
        self.filter = self.filter[:-n]

    # The buttons.
    def select_next(self):
        shown = self.shown()
        if not shown:
            return
        if self.selected is None or self.selected not in shown:
            self.selected = shown[0]
        elif shown.index(self.selected) + 1 < len(shown):
            self.selected = shown[shown.index(self.selected) + 1]

    def edit(self):
        if self.selected is None:
            return
        self.edits += 1
        base = self.titles[self.selected].split(" (")[0]
        self.titles[self.selected] = f"{base} (edit {self.edits})"

    def append(self):
        self.order.append(self.next_id)
        self.titles[self.next_id] = first_title(self.next_id)
        self.next_id += 1

    def _remove_at(self, i):
        key = self.order.pop(i)
        del self.titles[key]
        if self.selected != key:
            return
        after = [k for k in self.order[i:] if self.passes(k)]
        before = [k for k in self.order[:i] if self.passes(k)]
        self.selected = after[0] if after else before[-1] if before else None

    def remove(self):
        if self.selected is not None:
            self._remove_at(self.order.index(self.selected))

    def move(self):
        if self.selected is None:
            return
        i = self.order.index(self.selected)
        self.order.insert(min(i + 3, len(self.order) - 1), self.order.pop(i))

    def several(self):
        self.edit()
        self.append()
        self.append()

    def both_ends(self):
        if self.order:
            self._remove_at(0)
        self.append()

    # The arrow keys. The keyboard enters the list on the selected row (see
    # the dated note in PASS.md), and each press moves one shown row.
    def keys_move(self, by):
        shown = self.shown()
        self.selected = shown[max(0, min(len(shown) - 1, shown.index(self.selected) + by))]

    def keys_select_last(self):
        self.selected = self.shown()[-1]

    # What the screen must say.
    def echo(self):
        return f'Note: "{self.note}" ({len(self.note)} characters)'

    def status(self):
        counts = f"{len(self.shown())} of {len(self.order)} rows shown · selected: "
        if self.selected is None:
            return counts + "nothing"
        return counts + f'{self.selected} "{self.titles[self.selected]}"'


def differences(o, d, store):
    """Every way the dump `d` differs from what the oracle `o` expects."""
    bad = []

    def same(what, got, want):
        if got != want:
            g, w = repr(got), repr(want)
            if len(g) > 200 or len(w) > 200:
                at = next((i for i, (a, b) in enumerate(zip(got, want)) if a != b), min(len(got), len(want)))
                g, w = f"{len(got)} items, first difference at {at}: {got[at:at + 5]}", f"{len(want)} items: {want[at:at + 5]}"
            bad.append(f"{what}: got {g}, expected {w}")

    shown = o.shown()
    same("1 note field", d["note"], o.note)
    same("1 note cursor", (d["note_cursor"], d["note_bound"]), (o.cursor, o.cursor))
    same("2 echo line", d["echo"], o.echo())
    same("3 filter field", d["filter"], o.filter)
    same("4 status line", d["status"], o.status())
    same("5 all rows in order", d["base"], o.order)
    same("6 shown rows in order", d["shown"], shown)
    same("7 selected position", d["selected_position"], shown.index(o.selected) if o.selected in shown else -1)
    for r in d["rows"]:
        at = r["position"]
        if at >= len(shown):
            bad.append(f"7 a row widget at position {at} but only {len(shown)} rows are shown")
            continue
        key = shown[at]
        same(f"7 row widget at {at}: key", r["key"], key)
        same(f"7 row widget at {at}: id text", r["id"], str(key))
        same(f"7 row widget at {at}: title text", r["title"], o.titles[key])
        same(f"7 row widget at {at}: highlighted", (r["selected"], r["highlighted"]), (int(key == o.selected),) * 2)
    # GTK keeps about 180 row widgets beyond the visible part. It parks them
    # 4 pixels high at -2, so "on screen" needs the row's real height too.
    tall = max((r["height"] for r in d["rows"]), default=0)
    visible = sorted((r for r in d["rows"] if r["mapped"] and r["height"] == tall and r["y"] + r["height"] > 0.5 and r["y"] < d["viewport"] - 0.5), key=lambda r: r["position"])
    positions = [r["position"] for r in visible]
    same("8 rows on screen are consecutive", positions, list(range(positions[0], positions[0] + len(positions))) if positions else [])
    if shown:
        if not visible:
            bad.append("8 rows are shown but none is on screen")
        else:
            height = visible[0]["height"]
            need = min(d["viewport"], len(shown) * height)
            top, bottom = min(r["y"] for r in visible), max(r["y"] + r["height"] for r in visible)
            if top > 0.5 or bottom < need - 0.5:
                bad.append(f"8 rows on screen cover {top} to {bottom}, need 0 to {need}")
    elif visible:
        bad.append("8 no rows are shown but some are on screen")
    if store:
        same("live rows equal row widgets tied to a row", d["live_views"] - 4, d["tied"])
        if d["live_views"] - 4 >= 400:
            bad.append(f"live rows {d['live_views'] - 4} is not under 400")
        same("refused uses of a stale handle", d["refused_stale"], 0)
    return bad, len(visible)


# ------------------------------------------------------------ A: the screen

def screens(desktop, rows):
    failed = False
    for exe_name, exe in (("checked build", CHECKED), ("fast build", FAST)):
        for version, args in VERSIONS:
            print(f"\n== A. The screen after every step: {version}, {exe_name}, {rows} rows")
            w = Window(desktop, exe, f"--rows={rows}", *args)
            o = Oracle(rows)
            store = version == "store"
            steps = 0

            def check(label):
                nonlocal failed, steps
                steps += 1
                d = w.dump()
                bad, visible = differences(o, d, store)
                if w.app.poll() is not None:
                    bad.append("the program stopped")
                mark = "ok  " if not bad else "FAIL"
                print(f"  {mark} {steps:2}. {label}: {d['status']!r}, {visible} rows on screen, {d['tied']} row widgets tied, {d['live_views']} live views")
                for line in bad[:12]:
                    print(f"         {line}")
                failed = failed or bool(bad)
                return d

            def press(letter, method, label, times=1):
                w.alt(letter, times)
                for _ in range(times):
                    getattr(o, method)()
                return check(label)

            check("start")
            w.type("abc"); o.type_note("abc"); check('type "abc" in the note field')
            press("x", "select_next", "Select next, three times", 3)
            press("e", "edit", "Edit")
            press("a", "append", "Append")
            press("m", "move", "Move")
            if exe is CHECKED:
                w.shot(f"screens-{version}-after-move")
            press("r", "remove", "Remove")
            press("s", "several", "Several")
            press("b", "both_ends", "Both ends")
            w.alt("f"); w.type("pear"); o.type_filter("pear"); check('type "pear" in the filter')
            press("e", "edit", "Edit (the selected row is hidden)")
            w.keys(*["BackSpace"] * 4); w.type("edit"); o.backspace_filter(4); o.type_filter("edit"); check('replace the filter with "edit"')
            if exe is CHECKED:
                w.shot(f"screens-{version}-filter-edit")
            press("r", "remove", "Remove")
            w.keys(*["BackSpace"] * 4); o.backspace_filter(4); check("clear the filter")
            w.type("9999"); o.type_filter("9999"); check('type "9999" in the filter')
            press("x", "select_next", "Select next")
            press("m", "move", "Move")
            press("a", "append", "Append")
            press("e", "edit", "Edit")
            w.keys(*["BackSpace"] * 4); o.backspace_filter(4); check("clear the filter")
            w.alt("l"); w.keys("Down", "Down", "Down"); o.keys_move(3); check("keyboard into the list, Down three times")
            w.keys("End"); o.keys_select_last(); d = check("End")
            if exe is CHECKED:
                w.shot(f"screens-{version}-at-the-end")
            press("r", "remove", "Remove")
            # Added after the first run: the Down step above stops at the
            # last row, so it says little about the arrow keys.
            w.keys("Up", "Up", "Up"); o.keys_move(-3); check("added: Up three times")
            # GTK selects a field's whole text when the keyboard enters it, so
            # the next letter replaces the note.
            w.alt("n"); w.type("d"); o.note = ""; o.cursor = 0; o.type_note("d"); check('added: back to the note field, type "d", which replaces the selected text')
            # Added after the first run: nothing above changes a row's filter
            # answer while the filter text stays the same.
            w.alt("f"); w.type("edit"); o.type_filter("edit"); check('added: type "edit" in the filter')
            press("e", "edit", "added: Edit a hidden row, which must now appear")
            w.type(" 5"); o.type_filter(" 5"); check('added: narrow the filter to "edit 5"')
            press("e", "edit", "added: Edit the shown row, which must now disappear")
            d = w.dump()
            print(f"  counters: {d['stats']}")
            complaints = w.complaints()
            if complaints:
                failed = True
                print("  FAIL the error output had lines that are not the program's own:")
                for line in complaints[:10]:
                    print("         " + line)
            w.close()
    print("\nA: " + ("FAILED" if failed else "every step matched the oracle in both versions and both builds"))
    return failed


# ------------------------------------------------------------ B: real typing

def typing(desktop):
    failed = False
    sentence = "the quick brown fox jumps over the lazy dog"
    for version, args in VERSIONS:
        print(f"\n== B. Real typing into the two-way note field: {version}")
        w = Window(desktop, CHECKED, "--rows=200", "--upper", *args)
        o = Oracle(200, upper=True)
        w.type("red pear"); o.type_note("red pear")
        w.keys(*["Left"] * 4); o.left(4)
        w.type("x"); o.type_note("x")
        d = w.dump()
        bad, _ = differences(o, d, version == "store")
        ok = not bad and d["note"] == "RED XPEAR" and d["note_cursor"] == 5
        failed = failed or not ok
        print(f"  {'ok  ' if ok else 'FAIL'} 1. stored in upper case: field={d['note']!r} cursor={d['note_cursor']} echo={d['echo']!r}")
        for line in bad:
            print("         " + line)
        failed = failed or bool(w.complaints())
        w.close()

        w = Window(desktop, CHECKED, "--rows=200", *args)
        o = Oracle(200)
        w.type(sentence, delay_ms=25); o.type_note(sentence)
        d = w.dump()
        bad, _ = differences(o, d, version == "store")
        failed = failed or bool(bad) or bool(w.complaints())
        print(f"  {'ok  ' if not bad else 'FAIL'} 2. one key every 25 ms: field={d['note']!r} echo={d['echo']!r}")
        for line in bad:
            print("         " + line)
        w.close()
    print("\nB: " + ("FAILED" if failed else "passed in both versions"))
    return failed


def undo(desktop):
    print("\n== GTK's undo left on in the note field, note stored in upper case, type \"red pear\"")
    for version, args in VERSIONS:
        w = Window(desktop, CHECKED, "--rows=200", "--upper", "--undo", *args)
        w.type("red pear")
        d = w.dump()
        kinds = sorted({c.split("**: ")[1][14:] for c in w.complaints() if "**: " in c})
        print(f"  {version}: field={d['note']!r}, GTK warnings: {len(w.complaints())}, saying: {kinds}")
        w.close()


def guard(desktop):
    print("\n== The guard switched off: typing one letter with the note stored in upper case")
    for exe_name, exe in (("checked build", CHECKED), ("fast build", FAST)):
        w = Window(desktop, exe, "--rows=200", "--upper", "--no-guard")
        w.type("red")
        time.sleep(0.5)
        if w.app.poll() is not None:
            words = [l for l in w.text().splitlines() if l.strip() and not l.startswith(("startup", "ready", "???"))]
            print(f"  {exe_name}: the program stopped. What it said:")
            for line in words[:5]:
                print("      " + line[:160].replace(HERE + "/", ""))
        else:
            d = w.dump()
            print(f"  {exe_name}: still running. field={d['note']!r} echo={d['echo']!r} (expected 'RED' and 'Note: \"RED\" (3 characters)')")
        w.close()


def extras(desktop):
    print("\n== A keyboard press of a real GTK button (Alt and its letter), four presses of Append, fast build")
    for gap in (30, 200, 330):
        w = Window(desktop, FAST, "--timing")
        w.alt("a", 4, gap)
        time.sleep(0.8)
        events = [e for e in w.lats() if e["kind"] == "append"]
        waits = ", ".join(f"{e['before_frame'] / 1e6:.1f}" for e in events)
        print(f"  {gap} ms between presses: {len(events)} of 4 arrived. Latest key press to the click handled, ms: {waits}. {w.dump()['status']!r}")
        w.close()
    print("\n== Starting up with 10,000 rows, fast build, three runs each (ms)")
    for version, args in VERSIONS:
        for _ in range(3):
            w = Window(desktop, FAST, *args)
            found = re.search(r"startup fill_state_ns=(\d+) first_update_ns=(\d+)", w.text())
            print(f"  {version}: fill the state {int(found[1]) / 1e6:.2f}, first trip to the screen {int(found[2]) / 1e6:.2f}")
            w.close()


def hidden(desktop):
    print("\n== A row with no widget is edited so that it now passes the filter (store version, checked build)")
    for label, args in (("the glue tells the filter which row a command edited", []),
                        ("nobody tells the filter", ["--no-announce"]),
                        ("the coarse way: the filter view reads every title", ["--coarse"])):
        w = Window(desktop, CHECKED, *args)
        o = Oracle(10_000)
        w.alt("x"); o.select_next()
        w.alt("f"); w.type("edit"); o.type_filter("edit")
        before = w.dump()
        w.alt("e"); o.edit()
        d = w.dump()
        bad, _ = differences(o, d, True)
        print(f"  {'ok  ' if not bad else 'FAIL'} {label}: before {before['status']!r}, after {d['status']!r}, shown ids {d['shown']}")
        for line in bad[:6]:
            print("         " + line)
        print(f"         filter asked {d['stats']['asks'] - before['stats']['asks']} rows, views run {d['stats']['views_ran'] - before['stats']['views_ran']}, live views {d['live_views']}")
        w.close()


# ------------------------------------------------------------------ C: time

GAP = 220  # ms between key presses, so that each gets its own frame


def workloads():
    letters = "abcdefghijklmnopqrstuvwx"

    def buttons(command, lead=0):
        def go(w):
            if lead:
                w.shortcut("select_next", lead, GAP)
            w.shortcut(command, 24, GAP)
        return go

    def type_note(w):
        w.type(letters, GAP)

    def type_filter(w):
        w.alt("f")
        for _ in range(3):
            w.type("pear", GAP)
            w.keys(*["BackSpace"] * 4, gap_ms=GAP)

    return (
        ("type in the note field", "type_note", type_note),
        ("type in the filter", "type_filter", type_filter),
        ("Edit a visible row", "edit", buttons("edit", lead=3)),
        ("Append", "append", buttons("append")),
        ("Remove a visible row", "remove", buttons("remove", lead=3)),
        ("Move a visible row", "move", buttons("move", lead=1)),
        ("Several (edit, append two)", "several", buttons("several", lead=3)),
        ("Both ends (remove first, append)", "both_ends", buttons("both_ends")),
    )


def ms(ns):
    return f"{ns / 1e6:7.3f}"


def measure(desktop, rows, args, extra=()):
    """One fresh window per workload. Returns {kind: [events]}."""
    out = {}
    for label, kind, go in workloads():
        w = Window(desktop, FAST, f"--rows={rows}", "--timing", *args, *extra)
        go(w)
        time.sleep(0.5)
        events = [e for e in w.lats() if e["kind"] == kind]
        if w.app.poll() is not None or w.complaints():
            print(f"  !! {label}: " + "; ".join(w.complaints()[:3]))
        out[kind] = events
        w.close()
    return out


def med(events, f):
    return statistics.median(f(e) for e in events) if events else float("nan")


def work(e):
    return e["total"] - e["wait"]


def timing(desktop, rows):
    print(f"\n== C. From a key press reaching the program to the end of the paint, {rows} rows, fast build")
    print("   Times in milliseconds. Median of the events, slowest in the last column.")
    print("   work = everything but waiting for the display to ask for the next frame.")
    results = {}
    for version, args in VERSIONS:
        results[version] = measure(desktop, rows, args)
        print(f"\n  {version}")
        print(f"  {'workload':34} {'n':>3} {'work':>7} {'state':>7} {'glue':>7} {'GTK ev':>7} {'GTK fr':>7} | {'waiting':>7} {'total':>7} | {'slowest work':>12}  views binds asks")
        for label, kind, _ in workloads():
            ev = results[version][kind]
            if not ev:
                print(f"  {label:34}   0  (no events)")
                continue
            state = med(ev, lambda e: e["ev_state"] + e["fr_state"])
            glue = med(ev, lambda e: e["ev_glue"] + e["fr_glue"])
            print(f"  {label:34} {len(ev):3} {ms(med(ev, work))} {ms(state)} {ms(glue)} {ms(med(ev, lambda e: e['ev_gtk']))} {ms(med(ev, lambda e: e['fr_gtk']))} | "
                  f"{ms(med(ev, lambda e: e['wait']))} {ms(med(ev, lambda e: e['total']))} | {ms(max(work(e) for e in ev)):>12}  "
                  f"{med(ev, lambda e: e['views']):5.0f} {med(ev, lambda e: e['binds']):5.0f} {med(ev, lambda e: e['asks']):5.0f}")
        ev = results[version]["type_filter"]
        if ev:
            print("  typing in the filter, by what the filter then reads:")
            for i, text in enumerate(("p", "pe", "pea", "pear", "pea", "pe", "p", "(empty)")):
                group = ev[i::8]
                print(f"      {text:8} work {ms(med(group, work))}  state {ms(med(group, lambda e: e['ev_state'] + e['fr_state']))}  glue {ms(med(group, lambda e: e['ev_glue'] + e['fr_glue']))}  asks {med(group, lambda e: e['asks']):6.0f}  binds {med(group, lambda e: e['binds']):4.0f}")

    print("\n  Readings fixed in PASS.md")
    felt, within = [], []
    for label, kind, _ in workloads():
        s, p = results["store"][kind], results["control"][kind]
        if not s or not p:
            continue
        for version, ev in (("store", s), ("control", p)):
            m, worst = med(ev, work) / 1e6, max(work(e) for e in ev) / 1e6
            if m > 8 or worst > 16:
                felt.append(f"{label} ({version}): median {m:.2f} ms, slowest {worst:.2f} ms")
        a, b = med(s, work) / 1e6, med(p, work) / 1e6
        allowed = max(0.5, 0.2 * a)
        verdict = "within" if b - a <= allowed else "CONTROL SLOWER"
        within.append(b - a <= allowed)
        share = med(s, lambda e: (e["ev_state"] + e["fr_state"]) / work(e))
        print(f"   {label:34} store {a:7.3f}  control {b:7.3f}  control minus store {b - a:+7.3f} (allowed {allowed:.3f}) {verdict}; state code is {share:5.1%} of the store version's work")
    print("   1. Would a person feel it: " + ("every workload within 8 ms median and 16 ms slowest" if not felt else "OVER THE LINE: " + "; ".join(felt)))
    print("   2. Tracking needed for speed at this size: " + ("no gap found on any workload" if all(within) else "the control is slower on at least one workload, see above"))

    print("\n  4. What the measuring costs: the same workloads with the split switched off (median total minus waiting)")
    for version, args in VERSIONS:
        bare = measure(desktop, rows, args, ["--no-split"])
        for label, kind, _ in workloads():
            if bare[kind] and results[version][kind]:
                a, b = med(results[version][kind], work) / 1e6, med(bare[kind], work) / 1e6
                print(f"   {version:8} {label:34} with split {a:7.3f}  without {b:7.3f}  difference {a - b:+7.3f}")
    return results


def coarse(desktop, rows):
    for title, flag in (("The coarse way: one view reads every title", "--coarse"),
                        ("Reads made in GTK's callbacks left to subscribe the running view", "--tracked-callbacks")):
        print(f"\n== {title} ({rows} rows, store version, fast build)")
        r = measure(desktop, rows, [], [flag])
        for label, kind, _ in workloads():
            ev = r[kind]
            if ev:
                print(f"  {label:34} n={len(ev):2} work {ms(med(ev, work))}  state {ms(med(ev, lambda e: e['ev_state'] + e['fr_state']))}  glue {ms(med(ev, lambda e: e['ev_glue'] + e['fr_glue']))}  slowest {ms(max(work(e) for e in ev))}  views {med(ev, lambda e: e['views']):4.0f}  asks {med(ev, lambda e: e['asks']):6.0f}")


if __name__ == "__main__":
    what = sys.argv[1] if len(sys.argv) > 1 else "screens"
    rows = int(sys.argv[2]) if len(sys.argv) > 2 else 10_000
    if not os.path.exists(CHECKED):
        sys.exit("run `zig build` first")
    desktop = Desktop()
    failed = False
    try:
        if what == "screens":
            failed = screens(desktop, rows)
        elif what == "typing":
            failed = typing(desktop)
        elif what == "guard":
            guard(desktop)
            undo(desktop)
        elif what == "hidden":
            hidden(desktop)
        elif what == "extras":
            extras(desktop)
        elif what == "time":
            timing(desktop, rows)
        elif what == "coarse":
            coarse(desktop, rows)
        else:
            sys.exit(__doc__)
    finally:
        desktop.close()
    sys.exit(1 if failed else 0)
