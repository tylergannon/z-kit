//! Disposable Zig -> Zig lowering experiment for one family of existential queries.
//! Emit a conservative baseline and two deliberately weaker hypotheses for comparison.
const std = @import("std");
const Ast = std.zig.Ast;
const Node = Ast.Node.Index;
const eq = std.mem.eql;
const Writer = std.Io.Writer;

fn predicate(t: Ast, n: Node, w: *Writer) !void {
    switch (t.nodeTag(n)) {
        .bool_not => {
            try w.writeByte('!');
            try predicate(t, t.nodeData(n).node, w);
        },
        .bool_and, .greater_or_equal => {
            const a, const b = t.nodeData(n).node_and_node;
            try w.writeByte('(');
            try predicate(t, a, w);
            try w.writeAll(if (t.nodeTag(n) == .bool_and) " and " else " >= ");
            try predicate(t, b, w);
            try w.writeByte(')');
        },
        .number_literal => try w.writeAll(t.getNodeSource(n)),
        .field_access => {
            const base, const token = t.nodeData(n).node_and_token;
            const field = t.tokenSlice(token);
            if (!eq(u8, t.getNodeSource(base), "task") or field[0] == '@') return error.UnsupportedField;
            try w.print("(try reader.field(id, \"{s}\")).?", .{field});
        },
        else => {
            var buf: [1]Node = undefined;
            const call = t.fullCall(&buf, n) orelse return error.UnsupportedPredicate;
            if (call.ast.params.len != 1 or !eq(u8, t.getNodeSource(call.ast.params[0]), "task") or
                t.nodeTag(call.ast.fn_expr) != .field_access) return error.UnsupportedCall;
            const base, const token = t.nodeData(call.ast.fn_expr).node_and_token;
            if (!eq(u8, t.getNodeSource(base), "policy")) return error.UnsupportedCall;
            try w.print("policy.{s}(try snapshot(reader, id, mode))", .{t.tokenSlice(token)});
        },
    }
}

fn answer(t: Ast, n: Node) ![]const u8 {
    if (t.nodeTag(n) != .@"return") return error.ExpectedReturn;
    const label = t.nodeData(n).opt_node.unwrap() orelse return error.ExpectedLabel;
    if (t.nodeTag(label) != .string_literal) return error.ExpectedLabel;
    return t.getNodeSource(label);
}

fn binding(t: Ast, node: Node, w: *Writer) !void {
    if (t.nodeTag(node) != .fn_decl) return error.ExpectedQuery;
    const proto, const body = t.nodeData(node).node_and_node;
    var one: [1]Node = undefined;
    const signature = t.fullFnProto(&one, proto) orelse return error.ExpectedQuery;
    const name = t.tokenSlice(signature.name_token orelse return error.ExpectedQuery);
    var storage: [2]Node = undefined;
    const statements = t.blockStatements(&storage, body) orelse return error.ExpectedQuery;
    if (statements.len != 2) return error.ExpectedQuery;
    const loop = t.fullFor(statements[0]) orelse return error.ExpectedScan;
    if (loop.ast.inputs.len != 1 or !eq(u8, t.getNodeSource(loop.ast.inputs[0]), "tasks") or
        !eq(u8, t.tokenSlice(loop.payload_token), "task") or loop.ast.else_expr != .none or
        loop.label_token != null or loop.inline_token != null) return error.ExpectedScan;
    var inner: [2]Node = undefined;
    const block = t.blockStatements(&inner, loop.ast.then_expr) orelse return error.ExpectedTest;
    if (block.len != 1) return error.ExpectedTest;
    const branch = t.fullIf(block[0]) orelse return error.ExpectedTest;
    if (branch.ast.else_expr != .none or branch.payload_token != null) return error.ExpectedTest;
    try w.print(
        \\pub fn {s}(comptime mode: Mode) list.Binding {{
        \\    return struct {{
        \\        fn run(reader: *list.Reader) std.mem.Allocator.Error!list.Text {{
        \\            var i: usize = 0;
        \\            while (true) : (i += 1) {{
        \\                if (mode == .untracked_length and i == reader.model.len()) break;
        \\                const id = try reader.idAt(i) orelse break;
        \\                if (
    , .{name});
    try predicate(t, branch.ast.cond_expr, w);
    try w.print(
        \\) return {s};
        \\            }}
        \\            return {s};
        \\        }}
        \\    }}.run;
        \\}}
        \\
    , .{ try answer(t, branch.ast.then_expr), try answer(t, statements[1]) });
}

fn lower(a: std.mem.Allocator, input: [:0]const u8) ![]const u8 {
    var t = try Ast.parse(a, input, .{});
    defer t.deinit(a);
    if (t.errors.len != 0) return error.Syntax;
    var out: Writer.Allocating = .init(a);
    const w = &out.writer;
    try w.writeAll(
        \\const std = @import("std");
        \\const list = @import("list");
        \\const policy = @import("policy");
        \\const Mode = enum { conservative, untracked_length, visible_fields_only };
        \\fn snapshot(r: *list.Reader, id: list.Id, comptime mode: Mode) !list.Task {
        \\    if (mode == .visible_fields_only) return r.model.get(id).?;
        \\    var task: list.Task = undefined;
        \\    inline for (@typeInfo(list.Task).@"struct".field_names) |field|
        \\        @field(task, field) = (try r.field(id,field)).?;
        \\    return task;
        \\}
        \\
    );
    const roots = t.rootDecls();
    if (roots.len < 3 or !eq(u8, t.getNodeSource(roots[0]), "const Task = @import(\"list\").Task") or
        !eq(u8, t.getNodeSource(roots[1]), "const policy = @import(\"policy\")")) return error.ExpectedImports;
    for (roots[2..]) |decl| try binding(t, decl, w);
    return out.written();
}

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    const dir = std.Io.Dir.cwd();
    const input = try dir.readFileAllocOptions(init.io, args[1], a, .limited(1024 * 1024), .of(u8), 0);
    try dir.writeFile(init.io, .{ .sub_path = args[2], .data = try lower(a, input) });
}
