const std = @import("std");
const t = std.testing;
const app = @import("app");
const p = @import("plain");

test "accumulator read inside the guard is order dependent" {
    var steps: [99]p.Step = @splat(.{ .threshold = 1 });
    var shadow = steps;
    var plan = try app.Plan.init(t.allocator, &steps);
    defer plan.deinit();
    try t.expectEqual(0, plan.total);
    for (0..1024) |j| {
        const i = if (j % 2 == 0) 0 else j % steps.len;
        const before = plan.total;
        p.revise(&shadow[i], j % 7);
        app.revise(&plan, &steps[i], j % 7);
        const w = plan.flush();
        try t.expectEqual(p.reached(&shadow), plan.total);
        try t.expectEqual(@as(usize, @intFromBool(before != plan.total)), w.published);
        if (!app.incremental) try t.expectEqual(steps.len, w.rows);
    }
    try t.expectEqualDeep(shadow, steps);
    try t.expect(!app.incremental);
}
