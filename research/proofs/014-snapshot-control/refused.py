"""Compile 013's fourteen refused sources as ordinary Zig.

The text is read out of 013's lower.zig. The fixtures are fragments, so the
handler's three parameters are marked used; nothing else is altered.
Run with Python 3 and Zig 0.17.1.
"""
from pathlib import Path
import re
import subprocess
import tempfile

LAB = Path(__file__).resolve().parents[1] / "013-mixed-calls"
HEAD = 'const d = @import("domain");'
PREAMBLE = HEAD + '\nconst Project = @import("ui").State(d.Model);\n'
BEGIN = PREAMBLE + "pub fn act(s:*Project,draft:*d.Task,i:usize) void { _ = .{ s, draft, i }; "
CASE = re.compile(r'\.\{ (begin|preamble) \+\+ "(.*)", error\.(\w+) \},')
ROOT = ('const m = @import("fixture");\n'
        'comptime {\n'
        '    if (@hasDecl(m, "act")) _ = &m.act;\n'
        '    if (@hasDecl(m, "see")) _ = &m.see;\n'
        '}\n')


def main():
    cases = CASE.findall((LAB / "lower.zig").read_text())
    if len(cases) != 14:
        raise RuntimeError(len(cases))
    print("refusal zig_verdict first_error")
    with tempfile.TemporaryDirectory() as directory:
        tmp = Path(directory)
        (tmp / "root.zig").write_text(ROOT)
        for start, body, refusal in cases:
            (tmp / "fixture.zig").write_text((BEGIN if start == "begin" else PREAMBLE) + body + "\n")
            p = subprocess.run(
                ["zig", "build-obj", "-fno-emit-bin", "--dep", "fixture", "-Mroot=root.zig",
                 "--dep", "domain", "--dep", "ui", "-Mfixture=fixture.zig",
                 f"-Mdomain={LAB}/domain.zig", f"-Mui={LAB}/ui.zig"],
                cwd=tmp, capture_output=True, text=True)
            errors = [line.split("error: ", 1)[1] for line in p.stderr.splitlines() if "error: " in line]
            if p.returncode and not errors:
                raise RuntimeError(p.stderr)
            print(refusal, "compiles" if p.returncode == 0 else "rejected", "|", errors[0] if errors else "-")


if __name__ == "__main__":
    main()
