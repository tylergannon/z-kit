//! Owns formula syntax diagnostics at the boundary from source to arena-backed expressions.
const std = @import("std");
const ast = @import("ast.zig");
const Lexer = @import("lexer.zig").Lexer;

/// Source includes '='. Retain the arena for as long as the expression is used.
pub fn parse(arena: std.mem.Allocator, source: []const u8) !*const ast.Expr {
    var lexer: Lexer = .{ .source = source };
    if (lexer.next().kind != .equals) return error.ExpectedFormula;
    const token = lexer.next();
    if (token.kind == .end) return error.ExpectedExpression;
    if (token.kind != .number or lexer.next().kind != .end) return error.Unsupported;
    const value = try std.fmt.parseFloat(f64, source[token.start..token.end]);
    if (!std.math.isFinite(value)) return error.NumberOutOfRange;
    const expr = try arena.create(ast.Expr);
    expr.* = .{ .literal = .{ .number = value } };
    return expr;
}
