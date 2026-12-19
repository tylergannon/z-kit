//! Every expression must be accounted for, even in an unused function.
//! Emit from the validated tree, never inline arbitrary statement text.
const std = @import("std");
const Ast = std.zig.Ast;
const Node = Ast.Node.Index;
const Text = []const u8;
const prelude = "const domain = @import(\"domain\");";
fn eq(x: Text, y: Text) bool {
    return std.mem.eql(u8, x, y);
}
const Lower = struct {
    t: Ast,
    a: std.mem.Allocator,
    helpers: std.StringHashMapUnmanaged(enum { read, edit }) = .empty,
    in_helper: bool = false,
    locals: std.StringHashMapUnmanaged(enum { alias, value }) = .empty,
    fn fmt(l: *Lower, comptime s: Text, args: anytype) !Text {
        return std.fmt.allocPrint(l.a, s, args);
    }
    fn ident(l: *Lower, n: Node, name: Text) bool {
        return l.t.nodeTag(n) == .identifier and eq(l.t.getNodeSource(n), name);
    }

    // A local alias captures the resolved position once. Only .child(),
    // .get() and .set() on the generated reference can reach the data.
    fn place(l: *Lower, n: Node) anyerror!Text {
        const t = l.t;
        switch (t.nodeTag(n)) {
            .identifier => {
                const name = t.getNodeSource(n);
                if (!l.in_helper and eq(name, "model")) return "model.root()";
                if (l.locals.get(name) == .alias) return name;
                return error.UntrackedLocation;
            },
            .field_access => {
                const base, const field = t.nodeData(n).node_and_token;
                const member = t.tokenSlice(field);
                if (member[0] == '@' or (l.ident(base, "model") and eq(member, "tasks"))) return error.UnsupportedField;
                return l.fmt("{s}.child(\"{s}\")", .{ try l.place(base), member });
            },
            .array_access => {
                const arr, const index = t.nodeData(n).node_and_node;
                if (l.in_helper or t.nodeTag(arr) != .field_access) return error.UnsupportedIndex;
                const base, const field = t.nodeData(arr).node_and_token;
                if (!l.ident(base, "model") or !eq(t.tokenSlice(field), "tasks")) return error.UnsupportedIndex;
                return l.fmt("model.row({s})", .{try l.expr(index)});
            },
            else => return error.UntrackedLocation,
        }
    }

    fn expr(l: *Lower, n: Node) anyerror!Text {
        const t = l.t;
        const data = t.nodeData(n);
        switch (t.nodeTag(n)) {
            .field_access, .array_access => return l.fmt("{s}.get()", .{try l.place(n)}),
            .identifier => {
                const name = t.getNodeSource(n);
                if (eq(name, "true") or eq(name, "false") or eq(name, "null") or l.locals.get(name) == .value) return name;
                return error.EscapingReferenceOrUnknownName;
            },
            .number_literal => return t.getNodeSource(n),
            .bool_not => return l.fmt("(!{s})", .{try l.expr(data.node)}),
            .grouped_expression => return l.expr(data.node_and_token[0]),
            .bool_and, .bool_or, .@"orelse", .add_sat, .sub_sat, .equal_equal, .bang_equal => {
                const x, const y = data.node_and_node;
                return l.fmt("({s} {s} {s})", .{ try l.expr(x), t.tokenSlice(t.nodeMainToken(n)), try l.expr(y) });
            },
            .@"if" => {
                const f = t.fullIf(n).?;
                if (f.payload_token != null or f.error_token != null) return error.UnsupportedCondition;
                return l.fmt("(if ({s}) {s} else {s})", .{
                    try l.expr(f.ast.cond_expr),                                           try l.expr(f.ast.then_expr),
                    try l.expr(f.ast.else_expr.unwrap() orelse return error.ExpectedElse),
                });
            },
            .call_one => {
                var buf: [1]Node = undefined;
                const call = t.fullCall(&buf, n).?.ast;
                if (call.params.len != 1) return error.OpaqueCall;
                const name = t.getNodeSource(call.fn_expr);
                if (t.nodeTag(call.fn_expr) == .identifier and l.helpers.get(name) == .read and !l.locals.contains(name)) {
                    // Only forward an immediate row expression to a pure reader.
                    // A previously materialized Task could have a different value.
                    const arg = call.params[0];
                    if (t.nodeTag(arg) != .array_access) return error.ExpectedDirectRow;
                    return l.fmt("{s}({s})", .{ name, try l.place(arg) });
                }
                if (!eq(name, "domain.score")) return error.OpaqueCall;
                return l.fmt("domain.score({s})", .{try l.expr(call.params[0])});
            },
            else => return error.UnsupportedExpression,
        }
    }

    // Collect private definitions before rewriting calls. A declaration has
    // to be defined here, with the supported signature and a checked body.
    fn collect(l: *Lower, n: Node) !void {
        const t = l.t;
        if (t.nodeTag(n) != .fn_decl) return error.UnsupportedDeclaration;
        const start = t.firstToken(n);
        if (t.tokenTag(start) == .keyword_pub) return;
        const mutator = [_]?Text{ "fn", null, "(", null, ":", "*", "domain", ".", "Task", ")", "void" };
        const reader = [_]?Text{ "fn", null, "(", null, ":", "domain", ".", "Task", ")", "u16" };
        const read = t.firstToken(t.nodeData(n).node_and_node[1]) - start == reader.len;
        const template: []const ?Text = if (read) &reader else &mutator;
        const body = t.nodeData(n).node_and_node[1];
        if (t.firstToken(body) - start != template.len) return error.HelperSignature;
        for (template, 0..) |want, i| if (want) |tok| {
            if (!eq(tok, t.tokenSlice(start + @as(u32, @intCast(i))))) return error.HelperSignature;
        };
        const name = t.tokenSlice(start + 1);
        const arg = t.tokenSlice(start + 3);
        if (name[0] == '@' or arg[0] == '@' or eq(arg, "model") or eq(arg, "domain") or eq(arg, "_") or l.helpers.contains(name)) return error.HelperSignature;
        try l.helpers.put(l.a, name, if (read) .read else .edit);
    }

    fn helperCall(l: *Lower, s: Node, w: *std.Io.Writer) !void {
        const t = l.t;
        var buf: [1]Node = undefined;
        const call = t.fullCall(&buf, s).?.ast;
        if (call.params.len != 1 or t.nodeTag(call.fn_expr) != .identifier) return error.UnsupportedStatement;
        const name = t.getNodeSource(call.fn_expr);
        if (l.helpers.get(name) != .edit or l.locals.contains(name)) return error.UnsupportedStatement;
        const arg = call.params[0];
        const target = switch (t.nodeTag(arg)) {
            .address_of => try l.place(t.nodeData(arg).node),
            .identifier => if (l.locals.get(t.getNodeSource(arg)) == .alias) try l.place(arg) else return error.ExpectedTaskReference,
            else => return error.ExpectedTaskReference,
        };
        try w.print("{s}({s});\n", .{ name, target });
    }

    fn function(l: *Lower, n: Node, w: *std.Io.Writer) !void {
        const t = l.t;
        if (t.nodeTag(n) != .fn_decl) return error.UnsupportedDeclaration;
        const body = t.nodeData(n).node_and_node[1];
        var buf: [2]Node = undefined;
        const stmts = t.blockStatements(&buf, body) orelse return error.ExpectedBlock;
        const start = t.firstToken(n);
        const len = t.firstToken(body) - start;
        l.in_helper = t.tokenTag(start) != .keyword_pub;
        const view = if (l.in_helper) l.helpers.get(t.tokenSlice(start + 1)) == .read else len == 17;
        l.locals.clearRetainingCapacity();
        if (l.in_helper) {
            const arg = t.tokenSlice(start + 3);
            try l.locals.put(l.a, arg, .alias);
            try w.print("fn {s}({s}:Store.TaskProxy) {s} {{\n", .{ t.tokenSlice(start + 1), arg, if (view) "u16" else "void" });
        } else {
            const handler = [_]?Text{ "pub", "fn", null, "(", "model", ":", "*", "domain", ".", "Model", ",", null, ":", "usize", ")", "void" };
            const reader = [_]?Text{ "pub", "fn", null, "(", "model", ":", "*", "const", "domain", ".", "Model", ",", null, ":", "usize", ")", "u16" };
            const header: []const ?Text = if (view) &reader else &handler;
            if (len != header.len) return error.Signature;
            for (header, 0..) |expected, i| if (expected) |tok| {
                if (!eq(tok, t.tokenSlice(start + @as(u32, @intCast(i))))) return error.Signature;
            };
            const name = t.tokenSlice(start + 2);
            const param = t.tokenSlice(start + len - 5);
            if (name[0] == '@' or param[0] == '@' or eq(param, "model") or eq(param, "domain")) return error.Signature;
            if (!eq(param, "_")) try l.locals.put(l.a, param, .value);
            try w.print("pub fn {s}(model: *Store, {s}:usize) {s} {{\n", .{ name, param, if (view) "u16" else "void" });
        }
        for (stmts, 0..) |s, i| {
            switch (t.nodeTag(s)) {
                .simple_var_decl => {
                    const vd = t.fullVarDecl(s).?;
                    const tok = vd.ast.mut_token;
                    if (t.tokenTag(tok) != .keyword_const or vd.ast.type_node != .none or vd.comptime_token != null) return error.UnsupportedLocal;
                    const local = t.tokenSlice(tok + 1);
                    if (local[0] == '@' or eq(local, "_") or eq(local, "model") or eq(local, "domain") or l.locals.contains(local)) return error.UnsupportedLocal;
                    const rhs = vd.ast.init_node.unwrap() orelse return error.UnsupportedLocal;
                    const alias = t.nodeTag(rhs) == .address_of;
                    const value = if (alias) try l.place(t.nodeData(rhs).node) else try l.expr(rhs);
                    try l.locals.put(l.a, local, if (alias) .alias else .value);
                    try w.print("const {s} = {s};\n", .{ local, value });
                },
                .call_one => {
                    if (view) return error.WriteDuringView;
                    try l.helperCall(s, w);
                },
                .assign => {
                    if (view) return error.WriteDuringView;
                    const to, const from = t.nodeData(s).node_and_node;
                    if (t.nodeTag(to) != .field_access and t.nodeTag(to) != .array_access) return error.UntrackedLocation;
                    try w.print("{s}.set({s});\n", .{ try l.place(to), try l.expr(from) });
                },
                .@"return" => {
                    if (!view or i + 1 != stmts.len) return error.UnsupportedReturn;
                    const rhs = t.nodeData(s).opt_node.unwrap() orelse return error.UnsupportedReturn;
                    try w.print("return {s};\n", .{try l.expr(rhs)});
                },
                else => return error.UnsupportedStatement,
            }
        }
        if (view and (stmts.len == 0 or t.nodeTag(stmts[stmts.len - 1]) != .@"return")) return error.ExpectedReturn;
        try w.writeAll("}\n");
    }
};

fn lower(a: std.mem.Allocator, source: [:0]const u8) !Text {
    var t = try Ast.parse(a, source, .{});
    defer t.deinit(a);
    if (t.errors.len != 0) return error.Syntax;
    const decls = t.rootDecls();
    if (decls.len < 2 or !eq(t.getNodeSource(decls[0]), prelude[0 .. prelude.len - 1])) return error.ExpectedDomain;
    var out = std.Io.Writer.Allocating.init(a);
    try out.writer.writeAll(prelude ++ "\nconst Store = @import(\"runtime\").Store;\n");
    var l = Lower{ .a = a, .t = t };
    for (decls[1..]) |decl| try l.collect(decl);
    for (decls[1..]) |decl| try l.function(decl, &out.writer);
    var tree = try Ast.parse(a, try a.dupeSentinel(u8, out.written(), 0), .{});
    defer tree.deinit(a);
    if (tree.errors.len != 0) return error.InvalidOutput;
    var result = std.Io.Writer.Allocating.init(a);
    try tree.render(a, &result.writer, .{});
    return result.written();
}
pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    const cwd = std.Io.Dir.cwd();
    const bytes = try cwd.readFileAllocOptions(init.io, args[1], a, .limited(1024 * 1024), .of(u8), 0);
    try cwd.writeFile(init.io, .{ .sub_path = args[2], .data = try lower(a, bytes) });
}

test "reject unsupported code even if never called" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const valid = prelude ++ "\npub fn ok(model: *domain.Model, i: usize) void { model.tasks[i].flags.done = true; }\n";
    const begin = valid ++ "pub fn unused(model: *domain.Model, i: usize) void {";
    const cases = [_]struct { Text, anyerror }{
        .{ "domain.mutate(&model.tasks[i]);", error.UnsupportedStatement },
        .{ "const flags = &model.tasks[i].flags; domain.retain(flags);", error.UnsupportedStatement },
        .{ "const flags = &model.tasks[i].flags; model.tasks[i].owner = flags;", error.EscapingReferenceOrUnknownName },
        .{ "const flags = &model.tasks[i].flags; const p = flags;", error.EscapingReferenceOrUnknownName },
        .{ "const flags = &model.tasks[i].flags; flags.* = flags.*;", error.UntrackedLocation },
        .{ "model.tasks[i].owner = domain.keep(&model.tasks[i]);", error.OpaqueCall },
        .{ "model.tasks[i].owner = domain.score(&model.tasks[i].flags);", error.UnsupportedExpression },
        .{ "model.tasks[i].owner = @intFromPtr(&model.tasks[i].flags);", error.UnsupportedExpression },
        .{ "model.tasks[i].flags.done = if (true) false else leak(model);", error.OpaqueCall },
        .{ "const items = model.tasks; items[i].owner = 7;", error.UnsupportedField },
        .{ "const copy = model.tasks[i]; copy.owner = 7;", error.UntrackedLocation },
        .{ "model.tasks[choose()].flags.done = false;", error.OpaqueCall },
        .{ "model.tasks[i].flags.done = true; defer leak(model);", error.UnsupportedStatement },
        .{ "var x = &model.tasks[i];", error.UnsupportedLocal },
        .{ "model.tasks[i].@\"flags\".done = false;", error.UnsupportedField },
    };
    for (cases) |c| {
        const source = try std.fmt.allocPrintSentinel(a, "{s}{s}}}", .{ begin, c[0] }, 0);
        try std.testing.expectError(c[1], lower(a, source));
    }
    try std.testing.expectError(error.WriteDuringView, lower(a, valid ++ "pub fn bad(model: *const domain.Model, i: usize) u16 {model.tasks[i].owner=null;return 1;}"));
    try std.testing.expectError(error.UnsupportedDeclaration, lower(a, valid ++ "var escaped: *domain.Task = undefined;"));
}

test "helper bodies must be available and checked, including unused declarations" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const start = prelude ++ "\nfn edit(item: *domain.Task) void {";
    try std.testing.expectError(error.UnsupportedStatement, lower(a, start ++ "item.present=true; retain(item);}"));
    try std.testing.expectError(error.UntrackedLocation, lower(a, start ++ "saved = item;}"));
    try std.testing.expectError(error.UnsupportedExpression, lower(a, start ++ "item.title = @intFromPtr(item);}"));
    try std.testing.expectError(error.HelperSignature, lower(a, prelude ++ "\nfn leak(item:*domain.Task) *domain.Task { return item; }"));
    const helper = start ++ "item.present = true;}\n";
    try std.testing.expectError(error.ExpectedTaskReference, lower(a, helper ++ "pub fn fire(model:*domain.Model,i:usize) void { const copy=model.tasks[i]; edit(copy); }"));
    try std.testing.expectError(error.WriteDuringView, lower(a, helper ++ "pub fn renderer(model:*const domain.Model,i:usize) u16 { edit(&model.tasks[i]); return 0; }"));
}

test "a read helper cannot write or quietly turn a saved value into a live alias" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const start = prelude ++ "\nfn title(t:domain.Task) u16 {";
    try std.testing.expectError(error.WriteDuringView, lower(a, start ++ "t.title=2; return t.title;}"));
    try std.testing.expectError(error.ExpectedDirectRow, lower(a, start ++ "return t.title;}\npub fn f(model:*domain.Model,i:usize) void { const old=model.tasks[i]; model.tasks[i].title=title(old); }"));
}
