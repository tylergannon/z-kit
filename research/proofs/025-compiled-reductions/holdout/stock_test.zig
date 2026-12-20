const std = @import("std");
const t = std.testing;
const app = @import("app");
const p = @import("plain");

test "inventory, nested predicate, dynamic availability" {
    var bins: [131]p.Bin = @splat(.{ .in_stock = 5, .blocked = true });
    var shadow = bins;
    var plan = try app.Plan.init(t.allocator, &bins);
    defer plan.deinit();
    try t.expectEqual(p.freeBins(&shadow), plan.total);
    for (0..1024) |j| {
        const i = j % bins.len;
        const before = plan.total;
        const was_blocked = shadow[i].blocked;
        const n = j % 9;
        app.reserve(&plan, &bins[i], n);
        p.reserve(&shadow[i], n);
        const w = plan.flush();
        if (app.incremental) try t.expect(w.rows <= @as(usize, @intFromBool(!was_blocked)));
        try t.expectEqual(p.freeBins(&shadow), plan.total);
        try t.expectEqual(@as(usize, @intFromBool(before != plan.total)), w.published);
        app.block(&plan, &bins[i], !was_blocked);
        p.block(&shadow[i], !was_blocked);
        const second = plan.flush();
        if (app.incremental) try t.expectEqual(1, second.rows);
        try t.expectEqual(p.freeBins(&shadow), plan.total);
    }
    try t.expectEqualDeep(shadow, bins);
    try t.expect(app.incremental);
}
