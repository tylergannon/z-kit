"""The independent review's three growth cases, written against handles.

Each line of the review's generator is kept, with a pointer parameter turned
into a handle. Counts compiled bodies in debug LLVM IR, as the review does,
and the size of optimized code. Run with Python 3, Zig 0.17.1 with LLVM, and
GNU size. `--write` saves the eight-choice sources used by the tests.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
PROOFS = HERE.parent
LAB = PROOFS / "013-mixed-calls"
BITS = [f'{row}.child("{field}").child("{bit}").get()' for row in ("a", "b")
        for field in ("flags", "backup") for bit in ("done", "urgent")]


def source(n, case):
    # All eight input bits are independent. Writes happen after the last choice.
    mixed = case == "draft"
    second = "draft" if mixed else "s.at(1)"
    field = "backup" if case == "paths" else "flags"
    lines = [
        'const ui = @import("board");',
        'pub fn start(s: *ui.Board' + (', draft: ui.Task' if mixed else '') + ') void {',
        f'    stage0(s.at(0), {second});', '}',
    ]
    names = []
    params = []
    for i in range(n):
        header = ", ".join(["a: ui.Task", "b: ui.Task", *params])
        last = i == n - 1
        callee = "finish" if last else f"stage{i+1}"
        args = ", ".join(([] if last else ["a", "b"]) + names + ["target"])
        lines += [f"fn stage{i}({header}) void {{",
                  f'    const target = if ({BITS[i]}) a.child("flags") else b.child("{field}");',
                  f"    {callee}({args});", "}"]
        names.append(f"x{i}")
        params.append(f"x{i}: ui.Flags")
    lines += [f"fn finish({', '.join(params)}) void {{"]
    lines += [f'    {name}.child("done").set(!{name}.child("done").get());' for name in names]
    return "\n".join(lines + ["}", ""])


def measure(tmp, n, case):
    src = tmp / "sample.h.zig"
    src.write_text(source(n, case))
    mixed = case == "draft"
    probe = tmp / "probe.zig"
    probe.write_text('const sample = @import("component");\n'
                     'const ui = @import("board");\n'
                     'const d = @import("domain");\n'
                     'const h = @import("store");\n'
                     'export fn exercise(s: *ui.Board' + (', draft: *d.Task' if mixed else '') +
                     ') void { sample.start(s' + (', h.plain(draft)' if mixed else '') + '); }\n')
    modules = [
        "--dep", "component", "--dep", "board", "--dep", "domain", "--dep", "store", f"-Mroot={probe}",
        "--dep", "board", f"-Mcomponent={src}",
        "--dep", "domain", "--dep", "store", f"-Mboard={HERE}/board.zig",
        f"-Mstore={HERE}/store.zig", f"-Mdomain={LAB}/domain.zig",
    ]
    ir = tmp / "out.ll"
    subprocess.run(["zig", "build-obj", "-fllvm", "-fno-emit-bin", "-femit-llvm-ir=" + str(ir),
                    "-O", "Debug", *modules], cwd=tmp, check=True)
    with ir.open() as f:
        defined = [line for line in f if line.startswith("define ")]
    finish = sum("@sample.h.finish(" in line for line in defined)
    stages = sum("@sample.h.stage" in line for line in defined)
    handles = sum("Handle(" in line for line in defined)
    if stages != n:
        raise RuntimeError((n, case, finish, stages))
    obj = tmp / "out.o"
    subprocess.run(["zig", "build-obj", "-fllvm", "-O", "fast", "-fstrip",
                    "-femit-bin=" + str(obj), *modules], cwd=tmp, check=True)
    report = subprocess.check_output(["size", "-A", obj], text=True)
    sections = [int(s.split()[1]) for s in report.splitlines() if s.startswith(".text")]
    if not sections:
        raise RuntimeError("No ELF .text sections")
    print(case, n, finish, handles, len(defined), sum(sections), flush=True)
    return finish


if __name__ == "__main__":
    if "--write" in sys.argv:
        for case in ("rows", "paths", "draft"):
            (HERE / f"stress_{case}.h.zig").write_text(
                f'// Output of source(8, "{case}") in growth.py, unedited below.\n' + source(8, case))
        sys.exit(0)
    with tempfile.TemporaryDirectory() as directory:
        print("case choices debug_defs_of_finish debug_defs_of_handle_methods debug_defs_total fast_text_bytes")
        worst = 0
        for n in (1, 2, 4, 6, 7, 8):
            for case in ("rows", "paths", "draft"):
                worst = max(worst, measure(Path(directory), n, case))
        if worst != 1:
            raise SystemExit(f"FAIL: a helper compiled to {worst} bodies")
