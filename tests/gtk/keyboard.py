#!/usr/bin/env python3
"""Send real Wayland keys to a mapped todo window in private Sway."""
import argparse
from contextlib import contextmanager
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time


def wait_for(predicate, process, timeout=10):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if result := predicate():
            return result
        if process.poll() is not None:
            raise RuntimeError(f"{process.args[0]} exited with status {process.returncode}")
        time.sleep(0.025)
    raise TimeoutError(f"Timed out waiting for {process.args[0]}")


def stop(process):
    if process.poll() is None:
        process.terminate()
        try:
            process.wait(timeout=3)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()


@contextmanager
def sway(directory):
    env = dict(os.environ, XDG_RUNTIME_DIR=str(directory), WLR_BACKENDS="headless",
               WLR_RENDERER="pixman", WLR_LIBINPUT_NO_DEVICES="1",
               GDK_BACKEND="wayland", GSK_RENDERER="cairo", GTK_A11Y="none",
               G_DEBUG="fatal-warnings")
    for key in ("WAYLAND_DISPLAY", "DISPLAY", "SWAYSOCK"):
        env.pop(key, None)
    config = directory / "sway.conf"
    config.write_text("swaybg_command -\noutput * resolution 840x640\ndefault_border none\nxwayland disable\n")
    log = directory / "sway.log"
    with log.open("w") as stream:
        server = subprocess.Popen(["sway", "-c", config], env=env, stdout=stream, stderr=stream)
        try:
            def ready():
                display = next((p for p in directory.glob("wayland-*") if p.is_socket()), None)
                ipc = next((p for p in directory.glob("sway-ipc.*.sock") if p.is_socket()), None)
                if display is None or ipc is None:
                    return None
                try:
                    status = subprocess.run(["swaymsg", "-s", str(ipc), "-t", "get_outputs", "-r"],
                                            capture_output=True, text=True, timeout=1, check=True)
                    if any(output["active"] for output in json.loads(status.stdout)):
                        return dict(env, WAYLAND_DISPLAY=display.name, SWAYSOCK=str(ipc))
                except (subprocess.CalledProcessError, subprocess.TimeoutExpired, json.JSONDecodeError):
                    return None
                return None

            yield wait_for(ready, server)
        except Exception:
            print(log.read_text(), end="", flush=True)
            raise
        finally:
            stop(server)


def keyboard(exe, mode, directory, env):
    log = directory / f"{mode}.log"
    with log.open("w") as stream:
        app = subprocess.Popen([exe, mode], env=env, stdout=stream, stderr=stream)
        try:
            wait_for(lambda: f"ready {mode}:" in log.read_text(), app)
            subprocess.run(["wtype", "-s", "100", "X"], env=env, check=True, timeout=5)
            if app.wait(timeout=10) or f"result {mode}:" not in log.read_text():
                raise RuntimeError(f"Keyboard case failed: {mode}")
        finally:
            stop(app)
            print(log.read_text(), end="", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--native", action="store_true", help="Run zig build test-gtk in private Sway")
    parser.add_argument("executable", nargs="?")
    parser.add_argument("modes", nargs="*", default=["focused", "neighbor"])
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="zkit-gtk-") as temp:
        directory = Path(temp)
        with sway(directory) as env:
            if args.native:
                subprocess.run(["zig", "build", "test-gtk", "--summary", "all"], env=env, check=True, timeout=180)
            elif args.executable is not None:
                for case in args.modes:
                    keyboard(args.executable, case, directory, env)
            else:
                parser.error("pass the keyboard executable or --native")
