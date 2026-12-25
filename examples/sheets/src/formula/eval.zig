//! Owns scalar evaluation rules for bound expressions supplied by recalculation.
const std = @import("std");
const t = @import("../types.zig");
const ast = @import("ast.zig");

/// Resolve only active references. Returned text borrows a cell or the evaluation arena.
pub const Context = struct {
    arena: std.mem.Allocator,
    current: t.Address,
    data: *anyopaque,
    read: *const fn (*anyopaque, t.Address) anyerror!t.Value,
};

pub fn evaluate(ctx: Context, expr: *const ast.Expr) anyerror!t.Value {
    return switch (expr.*) {
        .literal => |value| value,
        .unknown_name => .{ .err = .{ .code = .name, .origin = ctx.current } },
        .reference => |ref| {
            const sheet = switch (ref.sheet) {
                .local => ctx.current.sheet,
                .bound => |id| id,
                .deleted => return .{ .err = .{ .code = .ref, .origin = ctx.current } },
                .named => return error.Unsupported,
            };
            return ctx.read(ctx.data, .{ .sheet = sheet, .cell = ref.cell });
        },
        .range, .unary, .binary, .call, .unsupported => error.Unsupported,
    };
}
