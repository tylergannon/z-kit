"""A private headless Sway session and a one-window restart supervisor."""
from contextlib import contextmanager
import json
import os
from pathlib import Path
import signal
import subprocess as sp
import tempfile
import time

from watch import await_line, ms, now, require


@contextmanager
def desktop(mode):
    with tempfile.TemporaryDirectory(prefix="zk22-wl-") as tmp:
        root = Path(tmp)
        env = dict(os.environ, XDG_RUNTIME_DIR=tmp, WLR_BACKENDS="headless",
                   WLR_LIBINPUT_NO_DEVICES="1", GDK_BACKEND="wayland",
                   WLR_RENDERER="pixman", GSK_RENDERER="cairo")
        for name in ("DISPLAY", "WAYLAND_DISPLAY", "WAYLAND_SOCKET", "SWAYSOCK"):
            env.pop(name, None)
        config = root / "config"
        rules = "output HEADLESS-1 resolution 1000x700\ndefault_border none\nxwayland disable\nswaybg_command -\n"
        if mode == "floating":
            rules += 'for_window [title="^Task editor"] floating enable\n'
        config.write_text(rules)
        sway = sp.Popen(["sway", "-c", config], env=env, stdout=sp.DEVNULL)
        try:
            for _ in range(100):
                time.sleep(0.05)
                require(sway.poll() is None, "private compositor stopped")
                sockets = [p for p in root.glob("wayland-*") if p.is_socket()]
                ipc = list(root.glob("sway-ipc*.sock"))
                if sockets and ipc:
                    env.update(WAYLAND_DISPLAY=sockets[0].name, SWAYSOCK=str(ipc[0]))
                    yield env
                    return
            raise TimeoutError("no private compositor")
        finally:
            sway.terminate()
            sway.wait(timeout=5)


def windows(env):
    tree = json.loads(sp.check_output(["swaymsg", "-r", "-t", "get_tree"], env=env, timeout=5))
    def leaves(node):
        if node.get("pid"):
            rect = node["rect"]
            yield node["pid"], (rect["x"], rect["y"], rect["width"], rect["height"], node["focused"])
        for child in node["nodes"] + node["floating_nodes"]:
            yield from leaves(child)
    return dict(leaves(tree))


class Window:
    def __init__(self, exe, env, state):
        self.proc = sp.Popen([exe, *state], env=env, stdout=sp.PIPE, bufsize=0)

    def read(self, tag, rev):
        if tag in ("snapshot", "sample"):
            self.proc.send_signal(signal.SIGUSR1 if tag == "snapshot" else signal.SIGUSR2)
        fields = await_line(self.proc).split("\t")
        require(len(fields) == 11 and fields[:2] == [tag, str(rev)], (tag, rev, fields))
        if tag != "first":
            require(fields[4:6] == ["1", "1000"], ("draft focus or row count", fields))
        return fields[6:], tuple(map(int, fields[2:4]))

    def close(self):
        self.proc.terminate()
        self.proc.wait(timeout=5)
        self.proc.stdout.close()


def check(window, tag, rev, wanted):
    state, size = window.read(tag, rev)
    require(state == wanted, (tag, rev, state, wanted))
    return size


def type_text(env, *keys):
    sp.run(["wtype", "-s", "300", "-d", "25", *keys, "-s", "80"],
           env=env, check=True, timeout=5)


def measure_windows(build, runs, mode):
    with desktop(mode) as env:
        seed = ["pear", "500", "", "0", "1000"]
        live = Window(build.exe, env, seed)
        try:
            live.read("first", 0)
            check(live, "ready", 0, seed)
            full = windows(env)[live.proc.pid]
            expected = (1000, 700) if mode == "tiled" else (760, 560)
            require(full[2:4] == expected and full[-1], ("unexpected initial window", full))
            print("Initial placement (x, y, width, height, focused):", full, flush=True)
            type_text(env, "red pear", *(["-k", "Left"] * 4))
            state = ["pear", "500", "red pear", "4", "1000"]
            check(live, "snapshot", 0, state)
            build.build(-1)
            type_text(env, "x")
            state[2:4] = ["red xpear", "5"]
            check(live, "snapshot", 0, state)
            print("Intentional compile error: old build still accepted input.", flush=True)
            for rev in range(1, runs + 1):
                start = now()
                build.build(rev)
                built = ms(start)
                saved, _ = live.read("snapshot", rev - 1)
                require(saved == state, ("source state", saved, state))
                snap = ms(start) - built
                spawn = now()
                new = Window(build.exe, env, saved)
                try:
                    first_state, _ = new.read("first", rev)
                    first = ms(spawn)
                    width, height = check(new, "ready", rev, saved)
                    restored = ms(start)
                    pair = windows(env)
                    old_rect = pair[live.proc.pid]
                    new_rect = pair[new.proc.pid]
                    require(new_rect[-1], ("no keyboard focus", pair))
                    # Reject a stale handoff if the old draft changed during startup.
                    check(live, "snapshot", rev - 1, saved)
                except BaseException:
                    new.close()
                    raise
                live.close()
                live = new
                # Force a paint even if Sway has already resized the window.
                for _ in range(20):
                    if check(live, "sample", rev, saved) == full[2:4]:
                        break
                else:
                    raise RuntimeError("original size never restored")
                settled = ms(start)
                require(windows(env).get(live.proc.pid) == full, "unexpected final placement")
                yield dict(rev=rev, build_ms=built, snapshot_ms=round(snap, 3), launch_first_ms=first,
                           edit_ready_ms=restored, edit_full_ms=settled,
                           first_scroll=first_state[-1], old_width=old_rect[2],
                           new_x=new_rect[0], new_y=new_rect[1], new_width=width, new_height=height)

            type_text(env, "y")
            state[2:4] = ["red xypear", "6"]
            check(live, "snapshot", runs, state)
            print("Final keystroke inserted at the original caret:", state, flush=True)
        finally:
            live.close()
