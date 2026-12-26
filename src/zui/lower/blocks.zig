//! Owns lexical scopes for branches, rows and local snippet parameters.
const std = @import("std");
const src = @import("../source.zig");
const syntax = @import("../syntax.zig");
const plan = @import("../plan.zig");
const script = @import("../analyze/script.zig");
const zig = @import("../parse/zig.zig");

pub fn conditional(s: *src.Source, site: plan.Site, scope: plan.Scope, arms: []const syntax.Arm, lower: plan.LowerBody) src.Error![]const plan.Arm {
    const result = try s.arena.alloc(plan.Arm, arms.len);
    for (arms, result, 0..) |arm, *dest, i| {
        var branch = scope;
        branch.path = try std.fmt.allocPrint(s.arena, "{s}_arm_{d}", .{ site.name, i });
        dest.* = .{
            .condition = if (arm.condition) |cond| try script.expression(s, scope, cond) else null,
            .body = try lower(s, branch, arm.body),
        };
    }
    return result;
}

fn checkName(s: *src.Source, span: src.Span) src.Error!void {
    const name = span.text(s);
    if (!std.zig.isValidId(name) or std.zig.primitives.isPrimitive(name) or std.mem.eql(u8, name, "_"))
        return s.fail(span.start, "expected an identifier, found '{s}'", .{name});
}

/// Declarations extend only the remainder of this body. Resolve the RHS
/// with a temporary self binding so Zig members and captures are not mistaken
/// for recursion. No constant is lowered to a mounted node.
pub fn constant(s: *src.Source, scope: plan.Scope, decl: syntax.Constant) src.Error!plan.Symbol {
    try checkName(s, decl.name);
    const ident = decl.name.text(s);
    for (scope.symbols) |prev| {
        if (std.mem.eql(u8, prev.name.text(s), ident))
            return s.fail(decl.name.start, "duplicate @const binding '{s}'", .{ident});
    }
    const parent = scope.parent.?;
    if (parent.frame != null) for (parent.symbols) |param| {
        if (std.mem.eql(u8, param.name.text(s), ident))
            return s.fail(decl.name.start, "duplicate binding '{s}'", .{ident});
    };
    if (std.mem.startsWith(u8, ident, "zui_") or std.mem.eql(u8, ident, "props"))
        return s.fail(decl.name.start, "'{s}' is reserved for generated code", .{ident});
    var symbol = plan.Symbol{ .kind = .constant, .name = decl.name };
    // Zig forbids shadowing a declaration in an enclosing scope. Preserve
    // the spelling in normal cases, giving shadowed definitions distinct IDs.
    if (parent.lookup(s, ident) != null or std.mem.eql(u8, ident, "event") or
        std.mem.eql(u8, ident, "State") or std.mem.eql(u8, ident, "Props") or std.mem.eql(u8, ident, "Self") or
        std.mem.eql(u8, ident, "mount") or std.mem.eql(u8, ident, "mountRoot"))
        symbol.alias = try std.fmt.allocPrint(s.arena, "zui_const_{s}_{s}", .{ scope.path, ident });
    const value = try s.arena.create(plan.Expr);
    value.* = try script.initializer(s, .{ .parent = &scope, .path = scope.path, .symbols = &.{symbol} }, decl.value);
    for (value.refs) |ref| {
        if (ref.symbol.name.start == decl.name.start)
            return s.fail(ref.token.start, "@const binding '{s}' references itself", .{ident});
    }
    symbol.initializer = value;
    return symbol;
}

pub fn each(s: *src.Source, site: plan.Site, scope: plan.Scope, loop: syntax.Each, lower: plan.LowerBody) src.Error!plan.Each {
    if (loop.key.start == loop.key.end) return s.fail(loop.key.start, "each block requires a key", .{});
    const symbols = try s.arena.alloc(plan.Symbol, if (loop.index != null) 2 else 1);
    try checkName(s, loop.item);
    symbols[0] = .{ .kind = .item, .name = loop.item };
    if (loop.index) |index| {
        try checkName(s, index);
        if (std.mem.eql(u8, index.text(s), loop.item.text(s)))
            return s.fail(index.start, "duplicate each binding '{s}'", .{index.text(s)});
        symbols[1] = .{ .kind = .index, .name = index };
    }
    const row = plan.Scope{
        .parent = &scope,
        .symbols = symbols,
        .frame = try std.fmt.allocPrint(s.arena, "zui_Row_{s}", .{site.name}),
        .path = try std.fmt.allocPrint(s.arena, "{s}_row", .{site.name}),
    };
    var empty = scope;
    empty.path = try std.fmt.allocPrint(s.arena, "{s}_empty", .{site.name});
    return .{
        .items = try script.expression(s, scope, loop.items),
        .item = symbols[0],
        .index = if (loop.index != null) symbols[1] else null,
        .key = try script.expression(s, row, loop.key),
        .body = try lower(s, row, loop.body),
        .fallback = try lower(s, empty, loop.fallback),
    };
}

pub fn snippet(s: *src.Source, site: plan.Site, scope: plan.Scope, item: syntax.Snippet, lower: plan.LowerBody) src.Error!plan.Snippet {
    try checkName(s, item.name);
    var symbols: std.ArrayList(plan.Symbol) = .empty;
    var tokens = std.zig.Tokenizer.init(try s.arena.dupeSentinel(u8, item.params.text(s), 0));
    while (true) {
        const token = tokens.next();
        if (token.tag == .eof) break;
        const name = src.Span{ .start = item.params.start + token.loc.start, .end = item.params.start + token.loc.end };
        try checkName(s, name);
        for (symbols.items) |prev| {
            if (std.mem.eql(u8, prev.name.text(s), name.text(s)))
                return s.fail(name.start, "duplicate snippet parameter '{s}'", .{name.text(s)});
        }
        // A snippet argument is a read handle, like a live each item. This
        // lets effects track it and deferred handlers capture the handle
        // itself, resolving it untracked only when the event is delivered.
        try symbols.append(s.arena, .{ .kind = .item, .name = name });
        const next = tokens.next();
        if (next.tag == .eof) break;
        if (next.tag != .comma)
            return s.fail(item.params.start + next.loc.start, "expected ',' between snippet parameters", .{});
    }
    return .{
        .name = item.name,
        .params = item.params,
        .body = try lower(s, .{
            .parent = &scope,
            .symbols = symbols.items,
            .frame = try std.fmt.allocPrint(s.arena, "zui_Params_{s}", .{site.name}),
            .path = site.name,
        }, item.body),
    };
}

pub fn render(s: *src.Source, scope: plan.Scope, span: src.Span) src.Error!plan.Expr {
    const ast = try zig.tree(s, span, .zon);
    var buf: [1]std.zig.Ast.Node.Index = undefined;
    const call = ast.fullCall(&buf, ast.rootDecls()[0]) orelse
        return s.fail(span.start, "expected a snippet call", .{});
    const callee = call.ast.fn_expr;
    const at = span.start + ast.tokenStart(ast.firstToken(callee));
    if (ast.nodeTag(callee) != .identifier and ast.nodeTag(callee) != .field_access)
        return s.fail(at, "expected a snippet name", .{});
    // A slice of props may be returned by the argument thunk. Resolve the
    // implicit props binding as the field on pinned State, so a slice into a
    // fixed array never refers to a local copy. Preserve lexical shadowing.
    if (scope.lookup(s, "props") == null) {
        for (call.ast.lparen + 1..ast.lastToken(ast.rootDecls()[0])) |i| {
            const token: std.zig.Ast.TokenIndex = @intCast(i);
            if (ast.tokenTag(token) != .identifier or !std.mem.eql(u8, ast.tokenSlice(token), "props")) continue;
            const start = span.start + ast.tokenStart(token);
            const props: plan.Symbol = .{ .kind = .field, .name = .{ .start = start, .end = start + "props".len } };
            return script.expression(s, .{ .parent = &scope, .symbols = &.{props}, .path = scope.path }, span);
        }
    }
    return script.expression(s, scope, span);
}

const TestBody = struct {
    fn lower(s: *src.Source, scope: plan.Scope, nodes: syntax.Body) src.Error!plan.Body {
        const ops = try s.arena.alloc(plan.Op, nodes.len);
        for (ops, nodes) |*op, node| {
            const word = node.data.expr;
            const sym = scope.lookup(s, word.text(s)) orelse return s.fail(word.start, "missing test binding", .{});
            if (std.mem.endsWith(u8, scope.path, "_row")) {
                if (sym.kind != .item or scope.lookup(s, "idx").?.kind != .index)
                    return s.fail(word.start, "expected row bindings", .{});
            } else if (std.mem.endsWith(u8, scope.path, "_empty")) {
                if (sym.kind != .module or scope.lookup(s, "idx") != null)
                    return s.fail(word.start, "row scope leaked into fallback", .{});
            } else if (sym.kind != .item) return s.fail(word.start, "missing parameter", .{});
            op.* = .{
                .site = .{ .span = word, .name = try std.fmt.allocPrint(s.arena, "{s}_expr_1", .{scope.path}) },
                .data = .{ .effect_text = try script.expression(s, scope, word) },
            };
        }
        return ops;
    }

    fn span(s: *src.Source, bytes: []const u8) src.Span {
        const start = std.mem.indexOf(u8, s.text, bytes).?;
        return .{ .start = start, .end = start + bytes.len };
    }
};

test "control flow lowers lexical bodies and emits both passes from a constructed AST" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var source: src.Source = .{
        .arena = arena.allocator(),
        .path = "blocks.zui",
        .text = "rows item idx item.id true false title show show(title)",
    };
    const s = &source;
    try s.index();
    const find = TestBody.span;
    const item = find(s, "item");
    const title = find(s, "title");
    const scope = plan.Scope{ .path = "root", .symbols = &.{.{ .kind = .module, .name = item }} };
    const row_site = plan.Site{ .name = "root_each", .span = find(s, "rows") };
    const row_body = &[_]syntax.Node{.{ .span = item, .data = .{ .expr = item } }};
    const loop = try each(s, row_site, scope, .{
        .items = row_site.span,
        .item = item,
        .index = find(s, "idx"),
        .key = find(s, "item.id"),
        .body = row_body,
        .fallback = row_body,
    }, TestBody.lower);
    const branch_site = plan.Site{ .name = "root_if", .span = find(s, "true") };
    const arms = try conditional(s, branch_site, scope, &.{
        .{ .condition = branch_site.span, .body = &.{} },
        .{ .condition = find(s, "false"), .body = &.{} },
        .{ .condition = null, .body = &.{} },
    }, TestBody.lower);
    const def = plan.Site{ .name = "root_decl", .span = find(s, "show") };
    const snip = try snippet(s, def, scope, .{
        .name = def.span,
        .params = title,
        .body = &.{.{ .span = title, .data = .{ .expr = title } }},
    }, TestBody.lower);
    const call = try render(s, scope, find(s, "show(title)"));
    const output = try @import("../emit/mount.zig").emit(s, .{
        .script = .{ .declarations = &.{}, .symbols = &.{}, .has_props = false },
        .body = &.{
            .{ .site = branch_site, .data = .{ .if_block = arms } },
            .{ .site = row_site, .data = .{ .each_block = loop } },
            .{ .site = def, .data = .{ .snippet = snip } },
            .{ .site = .{ .name = "root_render", .span = call.span }, .data = .{ .render = call } },
        },
    });
    const parsed = try std.zig.Ast.parse(s.arena, try s.arena.dupeSentinel(u8, output.zig, 0), .{ .mode = .zig });
    try std.testing.expectEqual(0, parsed.errors.len);
    for ([_][]const u8{ "zui_rt.IfBlock.mount(", "if (false) return 1;", "return 2;", "zui_rt.EachBlock(", "zui_empty_root_each", "zui_row.index", "fn zui_args_root_render(", "zui_snippet_show(zui_Thunk_root_render(", "zui_locals.get(\"title\").get()" }) |needle|
        try std.testing.expect(std.mem.indexOf(u8, output.zig, needle) != null);
}

test "invalid snippet parameters and render expressions point into authored text" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var s: src.Source = .{ .arena = arena.allocator(), .text = "show(x, x)", .path = "snippet.zui" };
    const site = plan.Site{ .name = "root_decl", .span = TestBody.span(&s, "show") };
    const scope = plan.Scope{ .path = "root", .symbols = &.{} };
    try std.testing.expectError(error.InvalidSource, snippet(&s, site, scope, .{
        .name = site.span,
        .params = TestBody.span(&s, "x, x"),
        .body = &.{},
    }, TestBody.lower));
    try std.testing.expectEqual(8, s.offset);
    try std.testing.expectError(error.InvalidSource, render(&s, scope, site.span));
    try std.testing.expectEqual(0, s.offset);
}
