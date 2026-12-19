//! A graph-specific second attempt. Use the public graph contract for
//! Context.indexOf and .nodes.len. Wrap exactly the subscript expression
//! of .nodes[i], preserving the actual node access and control flow.
const std = @import("std");
const Ast = std.zig.Ast;
const Index = Ast.Node.Index;
const eq = std.mem.eql;

fn end(t: Ast, i: Ast.TokenIndex) usize {
    return t.tokenStart(i) + t.tokenSlice(i).len;
}

fn emit(a: std.mem.Allocator, t: Ast, decl: Index, w: *std.Io.Writer) !void {
    if (t.nodeTag(decl) != .fn_decl) return;
    var tmp: [1]Index = undefined;
    const f = t.fullFnProto(&tmp, decl).?;
    if (f.visib_token == null) return;
    var it = f.iterate(&t);
    _ = it.next() orelse return error.Signature;
    const arg = it.next() orelse return error.Signature;
    if (it.next() != null) return error.Signature;
    const ctx = t.tokenSlice(arg.name_token orelse return error.Signature);
    const body = t.nodeData(decl).node_and_node[1];
    const first = t.firstToken(body);
    const last = t.lastToken(body);
    try w.print("\npub fn @\"observe.{s}\"(@\"ui.reader\": anytype, {s}\n@\"ui.reader\".structure();\n", .{
        t.tokenSlice(f.name_token.?), t.source[end(t, f.lparen)..end(t, first)],
    });
    const Event = enum { none, start, stop };
    const events = try a.alloc(Event, last - first + 1);
    defer a.free(events);
    @memset(events, .none);
    // Resolve nested brackets via the parser. Unknown context uses must not
    // silently turn into empty dependencies.
    for (t.nodes.items(.tag), 0..) |tag, i| {
        if (tag != .array_access) continue;
        const node: Index = @fromBackingInt(@intCast(i));
        const tok = t.firstToken(node);
        if (tok <= first or tok >= last or t.nodeMainToken(node) != tok + 3) continue;
        if (!eq(u8, t.tokenSlice(tok), ctx) or t.tokenTag(tok + 1) != .period or !eq(u8, t.tokenSlice(tok + 2), "nodes")) continue;
        events[tok + 3 - first] = .start;
        events[t.lastToken(node) - first] = .stop;
    }
    var next = end(t, first);
    for (first + 1..last) |j| {
        const k: Ast.TokenIndex = @intCast(j);
        if (t.tokenTag(k) == .identifier) {
            const name = t.tokenSlice(k);
            if (name[0] == '@') return error.UnsupportedIdentifier;
            if (eq(u8, name, ctx)) {
                if (k + 3 >= last or t.tokenTag(k + 1) != .period) return error.EscapedContext;
                const field = t.tokenSlice(k + 2);
                if (eq(u8, field, "indexOf") and t.tokenTag(k + 3) == .l_paren) continue;
                if (eq(u8, field, "nodes") and (events[k + 3 - first] == .start or
                    (k + 4 < last and t.tokenTag(k + 3) == .period and eq(u8, t.tokenSlice(k + 4), "len")))) continue;
                return error.EscapedContext;
            }
        }
        switch (events[k - first]) {
            .none => {},
            .start => {
                try w.writeAll(t.source[next..end(t, k)]);
                try w.writeAll("@\"ui.reader\".index(");
                next = end(t, k);
            },
            .stop => {
                try w.writeAll(t.source[next..t.tokenStart(k)]);
                try w.writeByte(')');
                next = t.tokenStart(k);
            },
        }
    }
    try w.writeAll(t.source[next..end(t, last)]);
    try w.writeByte('\n');
}

fn lower(a: std.mem.Allocator, bytes: [:0]const u8) ![]const u8 {
    var t = try Ast.parse(a, bytes, .{});
    defer t.deinit(a);
    if (t.errors.len != 0) return error.Syntax;
    var out = std.Io.Writer.Allocating.init(a);
    try out.writer.writeAll(bytes);
    for (t.rootDecls()) |decl| try emit(a, t, decl, &out.writer);
    return out.written();
}
pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    const cwd = std.Io.Dir.cwd();
    const bytes = try cwd.readFileAllocOptions(init.io, args[1], a, .limited(1024 * 1024), .of(u8), 0);
    try cwd.writeFile(init.io, .{ .sub_path = args[2], .data = try lower(a, bytes) });
}
test "opaque graph inputs and aliases must fail" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    inline for (.{ "helper(c)", "helper(c.nodes)", "c.nodes[0..]", "c.unknown(1)" }) |expr| {
        try std.testing.expectError(error.EscapedContext, lower(arena.allocator(), "pub fn view(_: I,c: C) R {return " ++ expr ++ ";}"));
    }
}
