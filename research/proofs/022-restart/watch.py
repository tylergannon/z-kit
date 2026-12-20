"""A verified one-handler edit in an isolated Zig watch session."""
import os
from pathlib import Path
import re
import select
import shutil
import signal
import subprocess as sp
import tempfile
import time
from contextlib import contextmanager

HERE = Path(__file__).resolve().parent
now = time.monotonic_ns


def ms(start):
    return round((now() - start) / 1e6, 3)


def require(condition, detail):
    if not condition:
        raise RuntimeError(detail)


def handlers(count):
    # Each entry has a distinct, reachable body, even when only one is edited.
    rows = ["const Handler = *const fn(u32) u32;"]
    for i in range(count):
        rows.append(f"fn handle{i}(x: u32) u32 {{ return x +% {i}; }}")
    rows.append("const table = [_]Handler{" + ",".join(f"handle{i}" for i in range(count)) + "};")
    rows.append("pub fn revision() u32 { var n: u32 = 0; for (table) |f| n +%= f(0);"
                f" return n -% {count * (count - 1) // 2}; }}")
    return "\n".join(rows) + "\n"


def await_line(proc, timeout=15):
    # Unbuffered reads prevent a second line from being hidden from select.
    require(select.select([proc.stdout], [], [], timeout)[0], f"timeout: {proc.args}")
    line = proc.stdout.readline()
    require(line, f"unexpected exit: {proc.args}")
    return line.decode().rstrip("\n")


class Compiler:
    def __init__(self, root, count, incremental, stock):
        self.source = root / "handlers.zig"
        self.original = handlers(count)
        self.source.write_text(self.original)
        self.exe = root / ("zig-out/bin/restart" if stock else "candidate")
        args = ["zig", "build", "--watch", "--debounce", "5", "--color", "off", "--summary", "all",
                "-fincremental" if incremental else "-fno-incremental"]
        if not stock:
            args.append("publish")
        self.proc = sp.Popen(args, cwd=root, stdout=sp.PIPE, stderr=sp.STDOUT,
                             bufsize=0, start_new_session=True)

    def build(self, revision):
        if revision != 0:
            replacement = str(revision) if revision > 0 else '@compileError("intentional failure")'
            content = self.original.replace("x +% 0;", f"x +% {replacement};", 1)
            self.source.write_text(content)
        log = ""
        while True:
            log += await_line(self.proc, 180 if revision == 0 else 30) + "\n"
            result = re.search(r"Build Summary: (\d+)/(\d+) steps succeeded", log)
            if result and result[1] != result[2]:
                require(revision < 0 and "intentional failure" in log, log)
                return
            # A single save can yield another summary with a cached compile.
            # Read through the compile step before accepting this notification.
            if result and "compile exe restart debug native " in log[result.end():]:
                if "compile exe restart debug native success" in log[result.end():]:
                    require(revision >= 0, log)
                    return
                require("compile exe restart debug native cached" in log, log)
                log = ""

    def close(self):
        if self.proc.poll() is None:
            os.killpg(self.proc.pid, signal.SIGTERM)
        self.proc.wait(timeout=5)
        self.proc.stdout.close()


@contextmanager
def compiler(count, incremental, stock=False):
    with tempfile.TemporaryDirectory(prefix="zk22-") as tmp:
        root = Path(tmp)
        for path in [*HERE.glob("*.zig"), HERE / "gtk.h"]:
            shutil.copyfile(path, root / path.name)
        start = now()
        build = Compiler(root, count, incremental, stock)
        try:
            build.build(0)
            print(f"handlers={count} initial_build_ms={ms(start)} bytes={build.exe.stat().st_size}", flush=True)
            require(sp.check_output([build.exe, "--revision"]) == b"0\n", "bad baseline")
            yield build
        finally:
            build.close()
