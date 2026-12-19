//! Probe compiler for ordinary Zig view modules. Preserve every original
//! declaration, append instrumented entry points for public functions only.
//! Use parser identifier nodes, not a textual search for "row.".
const std = @import("std");
const Ast = std.zig.Ast;
const Node = Ast.Node.Index;
const eq = std.mem.eql;

const Site = struct {
    start: usize,
    end: usize,
    arg: usize,
    path: []const u8,
    fn before(_: void, a: Site, b: Site) bool {
        return a.start < b.start;
    }
};

fn end(t: Ast, token: Ast.TokenIndex) usize {
    return t.tokenStart(token) + t.tokenSlice(token).len;
}

fn emit(a: std.mem.Allocator, t: Ast, out: *std.Io.Writer, decl: Node) !void {
    if (t.nodeTag(decl) != .fn_decl) return;
    var tmp: [1]Node = undefined;
    const proto = t.fullFnProto(&tmp, decl).?;
    if (proto.visib_token == null) return;
    const name_token = proto.name_token orelse return error.MissingName;
    const name = t.tokenSlice(name_token);
    if (name[0] == '@') return error.QuotedExport;
    var args: [2][]const u8 = undefined;
    var it = proto.iterate(&t);
    for (&args) |*arg| {
        const p = it.next() orelse return error.ExpectedRowAndContext;
        arg.* = t.tokenSlice(p.name_token orelse return error.ExpectedRowAndContext);
    }
    if (it.next() != null) return error.ExpectedRowAndContext;
    const body = t.nodeData(decl).node_and_node[1];
    const first = t.firstToken(body);
    const last = t.lastToken(body);
    const params = t.source[end(t, proto.lparen)..t.tokenStart(first)];
    try out.print("\npub fn @\"observe.{s}\"(@\"ui.reader\": anytype, {s}{{\n", .{ name, params });
    // The opaque form keeps the body in its original scope. Quoted identifiers
    // can alias ordinary spellings. Taking a field's address can expose its parent.
    var opaque_use = false;
    for (first..last) |i| {
        const tok: Ast.TokenIndex = @intCast(i);
        const tag = t.tokenTag(tok);
        if (tag == .ampersand or tag == .keyword_comptime or tag == .keyword_struct or
            (tag == .identifier and t.tokenSlice(tok)[0] == '@')) opaque_use = true;
    }
    for (args) |arg| if (arg[0] == '@') {
        opaque_use = true;
    };
    if (opaque_use) {
        // "_" can't be forwarded. Keep the body with both roots observed.
        try out.writeAll("@\"ui.reader\".all();\n");
        try out.writeAll(t.source[end(t, first)..end(t, last)]);
        return;
    }
    var sites: std.ArrayList(Site) = .empty;
    defer sites.deinit(a);
    for (t.nodes.items(.tag), 0..) |tag, idx| {
        if (tag != .identifier) continue;
        const node: Node = @fromBackingInt(@intCast(idx));
        const tok = t.nodeMainToken(node);
        if (tok <= first or tok >= last) continue;
        const text = t.tokenSlice(tok);
        if (eq(u8, text, "_")) continue;
        const arg: usize = if (eq(u8, text, args[0])) 0 else if (eq(u8, text, args[1])) 1 else continue;
        var path: std.ArrayList(u8) = .empty;
        var cursor = tok + 1;
        // An unresolved suffix, method or whole-value use is conservative.
        while (cursor + 1 < last and t.tokenTag(cursor) == .period and t.tokenTag(cursor + 1) == .identifier) : (cursor += 2) {
            if (path.items.len != 0) try path.append(a, '.');
            try path.appendSlice(a, t.tokenSlice(cursor + 1));
        }
        try sites.append(a, .{ .start = t.tokenStart(tok), .end = end(t, tok), .arg = arg, .path = path.items });
    }
    std.mem.sort(Site, sites.items, {}, Site.before);
    // Also accepts a constant function that never reads either argument.
    try out.writeAll("@\"ui.reader\".begin();\n");
    var next = end(t, first);
    for (sites.items) |site| {
        try out.writeAll(t.source[next..site.start]);
        try out.print("(@\"ui.reader\".touch({d},\"{s}\",{s}))", .{ site.arg, site.path, t.source[site.start..site.end] });
        next = site.end;
    }
    try out.writeAll(t.source[next..end(t, last)]);
}

fn lower(a: std.mem.Allocator, input: [:0]const u8) ![]const u8 {
    var t = try Ast.parse(a, input, .{});
    defer t.deinit(a);
    if (t.errors.len != 0) return error.Syntax;
    var out: std.Io.Writer.Allocating = .init(a);
    try out.writer.writeAll(input);
    for (t.rootDecls()) |decl| try emit(a, t, &out.writer, decl);
    try out.writer.writeByte('\n');
    return out.written();
}

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    const cwd = std.Io.Dir.cwd();
    const bytes = try cwd.readFileAllocOptions(init.io, args[1], a, .limited(1024 * 1024), .of(u8), 0);
    try cwd.writeFile(init.io, .{ .sub_path = args[2], .data = try lower(a, bytes) });
}
