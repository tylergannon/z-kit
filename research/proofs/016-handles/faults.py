"""Break the store on purpose, one fault at a time, and require the tests to
notice each. store.zig is restored afterwards. Run with Python 3 and Zig 0.17.1.
"""
from pathlib import Path
import subprocess
import sys

HERE = Path(__file__).resolve().parent
STORE = HERE / "store.zig"

FAULTS = [
    ("a write wakes no one",
     "    } else ptr.* = value;\n    rec.core.wake(&rec.heads[leaf]);",
     "    } else ptr.* = value;"),
    ("a write always wakes, even when the value is the same",
     "    if (same(T, ptr.*, value)) return;\n    if (T == Text) {",
     "    if (T == Text) {"),
    ("a field's position is ignored, so siblings share readers",
     ".leaf = h.leaf + comptime leafOffset(T, name), .gen = h.gen",
     ".leaf = h.leaf, .gen = h.gen"),
    ("reading a struct subscribes to its first leaf only",
     "for (rec.heads[h.leaf..][0..leaves]) |*head| rec.core.track(head);",
     "rec.core.track(&rec.heads[h.leaf]);"),
    ("a removed item's handles stay valid",
     "            slot.rec.gen +%= 1;\n", ""),
    ("removal tells no reader of that key",
     "            slot.rec.gen +%= 1;\n            s.core.wake(&slot.presence);",
     "            slot.rec.gen +%= 1;"),
    ("a returning key tells no one",
     "            s.order.insertAssumeCapacity(i, .{ .slot = slot, .key = key });\n            s.core.wake(&slot.presence);",
     "            s.order.insertAssumeCapacity(i, .{ .slot = slot, .key = key });"),
    ("readers of the list's shape are never told",
     "            s.last = change;\n            s.core.wake(&s.shape);",
     "            s.last = change;"),
    ("a reorder is announced even when nothing moved",
     "            if (std.sort.isSorted(Entry, s.order.items, ctx, by)) return;\n", ""),
    ("the store keeps the caller's text instead of a copy",
     'const copy: Text = if (value.len == 0) "" else try rec.core.a.dupe(u8, value);\n        if (ptr.len != 0) rec.core.a.free(ptr.*);',
     "const copy: Text = value;"),
    ("replaced text is never freed",
     "        if (ptr.len != 0) rec.core.a.free(ptr.*);\n        ptr.* = copy;",
     "        ptr.* = copy;"),
    ("a removed item's text is never freed",
     "            freeText(Item, s.core.a, &slot.value);\n            slot.present = false;",
     "            slot.present = false;"),
    ("swapping two values wakes no one",
     "    std.mem.swap(T, pa, pb);\n    if (ra) |rec| rec.core.wake(&rec.heads[la]);\n    if (rb) |rec| rec.core.wake(&rec.heads[lb]);",
     "    std.mem.swap(T, pa, pb);"),
    ("borrowed values are not compared afterwards",
     "    if (!same(T, ptr.*, old.*)) rec.core.wake(&rec.heads[leaf]);",
     "    if (false) rec.core.wake(&rec.heads[leaf]);"),
    ("absent keys are never released",
     "                if (!slot.present) s.release(slot);",
     "                if (false) s.release(slot);"),
    ("a view that asks for an absent key is not told when it arrives",
     "            s.core.track(&slot.presence);\n            return if (slot.present) handle(slot) else null;\n        }\n\n        pub fn has",
     "            return if (slot.present) handle(slot) else null;\n        }\n\n        pub fn has"),
    ("an insert is reported at the wrong place",
     "            s.reshape(.{ .insert = i });", "            s.reshape(.{ .insert = 0 });"),
    ("a removal is reported at the wrong place",
     "            s.reshape(.{ .remove = i });", "            s.reshape(.{ .remove = 0 });"),
    ("a swap is reported but the rows are not moved",
     "                    std.mem.swap(Row, &e.rows.items[at[0]], &e.rows.items[at[1]]);", "                    _ = at;"),
    ("several changes are treated as the last one alone",
     "            const one = e.seen + 1 == e.s.shaped;", "            const one = true;"),
]


def main():
    original = STORE.read_text()
    missed = []
    try:
        for name, old, new in FAULTS:
            if original.count(old) != 1:
                raise SystemExit(f"fault does not apply exactly once: {name}")
            STORE.write_text(original.replace(old, new))
            p = subprocess.run(["zig", "build", "test"], cwd=HERE, capture_output=True, text=True)
            caught = p.returncode != 0
            print(("caught  " if caught else "MISSED  ") + name, flush=True)
            if not caught:
                missed.append(name)
            elif "compilation errors" in p.stderr:
                print("        (by the compiler, not by a test)")
    finally:
        STORE.write_text(original)
    print(f"{len(FAULTS) - len(missed)} of {len(FAULTS)} caught")
    sys.exit(1 if missed else 0)


if __name__ == "__main__":
    main()
