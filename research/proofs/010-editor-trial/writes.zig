//! Build step: infer `affected(command) ?u64` from the unchanged writers in Editor.apply.
//! Usage: zig run writes.zig -- domain.zig hint.zig      Tests: zig test writes.zig
const std = @import("std");
const Ast = std.zig.Ast;
const Node = Ast.Node;

// Trusted boundary: helper and apply bodies must match these token fingerprints exactly
// (whitespace and comments ignored). Any edit, even a harmless one, disables all hints.
const trusted = [_][2][]const u8{
    .{ "apply", "pub fn apply ( self : * Editor , command : Command ) ! void" },
    .{ "indexOf", "fn indexOf ( self : * const Editor , id : u64 ) ? usize { for ( self . items . items , 0 .. ) | issue , index | { if ( issue . id == id ) return index ; } return null ; }" },
    .{ "requireIndex", "fn requireIndex ( self : * const Editor , id : u64 ) error { UnknownIssue } ! usize { return self . indexOf ( id ) orelse error . UnknownIssue ; }" },
    .{ "edit", "fn edit ( self : * Editor , id : u64 ) error { UnknownIssue } ! * Issue { return & self . items . items [ try self . requireIndex ( id ) ] ; }" },
};

const Hint = struct { variant: []const u8, field: ?[]const u8 }; // field null: payload is the id
const Fail = error{Unsupported};

const Analyzer = struct {
    t: *const Ast,
    a: std.mem.Allocator,

    fn tag(z: Analyzer, n: Node.Index) Node.Tag {
        return z.t.nodeTag(n);
    }
    fn tok(z: Analyzer, i: Ast.TokenIndex) []const u8 {
        return z.t.tokenSlice(i);
    }
    fn text(z: Analyzer, first: Ast.TokenIndex, last: Ast.TokenIndex) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        var i = first;
        while (i <= last) : (i += 1) {
            if (i != first) try out.append(z.a, ' ');
            try out.appendSlice(z.a, z.tok(i));
        }
        return out.items;
    }
    fn nodeText(z: Analyzer, n: Node.Index) ![]const u8 {
        return z.text(z.t.firstToken(n), z.t.lastToken(n));
    }
    /// Member `name` of a container (`const name = ...` or `fn name`), or null.
    fn member(z: Analyzer, members: []const Node.Index, name: []const u8) ?Node.Index {
        for (members) |m| switch (z.tag(m)) {
            .simple_var_decl => if (eql(z.tok(z.t.fullVarDecl(m).?.ast.mut_token + 1), name)) return m,
            .fn_decl => {
                var b: [1]Node.Index = undefined;
                if (eql(z.tok(z.t.fullFnProto(&b, m).?.name_token.?), name)) return m;
            },
            else => {},
        };
        return null;
    }
    fn field(z: Analyzer, members: []const Node.Index, name: []const u8) ?Ast.full.ContainerField {
        for (members) |m| if (z.t.fullContainerField(m)) |f| if (eql(z.tok(f.ast.main_token), name)) return f;
        return null;
    }
    /// Top-level `const name = struct/union/enum {...}` -> members, if keyword matches.
    fn container(z: Analyzer, name: []const u8, kw: std.zig.Token.Tag) ?[]const Node.Index {
        const d = z.member(z.t.rootDecls(), name) orelse return null;
        if (z.tag(d) != .simple_var_decl) return null;
        return z.inlineContainer(z.t.fullVarDecl(d).?.ast.init_node.unwrap() orelse return null, kw);
    }
    fn inlineContainer(z: Analyzer, n: Node.Index, kw: std.zig.Token.Tag) ?[]const Node.Index {
        var b: [2]Node.Index = undefined;
        const c = z.t.fullContainerDecl(&b, n) orelse return null;
        if (z.t.tokenTag(c.ast.main_token) != kw) return null;
        return z.a.dupe(Node.Index, c.ast.members) catch null; // may point into `b`
    }

    fn run(z: Analyzer) ![]Hint {
        var hints: std.ArrayList(Hint) = .empty;
        if (z.t.errors.len != 0) return hints.items;
        const editor = z.container("Editor", .keyword_struct) orelse return hints.items;
        const cmd = z.container("Command", .keyword_union) orelse return hints.items;
        // Name resolution: nothing inside Editor may shadow top-level types we resolve.
        for ([_][]const u8{ "Issue", "Command", "Editor", "std" }) |n| if (z.member(editor, n) != null) return hints.items;
        for (z.t.rootDecls()) |d| if (z.tag(d) == .simple_var_decl) {
            if (z.inlineContainer(z.t.fullVarDecl(d).?.ast.init_node.unwrap() orelse continue, .keyword_struct)) |ms|
                if (z.member(ms, "Issue") != null) return hints.items;
        };
        const std_decl = z.member(z.t.rootDecls(), "std") orelse return hints.items;
        if (!eql(try z.nodeText(std_decl), "const std = @import ( \"std\" )")) return hints.items;
        const items = z.field(editor, "items") orelse return hints.items;
        if (!eql(try z.nodeText(items.ast.type_expr.unwrap().?), "std . ArrayList ( Issue )")) return hints.items;
        for (trusted) |fp| {
            const f = z.member(editor, fp[0]) orelse return hints.items;
            if (z.tag(f) != .fn_decl) return hints.items;
            const s = if (eql(fp[0], "apply")) z.t.nodeData(f).node_and_node[0] else f;
            if (!eql(try z.nodeText(s), fp[1])) return hints.items;
        }
        // apply body must be exactly one statement: `switch (command) { ... }`.
        var bb: [2]Node.Index = undefined;
        const body = z.t.blockStatements(&bb, z.t.nodeData(z.member(editor, "apply").?).node_and_node[1]).?;
        if (body.len != 1) return hints.items;
        const sw = z.t.fullSwitch(body[0]) orelse return hints.items;
        if (sw.label_token != null or z.tag(sw.ast.condition) != .identifier or
            !eql(z.tok(z.t.nodeMainToken(sw.ast.condition)), "command")) return hints.items;
        for (sw.ast.cases) |c| {
            if (z.prong(cmd, z.t.fullSwitchCase(c).?)) |h| try hints.append(z.a, h) else |_| {}
        }
        return hints.items;
    }

    fn prong(z: Analyzer, cmd: []const Node.Index, c: Ast.full.SwitchCase) !Hint {
        if (c.inline_token != null or c.ast.values.len != 1 or z.tag(c.ast.values[0]) != .enum_literal) return Fail.Unsupported;
        const pt = c.payload_token orelse return Fail.Unsupported;
        if (z.t.tokenTag(pt) != .identifier) return Fail.Unsupported; // `|*p|` rejected
        const cap = z.tok(pt);
        const variant = z.tok(z.t.nodeMainToken(c.ast.values[0]));
        const vf = z.field(cmd, variant) orelse return Fail.Unsupported;
        const vt = vf.ast.type_expr.unwrap() orelse return Fail.Unsupported;
        var issue_var: ?[]const u8 = null;
        var id_field: ?[]const u8 = null;
        var writes: std.ArrayList(Node.Index) = .empty;
        const e = c.ast.target_expr;
        var b: [2]Node.Index = undefined;
        if (z.tag(e) == .assign) {
            try writes.append(z.a, e);
        } else if (z.t.blockStatements(&b, e)) |st| {
            if (st.len < 1) return Fail.Unsupported;
            const vd = z.t.fullVarDecl(st[0]) orelse return Fail.Unsupported;
            if (!eql(z.tok(vd.ast.mut_token), "const") or vd.ast.type_node != .none or vd.comptime_token != null) return Fail.Unsupported;
            id_field = try z.editCall(vd.ast.init_node.unwrap() orelse return Fail.Unsupported, cap);
            issue_var = z.tok(vd.ast.mut_token + 1);
            for (st[1..]) |s| if (z.tag(s) == .assign) try writes.append(z.a, s) else return Fail.Unsupported;
        } else return Fail.Unsupported;
        for (writes.items) |w| {
            const lr = z.t.nodeData(w).node_and_node;
            if (!z.pure(lr[1], cap)) return Fail.Unsupported;
            // Walk the lvalue path back to its root, collecting field names.
            var path: std.ArrayList([]const u8) = .empty;
            var n = lr[0];
            while (z.tag(n) == .field_access) {
                const d = z.t.nodeData(n).node_and_token;
                try path.insert(z.a, 0, z.tok(d[1]));
                n = d[0];
            }
            if (path.items.len == 0) return Fail.Unsupported;
            if (issue_var) |v| {
                if (z.tag(n) != .identifier or !eql(z.tok(z.t.nodeMainToken(n)), v)) return Fail.Unsupported;
            } else {
                if (z.tag(n) != .grouped_expression) return Fail.Unsupported;
                const f = try z.editCall(z.t.nodeData(n).node_and_token[0], cap);
                id_field = f; // expression form has exactly one write
            }
            try z.scalarPath(path.items);
        }
        // The id expression must be a u64 field of the payload struct, or a u64 payload.
        if (id_field) |f| {
            const ms = z.inlineContainer(vt, .keyword_struct) orelse return Fail.Unsupported;
            const idf = z.field(ms, f) orelse return Fail.Unsupported;
            if (!eql(try z.nodeText(idf.ast.type_expr.unwrap().?), "u64")) return Fail.Unsupported;
        } else if (!eql(try z.nodeText(vt), "u64")) return Fail.Unsupported;
        return .{ .variant = variant, .field = id_field };
    }

    /// `try self.edit(cap)` -> null, `try self.edit(cap.f)` -> f; anything else fails.
    fn editCall(z: Analyzer, n: Node.Index, cap: []const u8) Fail!?[]const u8 {
        if (z.tag(n) != .@"try") return Fail.Unsupported;
        var b: [1]Node.Index = undefined;
        const call = z.t.fullCall(&b, z.t.nodeData(n).node) orelse return Fail.Unsupported;
        if (call.ast.params.len != 1 or z.tag(call.ast.fn_expr) != .field_access) return Fail.Unsupported;
        const fe = z.t.nodeData(call.ast.fn_expr).node_and_token;
        if (!z.isIdent(fe[0], "self") or !eql(z.tok(fe[1]), "edit")) return Fail.Unsupported;
        const arg = call.ast.params[0];
        if (z.isIdent(arg, cap)) return null;
        if (z.tag(arg) == .field_access) {
            const d = z.t.nodeData(arg).node_and_token;
            if (z.isIdent(d[0], cap)) return z.tok(d[1]);
        }
        return Fail.Unsupported;
    }
    fn isIdent(z: Analyzer, n: Node.Index, name: []const u8) bool {
        return z.tag(n) == .identifier and eql(z.tok(z.t.nodeMainToken(n)), name);
    }
    /// Side-effect-free right-hand side: literals, the capture, or fields of the capture.
    fn pure(z: Analyzer, n: Node.Index, cap: []const u8) bool {
        return switch (z.tag(n)) {
            .number_literal, .enum_literal => true,
            .identifier => z.isIdent(n, cap) or z.isIdent(n, "true") or z.isIdent(n, "false"),
            .field_access => z.pure(z.t.nodeData(n).node_and_token[0], cap),
            else => false,
        };
    }
    /// Path from Issue through by-value top-level structs to a scalar (bool/int/enum); never `id`.
    fn scalarPath(z: Analyzer, path: []const []const u8) Fail!void {
        var ty: []const u8 = "Issue";
        for (path, 0..) |name, i| {
            if (eql(name, "id")) return Fail.Unsupported;
            const ms = z.container(ty, .keyword_struct) orelse return Fail.Unsupported;
            const f = z.field(ms, name) orelse return Fail.Unsupported;
            const te = f.ast.type_expr.unwrap() orelse return Fail.Unsupported;
            if (z.tag(te) != .identifier) return Fail.Unsupported;
            ty = z.tok(z.t.nodeMainToken(te));
            if (z.member(ms, ty) != null) return Fail.Unsupported; // inner decl shadows top-level type
            if (i + 1 == path.len) {
                if (eql(ty, "bool") or z.container(ty, .keyword_enum) != null) return;
                if (ty.len > 1 and (ty[0] == 'u' or ty[0] == 'i')) {
                    _ = std.fmt.parseInt(u16, ty[1..], 10) catch return Fail.Unsupported;
                    if (z.member(z.t.rootDecls(), ty) == null) return;
                }
                return Fail.Unsupported;
            }
        }
    }
};

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

pub fn generate(a: std.mem.Allocator, source: [:0]const u8) ![]const u8 {
    var tree = try Ast.parse(a, source, .{});
    defer tree.deinit(a);
    const hints = try (Analyzer{ .t = &tree, .a = a }).run();
    var out: std.ArrayList(u8) = .empty;
    const w = struct {
        fn p(o: *std.ArrayList(u8), al: std.mem.Allocator, comptime f: []const u8, args: anytype) !void {
            try o.appendSlice(al, try std.fmt.allocPrint(al, f, args));
        }
    }.p;
    try w(&out, a, "// Generated by writes.zig. Regenerate whenever domain.zig changes.\nconst domain = @import(\"domain\");\n\n" ++
        "pub fn affected(command: domain.Command) ?u64 {{\n", .{});
    if (hints.len == 0) {
        try w(&out, a, "    _ = command;\n    return null;\n}}\n", .{});
        return out.items;
    }
    try w(&out, a, "    return switch (command) {{\n", .{});
    for (hints) |h| if (h.field) |f|
        try w(&out, a, "        .{f} => |p| p.{f},\n", .{ std.zig.fmtId(h.variant), std.zig.fmtId(f) })
    else
        try w(&out, a, "        .{f} => |p| p,\n", .{std.zig.fmtId(h.variant)});
    try w(&out, a, "        else => null,\n    }};\n}}\n", .{});
    return out.items;
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 3) return error.Usage; // writes domain.zig hint.zig
    const a = init.arena.allocator();
    const cwd = std.Io.Dir.cwd();
    const src = try cwd.readFileAllocOptions(init.io, args[1], a, .limited(1 << 22), .of(u8), 0);
    try cwd.writeFile(init.io, .{ .sub_path = args[2], .data = try generate(a, src) });
}

// ---- tests: real domain plus falsifying mutants ----
const domain_src = @embedFile("domain.zig");

var test_arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
fn gen(from: []const u8, to: []const u8) ![]const u8 {
    const al = test_arena.allocator();
    if (from.len != 0 and std.mem.count(u8, domain_src, from) != 1) return error.MutantAnchorNotUnique;
    const s = if (from.len == 0) domain_src else try std.mem.replaceOwned(u8, al, domain_src, from, to);
    return generate(al, try al.dupeSentinel(u8, s, 0));
}
fn expectHints(out: []const u8, want: []const []const u8) !void {
    for (want) |x| if (std.mem.indexOf(u8, out, x) == null) return error.MissingHint;
    try std.testing.expectEqual(want.len, std.mem.count(u8, out, "=> |p|"));
}
const set_done = ".set_done => |args| (try self.edit(args.id)).flags.done = args.done,";

test "frozen domain: only direct scalar writers get hints" {
    try expectHints(try gen("", ""), &.{ ".set_done => |p| p.id", ".set_urgent => |p| p.id" });
}
test "block form with const issue is accepted" {
    try expectHints(try gen(set_done, ".set_done => |args| { const it = try self.edit(args.id); it.flags.done = args.done; },"), &.{ "set_done", "set_urgent" });
}
test "countertests fall back to null" {
    const cases = [_][2][]const u8{
        // changed helper semantics -> everything off
        .{ "return &self.items.items[try self.requireIndex(id)];", "return &self.items.items[0];" },
        .{ "if (issue.id == id) return index;", "if (issue.id == id + 1) return index;" },
        .{ "        switch (command) {", "        self.last_id += 0;\n        switch (command) {" },
        .{ "    pub fn find(", "    const Issue = Command;\n    pub fn find(" },
        .{ "            },\n        }\n    }\n\n    fn indexOf", "            },\n        }\n        self.last_id = 0;\n    }\n\n    fn indexOf" },
        .{ "pub fn apply(self: *Editor, command: Command)", "pub fn apply(self: *Editor, command: Command, x: u8)" },
    };
    for (cases) |c| try expectHints(try gen(c[0], c[1]), &.{});
    const local = [_][]const u8{
        ".set_done => |args| (try self.edit(args.id)).id = 7,", // identity write
        ".set_done => |args| (try self.edit(args.id)).flags.done = self.bump(),", // impure rhs
        ".set_done => |args| (try self.edit(args.to)).flags.done = args.done,", // non-id field
        ".set_done => |*args| (try self.edit(args.id)).flags.done = args.done,", // pointer capture
        ".set_done => |args| { const it = try self.edit(args.id); it.flags.done = args.done; self.context.filter = .all; },",
        ".set_done => |args| { var it = try self.edit(args.id); it.flags.done = args.done; },",
        ".set_done => |args| { const it = try self.edit(args.id); it.title = args.title; },", // slice field
        ".set_done => |args| (try self.edit(args.id)).save = .idle,", // union field
        ".set_done => |args| { const it = try self.edit(args.id); it.flags.done = args.done; (try self.edit(args.id)).flags.urgent = true; },",
        ".set_done => |args| { const it = try self.edit(args.id); const o = try self.edit(args.id); o.flags.done = args.done; },",
    };
    for (local) |c| try expectHints(try gen(set_done, c), &.{".set_urgent => |p| p.id"});
    // Shared flags through a pointer: writing one would change every aliasing issue.
    try expectHints(try gen("flags: Flags = .{},", "flags: *Flags,"), &.{});
    try expectHints(try gen("    done: bool = false,", "    done: ?bool = false,"), &.{".set_urgent => |p| p.id"});
    try expectHints(try gen("pub const Issue = struct {", "pub const Issue = struct {\n    const Flags = *Shared;"), &.{});
    try expectHints(try gen("    fn freeIssue(", "    fn unrelated(self: *Editor) void {\n        self.last_id = 0;\n    }\n    fn freeIssue("), &.{ "set_done", "set_urgent" });
    try expectHints(try gen("pub const Editor", "pub const Editor = ;"), &.{});
}
