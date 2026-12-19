"""Check the Zig/LLVM debug output. Run from the experiment with Python 3."""
from collections import Counter
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent
EXPECTED = Counter(complete=2, mark=3, movePoint=4, score=1)


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def inspect(module, ir):
    # Look only at the generated component and our two external roots.
    # Ignore calls within the runtime itself (including scheduled UI callbacks).
    bodies = {}
    current = None
    with ir.open() as stream:
        for line in stream:
            if line.startswith("define "):
                current = None
                match = re.search(r'@([a-zA-Z0-9_.]+)\(', line)
                if match and match[1].startswith((module + ".", "probe.")):
                    current = match[1]
                    bodies[current] = []
            elif line.startswith("}"):
                current = None
            elif current and re.search(r'\b(?:call|invoke|callbr)\s', line):
                target = re.search(r'\b(?:call|invoke|callbr)\s.*?([@%](?:"[^"]+"|[\w.$-]+))\(', line)
                require(target, f"unparsed call in {current}: {line}")
                bodies[current].append(target[1])

    require(any(x.startswith("%") for x in bodies["probe.calibration"]),
            "missed deliberately indirect call")
    del bodies["probe.calibration"]
    for name, calls in bodies.items():
        require(all(x.startswith("@") for x in calls), f"indirect call in {name}")

    def helpers(fn):
        return [x[1:] for x in bodies[module + "." + fn] if x.startswith("@" + module + ".spec_")]

    all_helpers = [name for name in bodies if name.startswith(module + ".spec_")]
    count = Counter(re.search(r"\.spec_(\w+?)_\d+", name)[1] for name in all_helpers)
    require(count == EXPECTED, f"unexpected specialization counts {count}")
    require("@" + module + ".both" in bodies["probe.exercise"], "missing root call")
    both = helpers("both")
    require(len(both) == len(set(both)) == 2, "mixed handler needs two distinct calls")
    require(helpers("isolated") == both, "by-value boundary should still have two direct calls")
    require(helpers("scratch") == both[1:], "draft did not use plain version")
    require(helpers("choose") == both[:1], "dynamic index should retain one target")
    require(helpers("captured") == both, "mixed alias should split once")
    require(helpers("route") == both, "source branch must choose the same two calls")
    nested = [x for caller in both for x in bodies[caller] if ".spec_mark_" in x]
    nested += ["@" + x for x in helpers("backup")]
    require(len(nested) == len(set(nested)) == 3, "expected three nested field representations")
    require(set(helpers("markChosen")) == {x[1:] for x in nested if x != nested[1]},
            "source branch should choose two distinct field projections")
    pair = [x for fn in ("between", "deposit", "withdraw", "transfer") for x in helpers(fn)]
    require(len(pair) == len(set(pair)) == 4, "both argument origins must contribute to type")
    source = (ROOT / "zig-out" / (module + ".zig")).read_text()
    declarations = source.count("fn spec_")
    require(declarations == (4 if module == "generic" else 10), "unexpected helper source count")
    print(f"{module}: {declarations} helper declarations, {len(all_helpers)} LLVM definitions")
    for caller in ("both", "scratch", "choose", "route", "captured", "markChosen"):
        print(f"  {caller} -> {', '.join(helpers(caller))}")
    print("  direct calls only in inspected functions, indirect control detected")


if __name__ == "__main__":
    subprocess.run(["zig", "build"], cwd=ROOT, check=True)
    with tempfile.TemporaryDirectory() as tmp:
        for module in ("generic", "concrete"):
            ir = Path(tmp) / f"{module}.ll"
            subprocess.run([
                "zig", "build-obj", "-fllvm", "-fno-emit-bin",
                "-femit-llvm-ir=" + str(ir), "-O", "Debug",
                "--dep", "component", "--dep", "runtime", "--dep", "domain", "-Mroot=probe.zig",
                "--dep", "runtime", "--dep", "domain", "--dep", "access", f"-Mcomponent=zig-out/{module}.zig",
                "--dep", "domain", "-Mruntime=../011-observed-writes/runtime.zig",
                "-Mdomain=domain.zig", "-Maccess=access.zig"
            ], cwd=ROOT, check=True)
            inspect(module, ir)
