//! Resolves authored declarations and lexical uses in Zig template expressions.
const std = @import("std");
const src = @import("../source.zig");
const plan = @import("../plan.zig");
const zig = @import("../parse/zig.zig");
const Ast = std.zig.Ast;
const Node = Ast.Node.Index;
const Token = Ast.TokenIndex;

fn tokenSpan(ast: Ast, base: usize, token: Token) src.Span {
    const start = base + ast.tokenStart(token);
    return .{ .start = start, .end = start + ast.tokenSlice(token).len };
}

fn identifier(s: *src.Source, span: src.Span) src.Error![]const u8 {
    const raw = span.text(s);
    if (!std.mem.startsWith(u8, raw, "@\"")) return raw;
    return std.zig.string_literal.parseAlloc(s.arena, raw[1..]) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => s.fail(span.start, "invalid quoted identifier", .{}),
    };
}

fn takesState(ast: Ast, proto: Ast.full.FnProto) bool {
    var params = proto.iterate(&ast);
    const first = params.next() orelse return false;
    const ptr = ast.fullPtrType(first.type_expr orelse return false) orelse return false;
    if (ptr.size != .one or ast.nodeTag(ptr.ast.child_type) != .identifier) return false;
    const name = ast.tokenSlice(ast.nodeMainToken(ptr.ast.child_type));
    return std.mem.eql(u8, name, "Self") or std.mem.eql(u8, name, "State");
}

const Symbols = struct {
    list: std.ArrayList(plan.Symbol) = .empty,
    names: std.StringHashMapUnmanaged(void) = .empty,

    fn add(table: *Symbols, s: *src.Source, symbol: plan.Symbol) src.Error!void {
        const name = try identifier(s, symbol.name);
        if (std.mem.startsWith(u8, name, "zui_") or std.mem.eql(u8, name, "State") or
            std.mem.eql(u8, name, "mount") or std.mem.eql(u8, name, "props"))
            return s.fail(symbol.name.start, "'{s}' is reserved for generated code", .{name});
        if ((try table.names.getOrPut(s.arena, name)).found_existing)
            return s.fail(symbol.name.start, "ambiguous component name '{s}'", .{name});
        try table.list.append(s.arena, symbol);
    }
};

pub fn analyze(s: *src.Source, script: ?src.Span) src.Error!plan.Script {
    const body = script orelse return .{ .declarations = &.{}, .symbols = &.{}, .has_props = false };
    const ast = try zig.tree(s, body, .zig);
    var symbols: Symbols = .{};
    var declarations: std.ArrayList(plan.Declaration) = .empty;
    var previous = body.start;
    var has_props = false;
    for (ast.rootDecls()) |decl| {
        var first = ast.firstToken(decl);
        while (first > 0 and ast.tokenTag(first - 1) == .doc_comment) first -= 1;
        const start = body.start + ast.tokenStart(first);
        const field = ast.fullContainerField(decl);
        // Keep comments with their declaration. Split at field boundaries and
        // before indented module declarations (Zig hashes their first column).
        if (start != previous and (field != null or s.text[start - 1] != '\n')) {
            const prefix = std.mem.trimEnd(u8, s.text[previous..start], " \t");
            if (prefix.len != 0) try declarations.append(s.arena, .{ .span = .{ .start = previous, .end = previous + prefix.len }, .kind = .decl });
            previous = start;
        }
        if (field) |f| {
            if (f.ast.tuple_like) return s.fail(start, "expected a named state field", .{});
            const name = tokenSpan(ast, body.start, f.ast.main_token);
            if (f.ast.value_expr == .none)
                return s.fail(name.start, "state field '{s}' needs a default value", .{name.text(s)});
            try symbols.add(s, .{ .name = name, .kind = .field });
            var last = ast.lastToken(decl);
            if (ast.tokenTag(last + 1) == .comma) last += 1;
            const end = tokenSpan(ast, body.start, last).end;
            try declarations.append(s.arena, .{ .span = .{ .start = start, .end = end }, .kind = .field });
            previous = end;
            continue;
        }
        var buf: [1]Node = undefined;
        if (ast.fullFnProto(&buf, decl)) |func| {
            const name = tokenSpan(ast, body.start, func.name_token orelse return s.fail(start, "expected function name", .{}));
            const method = takesState(ast, func);
            if (std.mem.eql(u8, name.text(s), "init") and (!method or func.ast.params.len != 2))
                return s.fail(name.start, "expected init(self: *Self, owner: zui_g.Owner) !void", .{});
            try symbols.add(s, .{ .name = name, .kind = if (method) .handler else .module });
        } else if (ast.fullVarDecl(decl)) |v| {
            const name = tokenSpan(ast, body.start, v.ast.mut_token + 1);
            try symbols.add(s, .{ .name = name, .kind = .module });
            if (!std.mem.eql(u8, try identifier(s, name), "Props")) continue;
            if (v.visib_token == null or ast.tokenTag(v.ast.mut_token) != .keyword_const)
                return s.fail(name.start, "expected 'pub const Props'", .{});
            has_props = true;
            // A type alias is valid too. Its fields require explicit props.x.
            var members: [2]Node = undefined;
            const container = ast.fullContainerDecl(&members, v.ast.init_node.unwrap() orelse continue) orelse continue;
            for (container.ast.members) |member| {
                const prop = ast.fullContainerField(member) orelse continue;
                if (!prop.ast.tuple_like) try symbols.add(s, .{
                    .name = tokenSpan(ast, body.start, prop.ast.main_token),
                    .kind = .props,
                });
            }
        }
    }
    if (previous < body.end) try declarations.append(s.arena, .{ .span = .{ .start = previous, .end = body.end }, .kind = .decl });
    return .{ .declarations = declarations.items, .symbols = symbols.list.items, .has_props = has_props };
}

// AST node order is not lexical order. Collect token uses and scope boundaries
// separately, then sweep once so nested captures cannot leak to sibling arms.
const Lexical = struct {
    const Edge = struct { name: []const u8, enter: bool, next: ?*Edge };
    const Mark = struct { use: bool = false, member: bool = false, edges: ?*Edge = null };
    s: *src.Source,
    ast: Ast,
    base: usize,
    marks: []Mark,

    fn edge(l: Lexical, at: Token, name: []const u8, enter: bool) src.Error!void {
        const e = try l.s.arena.create(Edge);
        e.* = .{ .name = name, .enter = enter, .next = l.marks[at].edges };
        l.marks[at].edges = e;
    }

    fn shadow(l: Lexical, token: Token, start: Token, limit: Token) src.Error!void {
        if (start >= limit) return;
        const name = try identifier(l.s, tokenSpan(l.ast, l.base, token));
        try l.edge(start, name, true);
        try l.edge(limit, name, false);
    }

    fn capture(l: Lexical, first: ?Token, body: Node) src.Error!void {
        var t = first orelse return;
        while (l.ast.tokenTag(t) != .pipe) : (t += 1) {
            if (l.ast.tokenTag(t) == .identifier)
                try l.shadow(t, l.ast.firstToken(body), l.ast.lastToken(body) + 1);
        }
    }

    fn local(l: Lexical, decl: Node, stmt: Node, block: Node) src.Error!void {
        const v = l.ast.fullVarDecl(decl) orelse return;
        try l.shadow(v.ast.mut_token + 1, l.ast.lastToken(stmt) + 1, l.ast.lastToken(block));
    }

    fn scan(l: Lexical, n: Node) src.Error!void {
        const a = l.ast;
        const main = a.nodeMainToken(n);
        var pair: [2]Node = undefined;
        var one: [1]Node = undefined;
        if (a.nodeTag(n) == .identifier) {
            l.marks[main].use = true;
        } else if (a.fullIf(n)) |branch| {
            try l.capture(branch.payload_token, branch.ast.then_expr);
            if (branch.ast.else_expr.unwrap()) |other| try l.capture(branch.error_token, other);
        } else if (a.fullWhile(n)) |loop| {
            try l.capture(loop.payload_token, loop.ast.then_expr);
            if (loop.ast.cont_expr.unwrap()) |step| try l.capture(loop.payload_token, step);
            if (loop.ast.else_expr.unwrap()) |other| try l.capture(loop.error_token, other);
        } else if (a.fullFor(n)) |loop| {
            try l.capture(loop.payload_token, loop.ast.then_expr);
        } else if (a.fullSwitchCase(n)) |case| {
            try l.capture(case.payload_token, case.ast.target_expr);
        } else if (a.nodeTag(n) == .@"catch" or a.nodeTag(n) == .@"errdefer") {
            if (a.tokenTag(main + 1) == .pipe)
                try l.capture(main + 2, if (a.nodeTag(n) == .@"catch") a.nodeData(n).node_and_node[1] else a.nodeData(n).node);
        } else if (a.blockStatements(&pair, n)) |statements| {
            for (statements) |stmt| {
                if (a.nodeTag(stmt) == .assign_destructure) {
                    for (a.assignDestructure(stmt).ast.variables) |v| try l.local(v, stmt, n);
                } else try l.local(stmt, stmt, n);
            }
        } else if (a.fullContainerDecl(&pair, n)) |container| {
            if (container.ast.members.len == 0) return;
            const start = a.firstToken(container.ast.members[0]);
            const limit = a.lastToken(n);
            for (container.ast.members) |member| {
                if (a.fullVarDecl(member)) |v| {
                    try l.shadow(v.ast.mut_token + 1, start, limit);
                } else if (a.fullFnProto(&one, member)) |proto| {
                    if (proto.name_token) |name| try l.shadow(name, start, limit);
                } else if (a.fullContainerField(member)) |field| {
                    // Enum and union tags can parse as tuple-like identifiers.
                    if (a.tokenTag(container.ast.main_token) == .keyword_struct) continue;
                    var f = field;
                    f.convertToNonTupleLike(&a);
                    if (!f.ast.tuple_like) l.marks[f.ast.main_token].member = true;
                }
            }
        } else if (a.fullFnProto(&one, n)) |proto| {
            var params = proto.iterate(&a);
            while (params.next()) |param| {
                const name = param.name_token orelse continue;
                const last = if (param.type_expr) |ty| a.lastToken(ty) else param.anytype_ellipsis3.?;
                try l.shadow(name, last + 1, a.lastToken(n) + 1);
            }
        }
    }
};

fn lookup(s: *src.Source, scope: plan.Scope, name: []const u8, capture: bool) src.Error!?plan.Symbol {
    var layer: ?*const plan.Scope = &scope;
    while (layer) |current| : (layer = current.parent) {
        for (current.symbols) |sym| {
            if (!std.mem.eql(u8, try identifier(s, sym.name), name)) continue;
            var result = sym;
            if (capture) result.frame = current.frame;
            return result;
        }
    }
    return null;
}

pub fn expression(s: *src.Source, scope: plan.Scope, span: src.Span) src.Error!plan.Expr {
    return resolve(s, scope, span, false);
}

/// A template initializer may be emitted in a descendant which shadows a
/// captured name. Keep its original row/snippet frame and pin explicit props.
pub fn initializer(s: *src.Source, scope: plan.Scope, span: src.Span) src.Error!plan.Expr {
    return resolve(s, scope, span, true);
}

fn resolve(s: *src.Source, scope: plan.Scope, span: src.Span, capture: bool) src.Error!plan.Expr {
    const ast = try zig.tree(s, span, .zon);
    const marks = try s.arena.alloc(Lexical.Mark, ast.tokens.len);
    @memset(marks, .{});
    const lexical: Lexical = .{ .s = s, .ast = ast, .base = span.start, .marks = marks };
    for (1..ast.nodes.len) |i| try lexical.scan(@fromBackingInt(@intCast(i)));

    var refs: std.ArrayList(plan.Reference) = .empty;
    var active: std.StringHashMapUnmanaged(usize) = .empty;
    for (marks, 0..) |mark, i| {
        var edge = mark.edges;
        while (edge) |e| : (edge = e.next) {
            const entry = try active.getOrPut(s.arena, e.name);
            if (!entry.found_existing) entry.value_ptr.* = 0;
            if (e.enter) entry.value_ptr.* += 1 else entry.value_ptr.* -= 1;
        }
        if (!mark.use or mark.member) continue;
        const token = tokenSpan(ast, span.start, @intCast(i));
        const raw = token.text(s);
        if (std.mem.eql(u8, raw, "_") or std.zig.primitives.isPrimitive(raw)) continue;
        const name = try identifier(s, token);
        if ((active.get(name) orelse 0) != 0) continue;
        const sym = try lookup(s, scope, name, capture) orelse
            if (capture and std.mem.eql(u8, name, "props")) plan.Symbol{ .name = token, .kind = .field } else continue;
        try refs.append(s.arena, .{ .token = token, .symbol = sym });
    }
    return .{ .span = span, .refs = refs.items };
}
