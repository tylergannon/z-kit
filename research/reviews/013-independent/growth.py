"""Count specializations in proof 013. Run with Python 3 and Zig 0.17.1."""
from pathlib import Path
import argparse
import subprocess
import tempfile

PROOFS = Path(__file__).resolve().parents[2] / "proofs"
LAB = PROOFS / "013-mixed-calls"
BITS = [f"{row}.{field}.{bit}" for row in ("a", "b")
        for field in ("flags", "backup") for bit in ("done", "urgent")]


def source(n, case):
    # All eight input bits are independent. Writes happen after the last choice.
    mixed = case == "draft"
    second = "draft" if mixed else "&s.tasks[1]"
    field = "backup" if case == "paths" else "flags"
    lines = [
        'const d = @import("domain");',
        'const Board = @import("ui").State(d.Model);',
        'pub fn start(s: *Board' + (', draft: *d.Task' if mixed else '') + ') void {',
        f'    stage0(&s.tasks[0], {second});', '}',
    ]
    names = []
    params = []
    for i in range(n):
        header = ", ".join(["a: *d.Task", "b: *d.Task", *params])
        last = i == n - 1
        callee = "finish" if last else f"stage{i+1}"
        args = ", ".join(([] if last else ["a", "b"]) + names + ["target"])
        lines += [f"fn stage{i}({header}) void {{",
                  f"    const target = if ({BITS[i]}) &a.flags else &b.{field};",
                  f"    {callee}({args});", "}"]
        names.append(f"x{i}")
        params.append(f"x{i}: *d.Flags")
    lines += [f"fn finish({', '.join(params)}) void {{"]
    lines += [f"    {name}.done = !{name}.done;" for name in names]
    return "\n".join(lines + ["}", ""])


def measure(tmp, n, case, sizes):
    src = tmp / "sample.ui.zig"
    src.write_text(source(n, case))
    probe = tmp / "probe.zig"
    probe.write_text('const ui = @import("component");\n'
                     'const d = @import("domain");\n'
                     'export fn exercise(s: *@import("runtime").Store' +
                     (', draft: *d.Task' if case == "draft" else '') +
                     ') void { ui.start(s' + (', draft' if case == "draft" else '') + '); }\n')
    expected = 1 if case == "rows" else 2 ** n
    for mode in ("concrete", "generic"):
        out = tmp / (mode + ".zig")
        p = subprocess.run([tmp / "lower", mode, src, out], capture_output=True, text=True)
        if p.returncode:
            if mode == "concrete" and "TooManySpecializations" in p.stderr:
                concrete = "limit"
                continue
            raise RuntimeError(p.stderr)
        count = out.read_text().count("fn spec_finish_")
        if mode == "concrete":
            concrete = count
            if count != expected:
                raise RuntimeError((n, case, mode, count))
        elif count != 1:
            raise RuntimeError((n, case, mode, count))
    # Measure Zig's instantiations even when the lowerer emitted a single declaration.
    ir = tmp / "out.ll"
    modules = [
        "--dep", "component", "--dep", "runtime", "--dep", "domain", f"-Mroot={probe}",
        "--dep", "runtime", "--dep", "domain", "--dep", "access", f"-Mcomponent={out}",
        "--dep", "domain", f"-Mruntime={PROOFS}/011-observed-writes/runtime.zig",
        f"-Mdomain={LAB}/domain.zig", f"-Maccess={LAB}/access.zig",
    ]
    subprocess.run(["zig", "build-obj", "-fllvm", "-fno-emit-bin", "-femit-llvm-ir=" + str(ir),
                    "-O", "Debug", *modules], cwd=tmp, check=True)
    with ir.open() as f:
        definitions = sum(line.startswith("define ") and "@generic.spec_finish_" in line for line in f)
    result = [case, n, concrete, count, definitions]
    if sizes:
        obj = tmp / "out.o"
        subprocess.run(["zig", "build-obj", "-fllvm", "-O", "fast", "-fstrip",
                        "-femit-bin=" + str(obj), *modules], cwd=tmp, check=True)
        report = subprocess.check_output(["size", "-A", obj], text=True)
        sections = [int(s.split()[1]) for s in report.splitlines() if s.startswith(".text")]
        if not sections:
            raise RuntimeError("No ELF .text sections")
        result.append(sum(sections))
    print(*result, flush=True)
    if definitions != expected:
        raise RuntimeError((n, case, definitions, expected))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--sizes", action="store_true", help="include ELF code sections using GNU size")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as directory:
        tmp = Path(directory)
        subprocess.run(["zig", "build-exe", LAB / "lower.zig", "-femit-bin=" + str(tmp / "lower")],
                       cwd=tmp, check=True)
        print("case choices concrete_decls generic_decls generic_debug_defs" + (" fast_text_bytes" if args.sizes else ""))
        for n in (1, 2, 4, 6, 7, 8):
            for case in ("rows", "paths", "draft"):
                measure(tmp, n, case, args.sizes)
