//! Proves syntax changes against raw formula source without evaluating expressions.
const std = @import("std");
const parse = @import("parser.zig").parse;

test "formula input requires a marker and an expression" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectError(error.ExpectedFormula, parse(arena.allocator(), "42"));
    try std.testing.expectError(error.ExpectedExpression, parse(arena.allocator(), "=  "));
    const expr = try parse(arena.allocator(), "= 42");
    try std.testing.expectEqual(42, expr.literal.number);
}
