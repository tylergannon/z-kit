//! Checks selective wakes when a watched key changes.
const std = @import("std");
const g = @import("../root.zig");
const t = std.testing;

fn watchAndSelect(a: std.mem.Allocator) !void {
    var rt = g.Runtime.init(a);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const C = struct {
        rt: *g.Runtime,
        choice: g.RwSignal(u32),
        format: g.RwSignal(u32),
        saves: usize = 0,
        saved: u32 = 0,

        fn dep(c: *@This()) !u32 {
            try t.expect(g.Owner.current(c.rt) != null);
            return c.choice.get();
        }
        fn save(c: *@This(), value: u32, prev: ?u32) anyerror!void {
            try t.expect(g.Owner.current(c.rt) == null);
            try t.expectEqual(1, prev.?);
            c.saved = value + try c.format.get();
            c.saves += 1;
        }
    };
    var c = C{ .rt = &rt, .choice = try g.RwSignal(u32).new(owner, 1), .format = try g.RwSignal(u32).new(owner, 10) };
    _ = try g.watch(owner, &c, C.dep, C.save, false);
    const selector = try g.Selector(u32).new(owner, &c, C.dep);
    const Row = struct {
        key: u32,
        selector: g.Selector(u32),
        runs: usize = 0,
        selected: bool = false,

        fn draw(r: *@This()) !void {
            r.selected = try r.selector.selected(r.key);
            r.runs += 1;
        }
    };
    var rows: [3]Row = undefined;
    for (&rows, 1..) |*row, key| {
        row.* = .{ .key = @intCast(key), .selector = selector };
        _ = try g.RenderEffect.new(owner, row, Row.draw);
    }
    try rt.executor.runUntilIdle();
    try t.expectEqual(0, c.saves);
    try c.format.set(20);
    try c.choice.set(2);
    try rt.executor.runUntilIdle();
    try t.expectEqual(22, c.saved);
    try t.expectEqual(1, c.saves);
    try c.format.set(30);
    try t.expect(!rt.executor.hasWork());
    try t.expect(!rows[0].selected and rows[1].selected and !rows[2].selected);
    try t.expectEqual(2, rows[0].runs);
    try t.expectEqual(2, rows[1].runs);
    try t.expectEqual(1, rows[2].runs);
    selector.remove(3);
    selector.clear();
    selector.deinit();
}

test "watch isolates handler reads, selector wakes just two keys, allocation failure unwinds" {
    try t.checkAllAllocationFailures(t.allocator, watchAndSelect, .{});
}
