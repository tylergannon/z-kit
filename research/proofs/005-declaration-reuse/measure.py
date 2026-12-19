"""Q006. Read Zig 0.17.1's private compiler messages, one update at a time."""
from pathlib import Path
import os
import shutil
import signal
import struct
import subprocess as sp
import sys
import tempfile

HERE = Path(__file__).resolve().parent
INPUT = HERE.parent / "001-reactive-zig"
ZIG = sys.argv[1] if len(sys.argv) > 1 else "zig"
HEADER = struct.Struct("<II")
REPORT = struct.Struct("<88xIIII")  # Stats, LLVM bytes, files, decls, flags
DECL = struct.Struct("<IIQQQ")  # file index, sema_count, three durations
VERSION, ERRORS, DIGEST, INPUTS, TIME, CONFIG = 0, 1, 2, 6, 11, 13
EXIT, UPDATE = 0, 1


def require(ok, detail):
    if not ok:
        raise RuntimeError(detail)


def parse(report):
    llvm, nfiles, ndecls, flags = REPORT.unpack_from(report)
    require(flags == 0, "expected the native non-LLVM backend")
    offset = REPORT.size + llvm

    def name():
        nonlocal offset
        end = report.index(0, offset)
        value = report[offset:end].decode()
        offset = end + 1
        return value

    files = [name() for _ in range(nfiles)]
    rows = {}
    nanos = 0
    main_ns = 0
    for _ in range(ndecls):
        decl = name()
        index, count, sema_ns, *_ = DECL.unpack_from(report, offset)
        offset += DECL.size
        nanos += sema_ns
        if files[index] in ("badge.zig", "signals.zig", "host.zig"):
            key = (files[index], decl)
            require(key not in rows and count > 0, (key, count))
            rows[key] = count
            if key == ("host.zig", "main"):
                main_ns = sema_ns
    require(offset == len(report), "unrecognized compiler report layout")
    if os.getenv("VERBOSE"):
        print(f"All files: {ndecls} rows, {nanos} reported sema ns, {main_ns} in host/main")
    return rows


def send(proc, tag):
    proc.stdin.write(HEADER.pack(tag, 0))
    proc.stdin.flush()


def receive(proc):
    header = proc.stdout.read(HEADER.size)
    require(len(header) == HEADER.size, "compiler stopped before sending a header")
    tag, size = HEADER.unpack(header)
    body = proc.stdout.read(size)
    require(len(body) == size, "truncated compiler message")
    return tag, body


def update(proc, work):
    send(proc, UPDATE)
    rows = binary = None
    while True:
        tag, body = receive(proc)
        if tag == ERRORS:
            require(body == bytes(8), f"compilation failed: {body[-1024:]!r}")
            require(binary and rows is not None, "missing artifact or report")
            return rows, sp.check_output([binary], stderr=sp.STDOUT, timeout=10).decode().split()
        if tag == TIME:
            require(rows is None, "duplicate report")
            rows = parse(body)
        elif tag == DIGEST:
            require(len(body) == 17, "unexpected digest length")
            binary = work / "cache" / "o" / body[1:].hex() / "probe"
        else:
            require(tag in (CONFIG, INPUTS), f"unexpected compiler message {tag}")


def generate(work, source):
    (work / "badge.zui").write_text(source)
    sp.run([work.parent / "instrument", "badge.zui", "next.zig"], cwd=work, check=True)
    os.replace(work / "next.zig", work / "badge.zig")


def trial(work, peers):
    base = (INPUT / "badge.zui").read_text() + "\n"
    # A runtime loop avoids thousands of comptime formatting operations in main.
    readers = ", ".join(f"peer{i}" for i in range(peers))
    transforms = ", ".join(f"scalar{i}" for i in range(peers))
    base += f"pub const readers = [_]*const fn (*State) usize{{{readers}}};\n"
    base += f"pub const transforms = [_]*const fn (usize) usize{{{transforms}}};\n"
    base += "pub fn readIndex(model: *State) usize { return model.selected; }\n"
    for i in range(peers):
        base += f"pub fn peer{i}(model: *State) usize {{ return model.selected; }}\n"
        base += f"pub fn scalar{i}(selected: usize) usize {{ return selected; }}\n"

    generate(work, base)
    command = [ZIG, "build-exe", "-fincremental", "--listen=-", "--time-report",
               "--dep", "badge", "-Mroot=host.zig", "--dep", "signals",
               "-Mbadge=badge.zig", "-Msignals=signals.zig", "--name", "probe",
               "--cache-dir", "cache"]
    with sp.Popen(command, cwd=work, stdin=sp.PIPE, stdout=sp.PIPE) as proc:
        try:
            require(receive(proc) == (VERSION, b"0.17.1"), "requires Zig 0.17.1")
            check_edits(proc, work, peers, base)
            send(proc, EXIT)
            require(proc.wait(timeout=10) == 0, "compiler exited unsuccessfully")
        finally:
            if proc.poll() is None:
                proc.kill()


def check_edits(proc, work, peers, base):
    badge = ("badge.zig", "badge")
    siblings = {("badge.zig", f"peer{i}") for i in range(peers)}
    scalars = {("badge.zig", f"scalar{i}") for i in range(peers)}
    original = (work / "badge.zig").read_bytes()
    forward = None
    print(f"\n{peers} pairs        rows  sema  peers scalar   label eval len bytes sums")
    for edit, source, label, length in [
        ("cold", base, "done", 2),
        ("same file", base, "done", 2),
        ("comment", base + "// unchanged logic\n", "done", 2),
        ("restore", base, "done", 2),
        ("label", base.replace('"done"', '"closed"'), "closed", 2),
        ("restore", base, "done", 2),
        ("index", base.replace("[model.selected]", "[0]"), "-", 2),
        ("restore", base, "done", 2),
        ("array +1", base.replace("[2]Task", "[3]Task"), "done", 3),
        ("restore", base, "done", 2),
        ("array +18", base.replace("[2]Task", "[20]Task"), "done", 20),
        ("restore", base, "done", 2),
    ]:
        generate(work, source)
        generated = (work / "badge.zig").read_bytes()
        require((generated == original) == (source == base), f"{edit}: unexpected generator output")
        rows, output = update(proc, work)
        touched = rows.keys() & siblings
        projected = rows.keys() & scalars
        print(f"{edit:16} {len(rows):4} {sum(rows.values()):5} {len(touched):6} {len(projected):6}   {' '.join(output)}")
        if os.getenv("VERBOSE"):
            print(" ".join(f"{f}/{n}={c}" for (f, n), c in sorted(rows.items()) if (f, n) not in siblings | scalars))
        expected = [label, "1" if label == "-" else "2", str(length),
                    str(32 if length == 20 else 16), str(peers), str(peers), str(peers)]
        require(output == expected, (edit, output, expected))
        if edit == "cold":
            require(siblings | scalars <= rows.keys() and badge in rows, "unreachable cold control")
        if edit in ("same file", "comment"):
            require(not rows, (edit, rows))
        if edit in ("label", "index"):
            require(rows.keys() == {badge}, (edit, rows))
        if edit.startswith("array"):
            require(touched == siblings and not projected, (edit, rows))
            require({badge, ("host.zig", "main"), ("badge.zig", "readIndex")} <= rows.keys(), (edit, rows))
        if edit == "restore":
            require(rows == forward, ("asymmetric restoration", rows, forward))
        forward = rows


def timeout(*_):
    raise TimeoutError("compiler probe exceeded 180s")


if __name__ == "__main__":
    signal.signal(signal.SIGALRM, timeout)
    signal.alarm(180)
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        sp.run([ZIG, "build-exe", INPUT / "instrument.zig", "-femit-bin=instrument"],
               check=True, cwd=root)
        for n in ((1024, 4096) if os.getenv("LARGE") else (0, 32, 256)):
            work = root / str(n)
            work.mkdir()
            shutil.copyfile(HERE / "host.zig", work / "host.zig")
            shutil.copyfile(INPUT / "signals.zig", work / "signals.zig")
            trial(work, n)
