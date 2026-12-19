"""Replay native SDL events, check reference semantics, then inspect Cairo pixels."""
import ctypes as c
from ctypes.util import find_library
import math
import os
from pathlib import Path
import subprocess
import sys
import tempfile

from oracle import expected_trace, first_difference


def function(lib, name, result, *args):
    fn = getattr(lib, "cairo_" + name)
    fn.restype, fn.argtypes = result, args
    return fn


cairo = c.CDLL(find_library("cairo"))
load = function(cairo, "image_surface_create_from_png", c.c_void_p, c.c_char_p)
destroy = function(cairo, "surface_destroy", None, c.c_void_p)
width = function(cairo, "image_surface_get_width", c.c_int, c.c_void_p)
height = function(cairo, "image_surface_get_height", c.c_int, c.c_void_p)
stride = function(cairo, "image_surface_get_stride", c.c_int, c.c_void_p)
data = function(cairo, "image_surface_get_data", c.c_void_p, c.c_void_p)


def check_pixels(path, line, scale=1.0):
    fields, labels = line.split(" | ")
    pos, pin, visible, *rows = fields.split()
    tasks = [tuple(map(int, row.split(":"))) for row in rows]
    image = load(os.fsencode(path))
    try:
        if (width(image), height(image)) != (math.ceil(1100 * scale), math.ceil(720 * scale)):
            raise ValueError(f"unexpected surface size in {path}")
        base, pitch = data(image), stride(image)

        def color(x, y, expected):
            x, y = int(x * scale), int(y * scale)
            got = c.c_uint32.from_address(base + y * pitch + 4 * x).value & 0xFFFFFF
            if got != expected:
                raise ValueError(f"{path} at {x},{y}: {got:06x} != {expected:06x} for {line}")

        # Interior pixels avoid typeface, antialiasing, and checkmark strokes.
        step = 360 // max(len(tasks), 4)
        for i, (ticket, done, _) in enumerate(tasks):
            cy = 170 + i * step + step // 2
            background = 0xE9EFFF if i == int(pos) else 0xFFFFFF
            color(90, cy, background)
            color(120, cy - 7, 0x137455 if done else 0xFFFFFF)
            marked = visible == "1" and ticket == int(pin)
            color(483, cy, 0xFFEEE1 if marked else background)
        for y, label in zip((84, 350), labels.split()):
            if label in ("Open", "Done"):
                color(719, y + 114, 0xE0F5EB if label == "Done" else 0xF3F5F6)
    finally:
        destroy(image)


def run(exe, root, events, expected, full):
    option = "--full-replay" if full else "--replay"
    command = [exe, option, str(root), *events]
    result = subprocess.run(command, env=dict(os.environ, SDL_VIDEODRIVER="dummy"),
                            capture_output=True, text=True, timeout=60)
    if result.returncode:
        raise RuntimeError((command, result.stderr))
    difference = first_difference(expected, result.stdout.splitlines())
    if difference:
        raise ValueError((command, difference))
    records = [tuple(map(int, line.split()[1:])) for line in result.stderr.splitlines()
               if line.startswith("paint ")]
    if len(records) != len(expected) or len(list(root.glob("*.png"))) != len(records):
        raise ValueError("missing frame")
    for i, (number, mask, count) in enumerate(records, 1):
        if number != i or count < 1 or (full and mask != 31):
            raise ValueError((i, number, mask, count))
    return records


def scenarios():
    yield "tour exit", ["g", "n", "g", "f"], ["", "r", "ru", "ru", "ruf"]
    yield "tour", ["850,40"] + ["890,40"] * 12, "ruf+i1tiabxav"
    yield "clicks", ["100,565", "770,562", "880,295", "990,384", "f",
                     "220,210", "760,295", "990,384", "580,119", "950,563",
                     "580,565", "580,119", "950,563"], "uf+if1tiabxav"
    # Repeat at 63/64 and 5/4 backing scales. These used to leave translucent
    # edge pixels because a partial clear blended the background a second time.
    for width_px, height_px in [(1083, 709), (1375, 900)]:
        keys = "u+biiv"
        yield "scale", ["--size", str(width_px), str(height_px), *keys], keys
    for keys in ("u++bvbiivb1p2pv", "aaaa8+1xxxxxxxxtaiipf", "bxavrp+dtfjkuu"):
        yield keys, list(keys), keys
    # A checkbox changes the selection and value in a single commit.
    yield "checkbox", ["120,215", "120,395"], ["", "1t", "1t3t"]


def main(exe):
    total = reduced = 0
    for name, events, commands in scenarios():
        expected = (expected_trace(commands) if isinstance(commands, str)
                    else [expected_trace(prefix)[-1] for prefix in commands])
        with tempfile.TemporaryDirectory() as tmp:
            partial, full = Path(tmp) / "partial", Path(tmp) / "full"
            actual = run(exe, partial, events, expected, False)
            baseline = run(exe, full, events, expected, True)
            for (number, mask, count), (_, _, all_count) in zip(actual, baseline):
                file = f"{number:03d}.png"
                if (partial / file).read_bytes() != (full / file).read_bytes():
                    raise ValueError(f"{name} diverged at {file}")
                scale = round(int(events[1]) * 64 / 1100) / 64 if name == "scale" else 1
                check_pixels(partial / file, expected[number - 1], scale)
                if mask != 31:
                    if count >= all_count:
                        raise ValueError("region omitted without saving commands")
                    reduced += 1
                total += 1
            if name == "tour" and actual[-1][1] & 2:
                raise ValueError("a stale delivery repainted the task list")
    if not reduced:
        raise ValueError("renderer never skipped work")
    print(f"PASS {total} SDL frames agree with Python and full redraw, {reduced} partial paints")


if __name__ == "__main__":
    main(str(Path(sys.argv[1]).resolve()))
