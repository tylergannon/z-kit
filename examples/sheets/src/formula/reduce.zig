//! Owns range aggregation rules independently of the order in which cells are fetched.
const ast = @import("ast.zig");
const t = @import("../types.zig");

/// Input is in row-major order. Never silently treat unsupported data as zero.
pub fn reduce(function: ast.Function, values: []const t.Value) !t.Value {
    if (values.len != 0) return error.Unsupported;
    return switch (function) {
        .SUM, .COUNT, .COUNTA => .{ .number = 0 },
        .AVERAGE => .{ .err = .{ .code = .div_zero } },
        else => error.Unsupported,
    };
}
