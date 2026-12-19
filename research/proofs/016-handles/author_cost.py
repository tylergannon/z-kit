"""Count what an author writes differently for handles. Compares each plain
file with its handle version, ignoring comments, blank lines and imports.
"""
from pathlib import Path
import difflib

HERE = Path(__file__).resolve().parent
PAIRS = [
    ("013 handlers", [HERE.parent / "013-mixed-calls" / "mixed.ui.zig"], HERE / "mixed.h.zig"),
    ("015 list commands and text", [HERE.parent / "015-keyed-list" / "list.ui.zig", HERE / "titles.ui.zig"], HERE / "list.h.zig"),
]


def code(paths):
    out = []
    for path in paths:
        for line in path.read_text().splitlines():
            text = line.strip()
            if not text or text.startswith("//") or "@import" in text or text.startswith(("const Board", "pub const Board", "const Task =", "const Flags =", "const Allocator")):
                continue
            out.append(text)
    return out


for name, plain, handle in PAIRS:
    a, b = code(plain), code([handle])
    same = sum(block.size for block in difflib.SequenceMatcher(None, a, b, autojunk=False).get_matching_blocks())
    signatures = sum(1 for line in b if line.startswith(("pub fn", "fn")) and line not in a)
    print(f"{name}: plain {len(a)} lines, handles {len(b)} lines, unchanged {same}, "
          f"changed or added {len(b) - same}, of which function signatures {signatures}")
