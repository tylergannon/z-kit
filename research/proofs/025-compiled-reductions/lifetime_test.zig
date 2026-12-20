// Additional checks, separate from the frozen score.
const std = @import("std");
const t = std.testing;
const app = @import("app");
const p = @import("plain");

fn grow(a: std.mem.Allocator) !void {
    var rows: [65]p.Task = @splat(.{ .flags = .{ .urgent = true } });
    var plan = try app.Plan.init(a, rows[0..1]);
    defer plan.deinit();
    for (2..rows.len + 1) |n| {
        try plan.append(rows[0..n]);
        _ = plan.flush();
        app.finish(&plan, &rows[n - 1]);
        try t.expectEqual(1, plan.flush().published);
        try t.expectEqual(n - 1, plan.total);
    }
}

test "teardown after every failed allocation during init or growth" {
    try t.checkAllAllocationFailures(t.allocator, grow, .{});
}

test "adjacent drafts at both ends, grow into former draft, remove and reuse" {
    var backing: [5]p.Task = @splat(.{ .flags = .{ .urgent = true } });
    var plan = try app.Plan.init(t.allocator, backing[1..4]);
    defer plan.deinit();
    app.finish(&plan, &backing[0]);
    app.finish(&plan, &backing[4]);
    try t.expectEqual(0, plan.flush().rows);
    try t.expect(backing[0].done and backing[4].done);
    try plan.append(backing[1..5]);
    try t.expectEqual(1, plan.flush().published);
    try t.expectEqual(1, plan.total);
    plan.swapRemove(backing[1..4], 3);
    try t.expectEqual(1, plan.flush().published);
    try t.expectEqual(0, plan.total);
    app.toggle(&plan, &backing[4]);
    try t.expectEqual(0, plan.flush().rows);
    try plan.append(backing[1..5]);
    try t.expectEqual(0, plan.flush().published);
    app.finish(&plan, &backing[4]);
    try t.expectEqual(1, plan.flush().published);
    try t.expectEqual(1, plan.total);
}
