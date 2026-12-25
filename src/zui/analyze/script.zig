//! Resolves authored script declarations into the component lexical environment.
const std = @import("std");
const src = @import("../source.zig");
const plan = @import("../plan.zig");
const zig = @import("../parse/zig.zig");

pub fn analyze(s: *src.Source, script: ?src.Span) src.Error!plan.Script {
    const body = script orelse return .{ .declarations = &.{}, .symbols = &.{}, .has_props = false };
    const ast = try zig.tree(s, body, .zig);
    var symbols: std.ArrayList(plan.Symbol) = .empty;
    var declarations: std.ArrayList(plan.Declaration) = .empty;
    var previous = body.start;
    var has_props = false;
    for (ast.rootDecls()) |decl| {
        // Split only where leading trivia would shift a top-level declaration off column one.
        const start = body.start + ast.tokenStart(ast.firstToken(decl));
        if (start != previous and s.text[start - 1] != '\n') {
            const prefix = std.mem.trimEnd(u8, s.text[previous..start], " \t");
            if (prefix.len != 0) try declarations.append(s.arena, .{ .span = .{ .start = previous, .end = previous + prefix.len }, .kind = .decl });
            previous = start;
        }
        var buf: [1]std.zig.Ast.Node.Index = undefined;
        const func = ast.fullFnProto(&buf, decl);
        const token = if (func) |f| f.name_token orelse continue else if (ast.fullVarDecl(decl)) |v| v.ast.mut_token + 1 else {
            if (ast.fullContainerField(decl) != null) return s.unsupported(body.start + ast.tokenStart(ast.firstToken(decl)), "instance field");
            continue;
        };
        const name = ast.tokenSlice(token);
        const at = body.start + ast.tokenStart(token);
        if (std.mem.startsWith(u8, name, "zui_") or std.mem.eql(u8, name, "State") or std.mem.eql(u8, name, "mount"))
            return s.fail(at, "'{s}' is reserved for generated code", .{name});
        if (std.mem.eql(u8, name, "Props")) has_props = true;
        try symbols.append(s.arena, .{
            .name = .{ .start = at, .end = at + name.len },
            .kind = if (func != null) .handler else .module,
        });
    }
    if (previous < body.end) try declarations.append(s.arena, .{ .span = .{ .start = previous, .end = body.end }, .kind = .decl });
    return .{ .declarations = declarations.items, .symbols = symbols.items, .has_props = has_props };
}

pub fn expression(_: *src.Source, _: plan.Scope, span: src.Span) src.Error!plan.Expr {
    return .{ .span = span };
}
