#!/usr/bin/env python3
"""Send real Wayland keys to a mapped todo window in private Sway."""
import argparse
from contextlib import contextmanager
import json
import os
from pathlib import Path
import socket
import struct
import subprocess
import tempfile
import threading
import time

SCREEN = (840, 640)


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
    config.write_text("swaybg_command -\noutput * resolution %dx%d\ndefault_border none\nxwayland disable\n" % SCREEN)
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


@contextmanager
def pointer(directory, env):
    """A mouse for the seat, which has none of its own. Gives what moves it and what works its button."""
    with socket.socket(socket.AF_UNIX) as wire:
        wire.settimeout(5)
        wire.connect(str(directory / env["WAYLAND_DISPLAY"]))

        def text(value):
            data = value.encode() + b"\0"
            return struct.pack("=I", len(data)) + data.ljust(-(-len(data) // 4) * 4, b"\0")

        def send(target, opcode, *parts):
            body = b"".join(p if isinstance(p, bytes) else struct.pack("=I", p) for p in parts)
            wire.sendall(struct.pack("=II", target, (len(body) + 8) << 16 | opcode) + body)

        def read(size):
            data = b""
            while len(data) < size:
                if not (more := wire.recv(size - len(data))):
                    raise RuntimeError("Sway closed the connection")
                data += more
            return data

        def until(done):
            while True:
                target, head = struct.unpack("=II", read(8))
                body = read((head >> 16) - 8)
                if target == 1 and head & 0xffff == 0:
                    raise RuntimeError(f"Wayland error: {body!r}")
                if target == done:
                    return
                if target == registry and head & 0xffff == 0:
                    size = struct.unpack_from("=I", body, 4)[0]
                    names[body[8:7 + size].decode()] = struct.unpack_from("=I", body)[0]

        registry, first, manager, mouse, second = range(2, 7)
        names = {}
        send(1, 1, registry)
        send(1, 0, first)
        until(first)
        kind = "zwlr_virtual_pointer_manager_v1"
        send(registry, 0, names[kind], text(kind), 1, manager)
        send(manager, 0, 0, mouse)
        send(1, 0, second)
        until(second)

        def now():
            return time.monotonic_ns() // 1_000_000 & 0xffffffff

        def move(x, y):
            send(mouse, 1, now(), x, y, *SCREEN)
            send(mouse, 4)

        def button(down):
            send(mouse, 2, now(), 0x110, down)
            send(mouse, 4)

        yield {"move": move, "button": button}


@contextmanager
def mouse_on_request(directory, env):
    """
    Does what a test writes in a file, and then deletes the file: plug, move X Y, button 0 or 1, unplug.
    The mouse is not there all the time, as GTK warns of a window hidden under it and shown again.
    """
    asked, over = directory / "mouse", threading.Event()

    def orders():
        while not over.wait(0.002):
            if asked.exists():
                word, *numbers = asked.read_text().split()
                yield word, [int(n) for n in numbers]
                asked.unlink(missing_ok=True)

    def serve():
        for word, _ in (todo := orders()):
            assert word == "plug", word
            with pointer(directory, env) as mouse:
                mouse["plug"] = lambda: None  # Left in by a test that fell over.
                asked.unlink()
                for word, numbers in todo:
                    if word == "unplug":
                        break
                    mouse[word](*numbers)

    server = threading.Thread(target=serve, daemon=True)
    server.start()
    try:
        yield dict(env, ZKIT_MOUSE=str(asked))
    finally:
        over.set()
        server.join()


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
                with mouse_on_request(directory, env) as env:
                    subprocess.run(["zig", "build", "test-gtk", "--summary", "all"], env=env, check=True, timeout=180)
            elif args.executable is not None:
                for case in args.modes:
                    keyboard(args.executable, case, directory, env)
            else:
                parser.error("pass the keyboard executable or --native")
