"""Test the tests against plausible mistakes in disposable copies."""
from pathlib import Path
from tempfile import TemporaryDirectory
import shutil
import subprocess

root = Path(__file__).resolve().parent


def run(folder, *errors):
    result = subprocess.run(["zig", "build", "test"], cwd=folder, text=True,
                            stderr=subprocess.STDOUT, stdout=subprocess.PIPE)
    if bool(errors) != bool(result.returncode) or any(e not in result.stdout for e in errors):
        raise RuntimeError(result.stdout)


def check(folder, name, before, after, case):
    dest = folder / name
    original = (root / name).read_text()
    if original.count(before) != 1:
        raise RuntimeError(before)
    dest.write_text(original.replace(before, after))
    run(folder, case, "TestExpectedEqual")
    print(f"Detected by {case}")
    dest.write_text(original)


with TemporaryDirectory() as temp:
    work = Path(temp)
    for src in root.glob("*.zig"):
        shutil.copy(src, work)
    run(work)
    check(work, "runtime.zig",
          "inline for (path[0 .. path.len - 1]) |f| r.store.notify(.{ .slot = r.slot, .field = f, .children = true });",
          "", "child write wakes aggregate")
    check(work, "runtime.zig", "inline for (path) |f| r.store.track(",
          "inline for (path[path.len - 1 ..]) |f| r.store.track(",
          "4096 batches")
    check(work, "runtime.zig", "r.ptr.* = value;", "_ = r.ptr.*;",
          "4096 batches")
