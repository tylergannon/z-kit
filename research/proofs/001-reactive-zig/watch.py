"""Exercise the stock Zig watcher on a disposable copy of this proof (POSIX)."""

import argparse
import os
from pathlib import Path
import selectors
import shutil
import signal
import subprocess
import tempfile
import time


def check_watch(directory, direct=False):
    source = directory / "badge.zui"
    original = source.read_text()
    if original.count('"done"') != 1 or original.count("[model.selected]") != 1:
        raise RuntimeError("expected one editable label and one dynamic index")

    baseline = "select row 1: done (evaluations=2)"
    revisions = [
        (original, baseline),
        (original.replace('"done"', '"closed"'), "select row 1: closed (evaluations=2)"),
        (original.replace("[model.selected]", "[0]"), "select row 1: (no patch) (evaluations=1)"),
        (original, baseline),
    ]
    if direct:
        # Keep the staging step as an independent witness of generator output.
        # Only change the module path supplied to the resident compiler.
        build = directory / "build.zig"
        text = build.read_text()
        stable = '.{ .relative = .{ .base = .install_prefix, .sub_path = "badge.zig" } }'
        if text.count(stable) != 1:
            raise RuntimeError("expected one staged module path")
        build.write_text(text.replace(stable, "output"))
        revisions = revisions[:2]

    process = subprocess.Popen(
        ["zig", "build", "run", "--watch", "-fincremental", "--verbose",
         "--summary", "all", "--color", "off"],
        cwd=directory,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        start_new_session=True,
    )
    log = bytearray()
    try:
        with selectors.DefaultSelector() as events:
            events.register(process.stdout, selectors.EVENT_READ)
            for revision, expected in revisions:
                start = len(log)
                if start:
                    source.write_text(revision)
                deadline = time.monotonic() + 60
                while True:
                    if not events.select(max(0, deadline - time.monotonic())):
                        raise RuntimeError(f"timed out waiting for {expected!r}")
                    chunk = os.read(process.stdout.fileno(), 65536)
                    if not chunk:
                        raise RuntimeError("watch stopped unexpectedly")
                    log.extend(chunk)
                    output = log[start:].decode(errors="replace")
                    marker = "select row 1:" if direct else expected
                    if marker in output and "Build Summary:" in output[output.index(marker):]:
                        break

                generated = (directory / "zig-out/badge.zig").read_text()
                tracks_selection = "model.read(&model.value.selected)" in generated
                if tracks_selection != ("[model.selected]" in revision):
                    raise RuntimeError("generated reads disagree with the edited binding")
                label = '"closed"' if '"closed"' in revision else '"done"'
                if label not in generated:
                    raise RuntimeError("generated label disagrees with the edited binding")
                if direct:
                    actual = next(line for line in output.splitlines() if "select row 1:" in line)
                    if actual not in (expected, baseline):
                        raise RuntimeError(f"unexpected control output: {actual}")
                    print(f"direct output path, generated {label}, observed {actual}", flush=True)
                else:
                    print(expected, flush=True)

        launches = [line for line in log.splitlines()
                    if b"build-exe " in line and b"--name badge-demo " in line]
        if len(launches) != 1 or b"-fincremental" not in launches[0]:
            raise RuntimeError("expected a single incremental badge compiler launch")
        print(f"{len(revisions)} runs, one verbose -fincremental badge compiler launch.")
    except Exception:
        print(log.decode(errors="replace"))
        raise
    finally:
        if process.poll() is None:
            os.killpg(process.pid, signal.SIGTERM)
        process.wait(timeout=5)
        process.stdout.close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--compare-paths", action="store_true")
    args = parser.parse_args()
    root = Path(__file__).resolve().parent
    for direct in ([True, False] if args.compare_paths else [False]):
        with tempfile.TemporaryDirectory() as tmp:
            for path in [*root.glob("*.zig"), root / "badge.zui"]:
                shutil.copyfile(path, Path(tmp) / path.name)
            check_watch(Path(tmp), direct)
