const std = @import("std");
const t = std.testing;
const p = @import("plain");
const app = @import("app");

test "decimal recurrence recomputes in source order" {
    try t.expect(!app.incremental);
    var rows = [_]p.Item{ .{ .digit = 2 }, .{ .digit = 3 }, .{ .digit = 5 } };
    var plan = try app.Plan.init(t.allocator, &rows);
    defer plan.deinit();
    try t.expectEqual(235, plan.total);
    app.set(&plan, &rows[1], 6);
    try t.expectEqual(3, plan.flush().rows);
    try t.expectEqual(265, plan.total);
    std.mem.swap(p.Item, &rows[0], &rows[2]);
    plan.swap(0, 2);
    try t.expectEqual(1, plan.flush().published);
    try t.expectEqual(562, plan.total);
}
