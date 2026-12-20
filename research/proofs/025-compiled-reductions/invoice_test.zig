const std = @import("std");
const t = std.testing;
const p = @import("plain");
const app = @import("app");

test "weighted sum, dynamic inputs, cancellation without transient overflow or double publication" {
    try t.expect(app.incremental);
    var rows: [257]p.Line = @splat(.{});
    rows[1] = .{ .billed = true, .units = 1, .rate = std.math.maxInt(usize) };
    var shadow = rows;
    var plan = try app.Plan.init(t.allocator, &rows);
    defer plan.deinit();
    try t.expectEqual(p.total(&shadow), plan.total);
    app.charge(&plan, &rows[0], 1, std.math.maxInt(usize));
    p.charge(&shadow[0], 1, std.math.maxInt(usize));
    try t.expectEqual(0, plan.flush().rows);
    app.bill(&plan, &rows[0], true);
    p.bill(&shadow[0], true);
    app.bill(&plan, &rows[1], false);
    p.bill(&shadow[1], false);
    const work = plan.flush();
    try t.expectEqual(0, work.published);
    try t.expectEqual(2, work.rows);
    try t.expectEqual(p.total(&shadow), plan.total);
    app.charge(&plan, &rows[0], 2, 3);
    p.charge(&shadow[0], 2, 3);
    try t.expectEqual(1, plan.flush().rows);
    try t.expectEqual(p.total(&shadow), plan.total);
    var prng = std.Random.DefaultPrng.init(0x25);
    const rand = prng.random();
    for (0..1024) |_| {
        const before = p.total(&shadow);
        for (0..8) |_| {
            const i = rand.uintLessThan(usize, rows.len);
            const b = rand.boolean();
            const u = rand.uintLessThan(usize, 100);
            const r = rand.uintLessThan(usize, 100);
            app.charge(&plan, &rows[i], u, r);
            app.bill(&plan, &rows[i], b);
            p.charge(&shadow[i], u, r);
            p.bill(&shadow[i], b);
        }
        const w = plan.flush();
        const expected = p.total(&shadow);
        try t.expectEqual(expected, plan.total);
        try t.expectEqual(@as(usize, @intFromBool(expected != before)), w.published);
        try t.expect(w.rows <= 8);
        try t.expectEqualDeep(shadow, rows);
    }
}
