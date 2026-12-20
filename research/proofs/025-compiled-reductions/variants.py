"""Additional authoring probes, outside the frozen trial. Run after zig build."""
from pathlib import Path
import subprocess
import tempfile

# Same application written a few ways, followed by non-local controls.
cases = {
    "by_value": ("r", "if (r.active) n += r.amount;"),
    "local": ("*r", "const ok = r.active; if (ok) n += r.amount;"),
    "continue": ("*r", "if (!r.active) continue; n += r.amount;"),
    "two_terms": ("*r", "if (r.active) n += 1; if (r.amount > 1) n += 1;"),
    "plain_plus": ("*r", "if (r.active) n = n + r.amount;"),
    "snapshot": ("*r", "const copy = r.*; if (copy.active) n += copy.amount;"),
    "alias": ("*r", "const f = &r.active; if (f.*) n += r.amount;"),
    "early_return": ("*r", "if (!r.active) return n; n += r.amount;"),
    "prefix_guard": ("*r", "if (r.active and r.amount >= n) n += r.amount;"),
    "first_via_helper": ("*r", "if (eligible(r, &rows[0])) n += 1;"),
}

source = """
pub const Row = struct { active: bool = false, amount: usize = 0 };

fn eligible(row: *const Row, first: *const Row) bool {
    return row.amount >= first.amount;
}

pub fn score(rows: []const Row) usize {
    var n: usize = 0;
    for (rows) |CAPTURE| {
        BODY
    }
    return n;
}

pub fn set(row: *Row, value: usize, active: bool) void {
    row.amount = value;
    row.active = active;
}
"""

test = """
const app = @import("app");
const p = @import("plain");
const std = @import("std");
const t = std.testing;
test "shape" {
    var rows: [31]p.Row = @splat(.{});
    var shadow = rows;
    var plan = try app.Plan.init(t.allocator, &rows);
    defer plan.deinit();
    try t.expectEqual(p.score(&shadow), plan.total);
    for (0..1024) |j| {
        const before = plan.total;
        const i = j % rows.len;
        p.set(&shadow[i], j % 7, j % 5 != 1);
        app.set(&plan, &rows[i], j % 7, j % 5 != 1);
        const work = plan.flush();
        try t.expectEqual(p.score(&shadow), plan.total);
        try t.expectEqual(@as(usize, @intFromBool(plan.total != before)), work.published);
        if (app.incremental) try t.expect(work.rows <= 1);
    }
    try t.expectEqualDeep(shadow, rows);
    std.debug.print("mode={s} ", .{if (app.incremental) "incremental" else "scan"});
}
"""


def run(directory, strategy, capture, body):
    plain = directory / "app.zui.zig"
    plain.write_text(source.replace("CAPTURE", capture).replace("BODY", body))
    output = directory / "generated.zig"
    suite = directory / "suite.zig"
    suite.write_text(test)
    subprocess.run(["zig-out/bin/lower-" + strategy, plain, output], check=True)
    log = subprocess.check_output([
        "zig", "test", "--dep", "plain", "--dep", "app", f"-Mroot={suite}",
        f"-Mplain={plain}", "--dep", "plain", "--dep", "runtime", f"-Mapp={output}",
        "--dep", "plain", f"-Mruntime={strategy}/runtime.zig",
    ], stderr=subprocess.STDOUT, text=True)
    return log.split("mode=")[1].split()[0]


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as temp:
        failed = False
        for name, args in cases.items():
            for strategy in ("handles", "addresses"):
                try:
                    result = run(Path(temp), strategy, *args)
                except subprocess.CalledProcessError as error:
                    print(error.output)
                    result = "failed"
                    failed = True
                print(name, strategy, result, flush=True)
        raise SystemExit(int(failed))
