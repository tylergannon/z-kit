"""The independent review's three stress cases, compiled for the control.

Sources come from the review's own generator, unchanged. Run with Python 3,
Zig 0.17.1 with LLVM, and GNU size.
"""
from pathlib import Path
import importlib.util
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
PROOFS = HERE.parent
LAB = PROOFS / "013-mixed-calls"
REVIEW = PROOFS.parent / "reviews" / "013-independent" / "growth.py"

spec = importlib.util.spec_from_file_location("review", REVIEW)
review = importlib.util.module_from_spec(spec)
spec.loader.exec_module(review)


def measure(tmp, n, case):
    src = tmp / "sample.ui.zig"
    src.write_text(review.source(n, case))
    mixed = case == "draft"
    probe = tmp / "probe.zig"
    probe.write_text('const ui = @import("component");\n'
                     'const d = @import("domain");\n'
                     'export fn exercise(c: *@import("control").Session' +
                     (', draft: *d.Task' if mixed else '') +
                     ') void { c.call(ui.start, .{' + ('draft' if mixed else '') + '}); }\n')
    modules = [
        "--dep", "component", "--dep", "control", "--dep", "domain", f"-Mroot={probe}",
        "--dep", "domain", "--dep", "ui", f"-Mcomponent={src}",
        "--dep", "domain", "--dep", "runtime", f"-Mcontrol={HERE}/control.zig",
        "--dep", "domain", f"-Mruntime={PROOFS}/011-observed-writes/runtime.zig",
        f"-Mdomain={LAB}/domain.zig", f"-Mui={LAB}/ui.zig",
    ]
    ir = tmp / "out.ll"
    subprocess.run(["zig", "build-obj", "-fllvm", "-fno-emit-bin", "-femit-llvm-ir=" + str(ir),
                    "-O", "Debug", *modules], cwd=tmp, check=True)
    with ir.open() as f:
        defined = [line for line in f if line.startswith("define ")]
    finish = sum("@sample.ui.finish(" in line for line in defined)
    stages = sum("@sample.ui.stage" in line for line in defined)
    if finish != 1 or stages != n:
        raise RuntimeError((n, case, finish, stages))
    obj = tmp / "out.o"
    subprocess.run(["zig", "build-obj", "-fllvm", "-O", "fast", "-fstrip",
                    "-femit-bin=" + str(obj), *modules], cwd=tmp, check=True)
    report = subprocess.check_output(["size", "-A", obj], text=True)
    sections = [int(s.split()[1]) for s in report.splitlines() if s.startswith(".text")]
    if not sections:
        raise RuntimeError("No ELF .text sections")
    print(case, n, finish, sum(sections), flush=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        print("case choices debug_defs_of_finish fast_text_bytes")
        for n in (1, 2, 4, 6, 7, 8):
            for case in ("rows", "paths", "draft"):
                measure(Path(directory), n, case)
