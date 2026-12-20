"""Run a second author program through the native tools and count LLVM definitions.

Requires Python 3 and a Zig build with LLVM. Each input bit controls an
independent live vs draft pointer. Keep all choices reachable from C.
"""
import argparse
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent
STRATEGIES = ("handles", "addresses")


def program(n):
    args = ", ".join(f"p{i}: *Task" for i in range(n))
    writes = "\n".join(f"    change(p{i});" for i in range(n))
    targets = ",\n".join(
        f"        if (bits & {1 << i} != 0) &xs[{i}] else &ys[{i}]" for i in range(n)
    )
    return f'''const d = @import("domain");
const Task = d.Task;

pub fn apply(xs: []Task, ys: []Task, bits: u8) void {{
    batch(
{targets},
    );
}}

fn batch({args}) void {{
{writes}
}}

fn change(p: *Task) void {{
    p.done = !p.done;
}}
'''


PROBE = '''const d = @import("domain");
const sample = @import("app");
export fn exercise(ctx: *d.Context, draft: *[8]d.Task, bits: u8) void {
    sample.apply(ctx, ctx.rows, draft, bits);
}
'''


def measure(tmp, strategy, n):
    src = tmp / "input.zui.zig"
    src.write_text(program(n))
    generated = tmp / "candidate.zig"
    tool = ROOT / "zig-out" / "bin" / f"lower-{strategy}"
    subprocess.run([tool, src, generated], check=True)
    ir = tmp / "candidate.ll"
    modules = [
        "--dep", "domain", "--dep", "app", "-Mroot=probe.zig",
        "--dep", "domain", "--dep", "runtime", "-Mapp=candidate.zig",
        "--dep", "domain", f"-Mruntime={ROOT / strategy}/runtime.zig",
        f"-Mdomain={ROOT}/domain.zig",
    ]
    subprocess.run(["zig", "build-obj", "-fllvm", "-fno-emit-bin",
                    f"-femit-llvm-ir={ir}", "-O", "debug", *modules],
                   cwd=tmp, check=True)
    with ir.open() as stream:
        names = [m[1] for line in stream if line.startswith("define ")
                 if (m := re.search(r'@candidate\.([^(]+)\(', line))]
    print(strategy, n, len(program(n)), generated.stat().st_size, ", ".join(names), flush=True)
    if sorted(names) != ["apply", "batch", "change"]:
        raise RuntimeError(f"expected exactly one body per function, found {names}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reactivity", choices=STRATEGIES)
    choice = parser.parse_args().reactivity
    subprocess.run(["zig", "build", *([f"-Dreactivity={choice}"] if choice else [])],
                   cwd=ROOT, check=True)
    print("strategy choices input_bytes generated_bytes debug_definitions")
    with tempfile.TemporaryDirectory() as directory:
        tmp = Path(directory)
        (tmp / "probe.zig").write_text(PROBE)
        for mode in ((choice,) if choice else STRATEGIES):
            for width in (1, 2, 4, 8):
                measure(tmp, mode, width)
