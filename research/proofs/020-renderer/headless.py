#!/usr/bin/env python3
"""Run GTK tests and a keyboard check on a private, headless Wayland display."""
import argparse
import os
from pathlib import Path
import subprocess
import tempfile
import time


def wait_for(predicate, process, seconds=10):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        if predicate():
            return
        if process.poll() is not None:
            raise RuntimeError(f"{process.args[0]} exited with {process.returncode}")
        time.sleep(0.05)
    raise TimeoutError(process.args)


def run(folder, screenshot):
    env = dict(os.environ, XDG_RUNTIME_DIR=str(folder), WLR_BACKENDS="headless",
               WLR_RENDERER="pixman", WLR_LIBINPUT_NO_DEVICES="1",
               GDK_BACKEND="wayland", GSK_RENDERER="cairo", GTK_A11Y="none")
    for key in ("WAYLAND_DISPLAY", "DISPLAY", "SWAYSOCK"):
        env.pop(key, None)
    config = folder / "config"
    config.write_text("swaybg_command -\noutput * resolution 560x540\ndefault_border none\nxwayland disable\n")
    server = subprocess.Popen(["sway", "-c", config], env=env)
    try:
        def socket():
            return next((p for p in folder.glob("wayland-*") if p.is_socket()), None)

        wait_for(socket, server)
        env["WAYLAND_DISPLAY"] = socket().name
        subprocess.run(["zig", "build", "test-gtk", "--summary", "all"], env=env,
                       check=True, timeout=180)
        log = folder / "keyboard.log"
        with log.open("w") as out:
            app = subprocess.Popen(["zig-out/bin/renderer", "--keyboard"], stderr=out,
                                   env=dict(env, G_DEBUG="fatal-warnings"))
            try:
                wait_for(lambda: "ready for keys" in log.read_text(), app)
                subprocess.run(["wtype", "-s", "300", "-d", "40", "red pear"],
                               env=env, check=True, timeout=10)
                if screenshot:
                    time.sleep(0.2)
                    subprocess.run(["grim", screenshot], env=env, check=True, timeout=10)
                subprocess.run(["wtype", "-s", "300",
                                *(["-k", "Left"] * 4), "x"], env=env, check=True, timeout=10)
                if app.wait(timeout=10) or "GTK keyboard passed" not in log.read_text():
                    raise RuntimeError("keyboard test failed")
            finally:
                if app.poll() is None:
                    app.terminate()
                    app.wait()
                print(log.read_text(), end="")
    finally:
        server.terminate()
        server.wait()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--screenshot", type=Path, help="Save a PNG of this private display with grim")
    shot = parser.parse_args().screenshot
    if shot:
        shot = shot.resolve()
    os.chdir(Path(__file__).resolve().parent)
    subprocess.run(["zig", "build"], check=True)
    with tempfile.TemporaryDirectory(prefix="zk20-") as directory:
        run(Path(directory), shot)
