"""Reconstruct the first trial and demonstrate that two bad optimizations fail."""
from hashlib import sha256
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory

root = Path(__file__).resolve().parent


def check_hashes(folder, records):
    for line in (root / records).read_text().splitlines():
        digest, filename = line.split()
        if sha256((folder / filename).read_bytes()).hexdigest() != digest:
            raise RuntimeError(f"Changed input {filename}")


def run(folder, args, expect=()):
    p = subprocess.run(args.split(), cwd=folder, stderr=subprocess.STDOUT,
                       stdout=subprocess.PIPE, text=True)
    if bool(p.returncode) != bool(expect) or any(s not in p.stdout for s in expect):
        raise RuntimeError(f"{args}\n{p.stdout}")


def change(folder, name, before, after):
    p = folder / name
    code = p.read_text()
    if code.count(before) != 1:
        raise RuntimeError(f"Missing or ambiguous substitution in {name}")
    p.write_text(code.replace(before, after))


def copy(folder):
    for path in root.glob("*.zig"):
        shutil.copyfile(path, folder / path.name)


check_hashes(root, "frozen.sha256")
if not (root / "extended.zig").read_bytes().startswith((root / "base.zig").read_bytes()):
    raise RuntimeError("The original bindings were modified")

editor = ("zig test --dep domain --dep plain --dep compiled -Mroot=replay.zig "
          "-Mdomain=domain.zig --dep domain -Mplain=extended.zig --dep domain -Mcompiled=generated.zig")
graph = ("zig test --dep domain --dep views --dep instrumented --dep indexed "
         "-Mroot=graph_integration.zig -Mdomain=graph.zig --dep domain -Mviews=graph_views.zig "
         "--dep domain -Minstrumented=generic.zig --dep domain -Mindexed=special.zig")
with TemporaryDirectory() as temp:
    work = Path(temp)
    copy(work)
    for name in ("restore.patch", "replay.zig"):
        shutil.copyfile(root / "first" / name, work / name)
    run(work, "patch --batch -p0 -i restore.patch")
    check_hashes(work, "first/checksums.sha256")
    run(work, "zig test --dep domain --dep plain -Mroot=control.zig -Mdomain=domain.zig "
              "--dep domain -Mplain=extended.zig")
    run(work, "zig run lower.zig -- extended.zig generated.zig")
    run(work, editor)
    print("Original host passed the later editor trace including plain Zig")
    run(work, "zig run lower.zig -- graph_views.zig generic.zig")
    run(work, "zig run indexed_lower.zig -- graph_views.zig special.zig")
    # The later suite uses WithReads. Restrict the first replay to its original API.
    suite = (work / "graph_integration.zig").read_text().split("const Indexed =")[0]
    suite = suite.replace("Plain, Generic, Indexed", "Plain, Generic")
    suite = suite.replace("if (Host == Indexed) 1 else items.len", "items.len")
    (work / "graph_integration.zig").write_text(suite)
    run(work, graph, ("only non-sentinel byte slices are snapshotted",))
    print("Original snapshot code rejected the graph")
    copy(work)
    run(work, graph)
    change(work, "engine.zig", " or !std.mem.eql(Mask, &u.reads, &u.target.reads)", "")
    run(work, graph, ("same text, different witness", "changed", "same", "TestExpectedEqual"))
    print("Dropping rewiring on equal output produced a stale blocker")
    copy(work)
    change(work, "shape.zig", "return std.mem.eql(u8, a, b);", "return true;")
    run(work, editor, ("Fix login", "Fix logon", "TestExpectedEqual"))
    print("Comparing lengths alone missed the in-place rename")
