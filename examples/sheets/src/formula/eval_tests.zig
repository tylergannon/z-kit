//! Proves evaluation changes from hand-built expressions without importing the parser.
const std = @import("std");
const eval = @import("eval.zig");
const reduce = @import("reduce.zig").reduce;
const t = @import("../types.zig");

test "a bound reference reads from its sheet and a deleted one reports REF" {
    const Reader = struct {
        fn read(ptr: *anyopaque, address: t.Address) !t.Value {
            const target: *t.Address = @ptrCast(@alignCast(ptr));
            target.* = address;
            return .{ .number = 4 };
        }
    };
    var target: t.Address = undefined;
    const other: t.SheetId = @fromBackingInt(@intCast(2));
    const cell = try t.CellCoord.init(2, 3);
    const ctx: eval.Context = .{
        .arena = std.testing.allocator,
        .current = .{ .sheet = .first, .cell = cell },
        .data = &target,
        .read = Reader.read,
    };
    const result = try eval.evaluate(ctx, &.{ .reference = .{ .sheet = .{ .bound = other }, .cell = cell, .absolute_col = true } });
    try std.testing.expectEqual(4, result.number);
    try std.testing.expectEqual(t.Address{ .sheet = other, .cell = cell }, target);
    const missing = try eval.evaluate(ctx, &.{ .reference = .{ .sheet = .deleted, .cell = cell } });
    try std.testing.expectEqual(.ref, missing.err.code);
    try std.testing.expectError(error.Unsupported, eval.evaluate(ctx, &.unsupported));
}

test "empty ranges distinguish SUM from AVERAGE" {
    try std.testing.expectEqual(0, (try reduce(.SUM, &.{})).number);
    try std.testing.expectEqual(.div_zero, (try reduce(.AVERAGE, &.{})).err.code);
}
