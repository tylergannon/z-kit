"""A disposable live-edit test of both generators and the recording host."""
from pathlib import Path
import os
import selectors
import shutil
import signal
import subprocess
import tempfile
import time

HERE = Path(__file__).resolve().parent


def check(directory):
    source = directory / "relay.zui"
    helpers = directory / "actions.zig"
    original = source.read_text()
    rules = helpers.read_text()
    changed = original.replace('"Open"', '"Ready"', 1)
    retarget = changed.replace("model.sel_pos", "model.sel_id", 1)
    bonus = rules.replace("+| 1", "+| 2")
    # The sequence swaps the two open tasks, toggles the pin, and adds a point
    # to the cursor. Retargeting just the cursor label must visibly disagree.
    normal = "1 2 1 2:1:0 1:0:1 3:1:0 4:0:0 | Open Done"
    renamed = normal.replace("Open", "Ready")
    doubled = renamed.replace("1:0:1", "1:0:2")
    changes = [
        (None, None, normal),
        (source, changed, renamed),
        (helpers, bonus, doubled),
        (source, retarget, doubled.replace("Ready", "Done")),
        (source, original, doubled.replace("Ready", "Open")),
        (helpers, rules, normal),
    ]
    process = subprocess.Popen(
        ["zig", "build", "trace", "--watch", "-fincremental", "--verbose",
         "--summary", "all", "--color", "off", "--", "uf+"],
        cwd=directory, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        start_new_session=True,
    )
    log = bytearray()
    try:
        with selectors.DefaultSelector() as poll:
            poll.register(process.stdout, selectors.EVENT_READ)
            for path, value, expected in changes:
                start = len(log)
                if path:
                    path.write_text(value)
                deadline = time.monotonic() + 60
                while True:
                    if not poll.select(max(0, deadline - time.monotonic())):
                        raise RuntimeError(f"no build result for {expected!r}")
                    data = os.read(process.stdout.fileno(), 65536)
                    if not data:
                        raise RuntimeError("watcher stopped")
                    log.extend(data)
                    out = log[start:].decode(errors="replace")
                    if "Build Summary:" in out:
                        break
                traces = [line for line in out.splitlines() if line.startswith("1 2 1 ")]
                if len(traces) != 4 or traces[-1] != expected:
                    raise RuntimeError((expected, traces))
                generated = directory / "zig-out/generated"
                ui = (generated / "component.zig").read_text()
                domain = (generated / "values.zig").read_text()
                if ('"Ready"' in ui) != ('"Ready"' in source.read_text()):
                    raise RuntimeError("stale component")
                if ("+| 2" in domain) != ("+| 2" in helpers.read_text()):
                    raise RuntimeError("stale action")
                print(path.name if path else "baseline", traces[-1], flush=True)
        launches = [line for line in log.splitlines()
                    if b"build-exe " in line and b"--name relay-trace " in line]
        if len(launches) != 1 or b"-fincremental" not in launches[0]:
            raise RuntimeError(f"expected one incremental compiler launch, found {len(launches)}")
        print("PASS six revisions through one logged relay-trace compiler launch")
    except Exception:
        print(log[-3500:].decode(errors="replace"))
        raise
    finally:
        if process.poll() is None:
            os.killpg(process.pid, signal.SIGTERM)
        process.wait(timeout=10)
        process.stdout.close()

    for path, bad, expected in [
        (source, original.replace("model.sel_pos", "model.alias", 1), "UnknownSelection"),
        (helpers, rules.replace("task.done = !task.done;", "save(task);"), "OnlyAssignments"),
    ]:
        good = path.read_text()
        path.write_text(bad)
        result = subprocess.run(["zig", "build", "generate", "--color", "off"],
                                cwd=directory, capture_output=True, text=True, timeout=60)
        path.write_text(good)
        if not result.returncode or "error: " + expected not in result.stderr:
            raise RuntimeError((expected, result.stderr[-2000:]))
        print("PASS rejected", path.name, expected)

    # A legal but wrong binding must get past the compiler and fail the oracle.
    source.write_text(original.replace('else "0"', 'else "1"'))
    result = subprocess.run(["zig", "build", "test", "--color", "off"],
                            cwd=directory, capture_output=True, text=True, timeout=60)
    if not result.returncode or "FAIL case 1 (startup)" not in result.stderr:
        raise RuntimeError(("oracle missed bad checkbox", result.stderr[-2000:]))
    print("PASS oracle caught a compiled checkbox stuck on")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        for name in ("003-mutator-escape", "004-list-identity", "006-compiled-list",
                     "007-checked-helper", HERE.name):
            dest = Path(tmp) / name
            dest.mkdir()
            for file in (HERE.parent / name).iterdir():
                if file.suffix in (".zig", ".zui", ".c", ".py"):
                    shutil.copyfile(file, dest / file.name)
        check(Path(tmp) / HERE.name)
