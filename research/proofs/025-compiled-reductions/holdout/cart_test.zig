const std = @import("std");
const t = std.testing;
const app = @import("app");
const p = @import("plain");

test "shopping cart, unconditional product" {
    var items: [127]p.Product = undefined;
    for (&items, 0..) |*item, i| item.* = .{ .quantity = i % 3, .cents = 10 + i };
    var shadow = items;
    var plan = try app.Plan.init(t.allocator, &items);
    defer plan.deinit();
    try t.expectEqual(p.subtotal(&shadow), plan.total);
    for (0..1024) |j| {
        const i = j % items.len;
        const quantity = j % 11;
        const prev = shadow[i].quantity;
        p.change(&shadow[i], quantity);
        app.change(&plan, &items[i], quantity);
        const w = plan.flush();
        try t.expectEqual(p.subtotal(&shadow), plan.total);
        try t.expectEqual(@as(usize, @intFromBool(prev != quantity)), w.published);
        if (app.incremental) try t.expect(w.rows <= 1);
    }
    try t.expectEqualDeep(shadow, items);
    try t.expect(app.incremental);
}
