//! Mixed-call experiment. Parse a closed Zig subset, resolve each local
//! binding once, and specialize only the direct calls that are reachable.
const std = @import("std");
const Ast = std.zig.Ast;
const Node = Ast.Node.Index;
const Text = []const u8;
const Allocator = std.mem.Allocator;
const Mode = enum { concrete, generic, strict };
const head = "const d = @import(\"domain\");";
const marker = "@import(\"ui\").State(d.Model)";
fn eq(a: Text, b: Text) bool {
    return std.mem.eql(u8, a, b);
}

const Kind = enum { state, observer, ptr, value };
const Param = struct { name: Text, ty: Text, kind: Kind };
const Decl = struct {
    name: Text,
    args: []const Param,
    result: Text,
    body: Node,
    entry: bool,
};
// A location's shape is fully static. For a proxy the witness is a Zig
// expression used exclusively inside @TypeOf. It never includes a row index.
const Shape = union(enum) {
    plain,
    inferred,
    tracked: Text,
    fn same(a: Shape, b: Shape) bool {
        return switch (a) {
            .plain => b == .plain,
            .inferred => b == .inferred,
            .tracked => |path| b == .tracked and eq(path, b.tracked),
        };
    }
};
const Loc = struct { code: Text, shape: Shape };
const Binding = union(enum) { root, alias: Shape, local, value };
const Job = struct { decl: Decl, symbol: Text, shapes: []const Shape };
const ErrorSite = struct { line: usize = 1, column: usize = 1 };

const Pass = struct {
    a: Allocator,
    t: Ast,
    mode: Mode,
    root_ty: Text,
    site: *ErrorSite,
    decls: std.StringHashMapUnmanaged(Decl) = .empty,
    jobs: std.ArrayList(Job) = .empty,
    locals: std.StringHashMapUnmanaged(Binding) = .empty,
    writing: bool = false,
    checking: bool = false,

    fn fmt(p: *Pass, comptime pattern: Text, args: anytype) !Text {
        return std.fmt.allocPrint(p.a, pattern, args);
    }
    fn at(p: *Pass, n: Node) void {
        const loc = p.t.tokenLocation(0, p.t.firstToken(n));
        p.site.* = .{ .line = loc.line + 1, .column = loc.column + 1 };
    }
    fn name(p: *Pass, tok: Ast.TokenIndex) !Text {
        const id = p.t.tokenSlice(tok);
        if (id[0] == '@' or eq(id, "_") or eq(id, "d") or eq(id, p.root_ty) or eq(id, "Access") or eq(id, "Store") or std.mem.startsWith(u8, id, "spec_")) return error.ReservedName;
        return id;
    }
    fn collect(p: *Pass, n: Node) !void {
        p.at(n);
        const t = p.t;
        if (t.nodeTag(n) != .fn_decl) return error.FunctionExpected;
        var buf: [1]Node = undefined;
        const f = t.fullFnProto(&buf, n).?;
        if (f.extern_export_inline_token != null or f.ast.align_expr != .none or f.ast.addrspace_expr != .none or f.ast.section_expr != .none or f.ast.callconv_expr != .none) return error.Signature;
        const id = try p.name(f.name_token orelse return error.Signature);
        if (p.decls.contains(id)) return error.DuplicateName;
        const result = t.getNodeSource(f.ast.return_type.unwrap() orelse return error.Signature);
        if (!eq(result, "void") and !eq(result, "u16") and !(f.visib_token != null and eq(result, "d.Task"))) return error.UnsupportedResult;
        var params: std.ArrayList(Param) = .empty;
        var it = f.iterate(&t);
        const entry = f.visib_token != null;
        while (it.next()) |param| {
            if (param.comptime_noalias != null or param.anytype_ellipsis3 != null) return error.Signature;
            const arg = try p.name(param.name_token orelse return error.Signature);
            const ty = t.getNodeSource(param.type_expr orelse return error.Signature);
            const kind: Kind = if (std.mem.startsWith(u8, ty, "*") and eq(ty[1..], p.root_ty))
                .state
            else if (std.mem.startsWith(u8, ty, "*const ") and eq(ty[7..], p.root_ty))
                .observer
            else if (eq(ty, "*d.Task") or eq(ty, "*d.Flags"))
                .ptr
            else if (eq(ty, "usize") or eq(ty, "d.Task") or eq(ty, "u16"))
                .value
            else
                return error.UnsupportedParameter;
            if ((kind == .state or kind == .observer) and !entry) return error.PrivateRoot;
            if (!entry and kind == .ptr and !eq(result, "void")) return error.MutableReader;
            try params.append(p.a, .{ .name = arg, .ty = ty, .kind = kind });
        }
        const decl = Decl{ .name = id, .entry = entry, .args = params.items, .result = result, .body = t.nodeData(n).node_and_node[1] };
        try p.decls.put(p.a, id, decl);
        if (entry) try p.jobs.append(p.a, .{ .decl = decl, .symbol = id, .shapes = &.{} });
    }

    fn use(p: *Pass, f: Decl, types: []Shape) !Text {
        if (p.checking) return f.name;
        if (p.mode == .generic) for (types, f.args) |*ty, param| {
            if (param.kind == .ptr) ty.* = .inferred;
        };
        var number: usize = 0;
        for (p.jobs.items) |j| {
            if (!eq(j.decl.name, f.name)) continue;
            number += 1;
            for (j.shapes, types) |old, new| {
                if (!old.same(new)) break;
            } else return j.symbol;
        }
        if (number != 0 and p.mode == .strict) return error.SecondSpecialization;
        const symbol = try p.fmt("spec_{s}_{d}", .{ f.name, number });
        try p.jobs.append(p.a, .{ .decl = f, .symbol = symbol, .shapes = types });
        return symbol;
    }

    fn bind(p: *Pass, id: Text, b: Binding) !void {
        if (p.locals.contains(id) or p.decls.contains(id)) return error.DuplicateName;
        try p.locals.put(p.a, id, b);
    }
    fn root(p: *Pass, n: Node) bool {
        return p.t.nodeTag(n) == .identifier and (p.locals.get(p.t.getNodeSource(n)) orelse return false) == .root;
    }
    fn child(p: *Pass, base: Loc, key: Text) !Loc {
        if (key[0] == '@') return error.UnsupportedField;
        return switch (base.shape) {
            .plain => .{ .shape = .plain, .code = try p.fmt("(&({s}).{s})", .{ base.code, key }) },
            .inferred => .{ .shape = .inferred, .code = try p.fmt("Access.field({s},\"{s}\")", .{ base.code, key }) },
            .tracked => |path| .{ .shape = .{ .tracked = try p.fmt("{s}.child(\"{s}\")", .{ path, key }) }, .code = try p.fmt("{s}.child(\"{s}\")", .{ base.code, key }) },
        };
    }
    fn place(p: *Pass, n: Node, mutable: bool) anyerror!Loc {
        const t = p.t;
        const data = t.nodeData(n);
        switch (t.nodeTag(n)) {
            .identifier => {
                const id = t.getNodeSource(n);
                const binding = p.locals.get(id) orelse return error.UnknownLocation;
                return switch (binding) {
                    .root => .{ .code = try p.fmt("{s}.root()", .{id}), .shape = .{ .tracked = "@as(*Store, undefined).root()" } },
                    .alias => |s| .{ .code = id, .shape = s },
                    .value, .local => if (mutable and binding == .value) error.ImmutableValue else .{ .code = try p.fmt("(&{s})", .{id}), .shape = .plain },
                };
            },
            .field_access => {
                const base, const tok = data.node_and_token;
                const key = t.tokenSlice(tok);
                if (p.root(base) and eq(key, "tasks")) return error.BorrowedSlice;
                return p.child(try p.place(base, mutable), key);
            },
            .array_access => {
                const arr, const idx = data.node_and_node;
                if (t.nodeTag(arr) != .field_access) return error.ExpectedTaskIndex;
                const base, const tok = t.nodeData(arr).node_and_token;
                if (!p.root(base) or !eq(t.tokenSlice(tok), "tasks")) return error.ExpectedTaskIndex;
                return .{ .code = try p.fmt("{s}.row({s})", .{ t.getNodeSource(base), try p.expr(idx) }), .shape = .{ .tracked = "@as(*Store, undefined).row(0)" } };
            },
            else => return error.UnknownLocation,
        }
    }
    fn looksLikeRef(p: *Pass, n: Node) bool {
        return switch (p.t.nodeTag(n)) {
            .address_of => true,
            .identifier => (p.locals.get(p.t.getNodeSource(n)) orelse return false) == .alias,
            .@"if" => p.looksLikeRef(p.t.fullIf(n).?.ast.then_expr),
            else => false,
        };
    }
    fn ref(p: *Pass, n: Node) anyerror!Loc {
        const t = p.t;
        switch (t.nodeTag(n)) {
            .identifier => if (p.looksLikeRef(n)) return p.place(n, true),
            .address_of => {
                const target = t.nodeData(n).node;
                if (t.nodeTag(target) == .identifier) {
                    if ((p.locals.get(t.getNodeSource(target)) orelse return error.NotDraft) != .local) return error.NotDraft;
                }
                return p.place(target, true);
            },
            .@"if" => {
                const branch = t.fullIf(n).?;
                if (branch.payload_token != null or branch.error_token != null) return error.Condition;
                const left = try p.ref(branch.ast.then_expr);
                const right = try p.ref(branch.ast.else_expr.unwrap() orelse return error.Condition);
                if (left.shape == .inferred or !left.shape.same(right.shape)) return error.MixedRuntimeTargets;
                return .{ .shape = left.shape, .code = try p.fmt("(if ({s}) {s} else {s})", .{ try p.expr(branch.ast.cond_expr), left.code, right.code }) };
            },
            else => {},
        }
        return error.ExpectedReference;
    }
    fn call(p: *Pass, n: Node, statement: bool) anyerror!Text {
        const t = p.t;
        var buf: [1]Node = undefined;
        const c = t.fullCall(&buf, n).?.ast;
        if (t.nodeTag(c.fn_expr) != .identifier) return error.OpaqueCall;
        const callee = t.getNodeSource(c.fn_expr);
        const f = p.decls.get(callee) orelse return error.OpaqueCall;
        if (f.entry or f.args.len != c.params.len or statement != eq(f.result, "void")) return error.CallSignature;
        if (!p.writing and statement) return error.ReadOnly;
        // Distribute the call over a source-level choice. With exactly one
        // argument no other evaluations are duplicated or moved across it.
        if (statement and f.args.len == 1 and f.args[0].kind == .ptr and t.nodeTag(c.params[0]) == .@"if") {
            const branch = t.fullIf(c.params[0]).?;
            if (branch.payload_token != null or branch.error_token != null) return error.Condition;
            const yes = try p.direct(f, &.{branch.ast.then_expr});
            const no = try p.direct(f, &.{branch.ast.else_expr.unwrap() orelse return error.Condition});
            return p.fmt("if ({s}) {s} else {s}", .{ try p.expr(branch.ast.cond_expr), yes, no });
        }
        return p.direct(f, c.params);
    }
    fn direct(p: *Pass, f: Decl, params: []const Node) anyerror!Text {
        const origins = try p.a.alloc(Shape, f.args.len);
        const args = try p.a.alloc(Text, f.args.len);
        for (f.args, params, 0..) |formal, arg, i| {
            if (formal.kind == .ptr) {
                const loc = try p.ref(arg);
                origins[i] = loc.shape;
                args[i] = loc.code;
            } else {
                origins[i] = .plain;
                args[i] = try p.expr(arg);
            }
        }
        const symbol = try p.use(f, origins);
        return p.fmt("{s}({s})", .{ symbol, try std.mem.join(p.a, ", ", args) });
    }
    fn expr(p: *Pass, n: Node) anyerror!Text {
        const t = p.t;
        const data = t.nodeData(n);
        switch (t.nodeTag(n)) {
            .identifier => {
                const id = t.getNodeSource(n);
                if (eq(id, "true") or eq(id, "false")) return id;
                const b = p.locals.get(id) orelse return error.UnknownName;
                if (b == .value or b == .local) return id;
                return error.EscapingReference;
            },
            .number_literal => return t.getNodeSource(n),
            .array_access, .field_access => {
                const loc = try p.place(n, false);
                return switch (loc.shape) {
                    .plain => p.fmt("({s}).*", .{loc.code}),
                    .inferred => p.fmt("Access.read({s})", .{loc.code}),
                    .tracked => p.fmt("{s}.get()", .{loc.code}),
                };
            },
            .call, .call_one => return p.call(n, false),
            .bool_not => return p.fmt("(!{s})", .{try p.expr(data.node)}),
            .add_sat, .sub_sat, .bool_and, .bool_or, .equal_equal => {
                const x, const y = data.node_and_node;
                return p.fmt("({s} {s} {s})", .{ try p.expr(x), t.tokenSlice(t.nodeMainToken(n)), try p.expr(y) });
            },
            .@"if" => {
                const branch = t.fullIf(n).?;
                if (branch.payload_token != null or branch.error_token != null) return error.Condition;
                return p.fmt("(if ({s}) {s} else {s})", .{ try p.expr(branch.ast.cond_expr), try p.expr(branch.ast.then_expr), try p.expr(branch.ast.else_expr.unwrap() orelse return error.Condition) });
            },
            else => return error.UnsupportedExpression,
        }
    }

    fn stmt(p: *Pass, s: Node, w: *std.Io.Writer) anyerror!void {
        const t = p.t;
        p.at(s);
        switch (t.nodeTag(s)) {
            .simple_var_decl => {
                const v = t.fullVarDecl(s).?;
                if (v.ast.type_node != .none or v.comptime_token != null) return error.LocalDeclaration;
                const id = try p.name(v.ast.mut_token + 1);
                const mutable = t.tokenTag(v.ast.mut_token) == .keyword_var;
                const rhs = v.ast.init_node.unwrap() orelse return error.LocalDeclaration;
                if (p.looksLikeRef(rhs)) {
                    if (mutable) return error.MutableReference;
                    const loc = try p.ref(rhs);
                    try p.bind(id, .{ .alias = loc.shape });
                    try w.print("const {s} = {s};\n", .{ id, loc.code });
                } else {
                    const value = try p.expr(rhs);
                    try p.bind(id, if (mutable) .local else .value);
                    try w.print("{s} {s} = {s};\n", .{ if (mutable) "var" else "const", id, value });
                }
            },
            .assign => {
                if (!p.writing) return error.ReadOnly;
                const lhs, const rhs = t.nodeData(s).node_and_node;
                if (t.nodeTag(lhs) != .field_access and t.nodeTag(lhs) != .array_access) return error.UnknownLocation;
                const loc = try p.place(lhs, true);
                const val = try p.expr(rhs);
                switch (loc.shape) {
                    .plain => try w.print("({s}).* = {s};\n", .{ loc.code, val }),
                    .inferred => try w.print("Access.write({s},{s});\n", .{ loc.code, val }),
                    .tracked => try w.print("{s}.set({s});\n", .{ loc.code, val }),
                }
            },
            .call, .call_one => try w.print("{s};\n", .{try p.call(s, true)}),
            .@"return" => try w.print("return {s};\n", .{try p.expr(t.nodeData(s).opt_node.unwrap() orelse return error.UnsupportedResult)}),
            else => return error.UnsupportedStatement,
        }
    }

    // A runtime choice can produce two incompatible pointer types. Keep
    // the choice exactly where written and put the subsequent operations
    // inside each arm. One split per body bounds duplication at 2x.
    fn block(p: *Pass, stmts: []const Node, w: *std.Io.Writer, allow_split: bool) anyerror!void {
        for (stmts, 0..) |s, i| {
            p.stmt(s, w) catch |err| {
                if (err != error.MixedRuntimeTargets or p.t.nodeTag(s) != .simple_var_decl or p.mode == .strict) return err;
                const decl = p.t.fullVarDecl(s).?;
                const rhs = decl.ast.init_node.unwrap().?;
                if (p.t.nodeTag(rhs) != .@"if" or !p.looksLikeRef(rhs)) return err;
                if (!allow_split) return error.SecondMixedAlias;
                const id = try p.name(decl.ast.mut_token + 1);
                const branch = p.t.fullIf(rhs).?;
                const cond = try p.expr(branch.ast.cond_expr);
                try w.print("if ({s}) {{\n", .{cond});
                for ([_]Node{ branch.ast.then_expr, branch.ast.else_expr.unwrap() orelse return error.Condition }, 0..) |arm, k| {
                    if (k == 1) try w.writeAll("} else {\n");
                    const saved = p.locals;
                    p.locals = try saved.clone(p.a);
                    defer p.locals = saved;
                    const loc = try p.ref(arm);
                    try p.bind(id, .{ .alias = loc.shape });
                    try w.print("const {s} = {s};\n", .{ id, loc.code });
                    try p.block(stmts[i + 1 ..], w, false);
                }
                try w.writeAll("}\n");
                return;
            };
        }
    }

    fn emit(p: *Pass, job: Job, w: *std.Io.Writer) !void {
        const f = job.decl;
        p.at(f.body);
        p.locals.clearRetainingCapacity();
        p.writing = f.entry or eq(f.result, "void");
        try w.print("{s}fn {s}(", .{ if (f.entry) "pub " else "", job.symbol });
        for (f.args, 0..) |arg, i| {
            if (i != 0) try w.writeAll(", ");
            var ty = arg.ty;
            switch (arg.kind) {
                .state, .observer => {
                    ty = "*Store";
                    if (arg.kind == .observer) p.writing = false;
                    try p.bind(arg.name, .root);
                },
                .ptr => {
                    const s: Shape = if (f.entry or p.checking) .plain else job.shapes[i];
                    ty = switch (s) {
                        .plain => arg.ty,
                        .inferred => "anytype",
                        .tracked => |path| try p.fmt("@TypeOf({s})", .{path}),
                    };
                    try p.bind(arg.name, .{ .alias = s });
                },
                .value => try p.bind(arg.name, .value),
            }
            try w.print("{s}:{s}", .{ arg.name, ty });
        }
        try w.print(") {s} {{\n", .{f.result});
        if (!f.entry) for (f.args) |arg| {
            if (arg.kind == .ptr) try w.print("comptime Access.check({s},@TypeOf({s}));\n", .{ arg.ty[1..], arg.name });
        };
        var buf: [2]Node = undefined;
        const statements = p.t.blockStatements(&buf, f.body) orelse return error.ExpectedBlock;
        try p.block(statements, w, true);
        try w.writeAll("}\n");
    }
};

fn lower(a: Allocator, src: [:0]const u8, mode: Mode, site: *ErrorSite) !Text {
    var t = try Ast.parse(a, src, .{});
    defer t.deinit(a);
    if (t.errors.len != 0) return error.SourceSyntax;
    const decls = t.rootDecls();
    if (decls.len < 3 or !eq(t.getNodeSource(decls[0]), head[0 .. head.len - 1]) or
        t.nodeTag(decls[1]) != .simple_var_decl) return error.MissingState;
    const state = t.fullVarDecl(decls[1]).?;
    const init = state.ast.init_node.unwrap() orelse return error.MissingState;
    if (t.tokenTag(state.ast.mut_token) != .keyword_const or state.ast.type_node != .none or
        state.ast.mut_token != t.firstToken(decls[1]) or !eq(t.getNodeSource(init), marker)) return error.MissingState;
    const root_ty = t.tokenSlice(state.ast.mut_token + 1);
    if (root_ty[0] == '@' or eq(root_ty, "d") or eq(root_ty, "_")) return error.ReservedName;
    var p = Pass{ .a = a, .t = t, .mode = mode, .site = site, .root_ty = root_ty };
    for (decls[2..]) |n| try p.collect(n);
    var out = std.Io.Writer.Allocating.init(a);
    // Closed grammar validation, even for helpers with no reachable callers.
    var it = p.decls.valueIterator();
    p.checking = true;
    while (it.next()) |f| {
        if (!f.entry) try p.emit(.{ .decl = f.*, .symbol = f.name, .shapes = &.{} }, &out.writer);
    }
    p.checking = false;
    out.writer.end = 0;
    try out.writer.writeAll(head ++ "\nconst Store = @import(\"runtime\").Store;\nconst Access = @import(\"access\");\n");
    var cursor: usize = 0;
    while (cursor < p.jobs.items.len) : (cursor += 1) {
        if (cursor > p.decls.count() * 32) return error.TooManySpecializations;
        try p.emit(p.jobs.items[cursor], &out.writer);
    }
    var tree = try Ast.parse(a, try a.dupeSentinel(u8, out.written(), 0), .{});
    defer tree.deinit(a);
    if (tree.errors.len != 0) return error.OutputSyntax;
    var fmt = std.Io.Writer.Allocating.init(a);
    try tree.render(a, &fmt.writer, .{});
    return fmt.written();
}
pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 4) return error.Usage;
    const cwd = std.Io.Dir.cwd();
    const src = try cwd.readFileAllocOptions(init.io, args[2], a, .limited(1024 * 1024), .of(u8), 0);
    const mode = std.meta.stringToEnum(Mode, args[1]) orelse return error.Mode;
    var site: ErrorSite = .{};
    const code = lower(a, src, mode, &site) catch |err| {
        std.debug.print("{s}:{d}:{d}: {s}\n", .{ args[2], site.line, site.column, @errorName(err) });
        return err;
    };
    try cwd.writeFile(init.io, .{ .sub_path = args[3], .data = code });
}

const sample = @embedFile("mixed.ui.zig");
const preamble = head ++ "\nconst Project = " ++ marker ++ ";\n";
test "policy refusing two representations fails at the second call" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var site: ErrorSite = .{};
    try std.testing.expectError(error.SecondSpecialization, lower(arena.allocator(), sample, .strict, &site));
    try std.testing.expectEqual(7, site.line);
}
test "renamed bindings follow their declarations, unrelated numeric indices do not create types" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const source = preamble ++
        \\pub fn act(draft: *Project, board: *d.Task) void {
        \\    const target = &draft.tasks[2];
        \\    go(target);
        \\    go(&draft.tasks[3]);
        \\    go(board);
        \\}
        \\fn go(item: *d.Task) void { item.points = 7; }
    ;
    var site: ErrorSite = .{};
    const result = try lower(arena.allocator(), source, .concrete, &site);
    try std.testing.expectEqual(2, std.mem.count(u8, result, "fn spec_go"));
    try std.testing.expect(std.mem.find(u8, result, "spec_go_0(draft.row(3))") != null);
    try std.testing.expect(std.mem.find(u8, result, "spec_go_1(board)") != null);
    const g = try lower(arena.allocator(), source, .generic, &site);
    try std.testing.expectEqual(1, std.mem.count(u8, g, "fn spec_go"));
}
test "reject lost provenance, pointer escapes, mixed joins, and writes in views" {
    const begin = preamble ++ "pub fn act(s:*Project,draft:*d.Task,i:usize) void {";
    const cases = [_]struct { Text, anyerror }{
        .{ begin ++ "const x=if(s.open) &s.tasks[i] else draft; const y=if(s.open) draft else &s.tasks[i]; edit(x);edit(y);} fn edit(t:*d.Task) void {t.points=0;}", error.SecondMixedAlias },
        .{ begin ++ "const x=if(s.open) &s.tasks[i].flags else if(s.open) &s.tasks[i].flags else &s.tasks[i].backup; mark(x);} fn mark(t:*d.Flags) void {t.done=true;}", error.MixedRuntimeTargets },
        .{ begin ++ "var a=&s.tasks[i];}", error.MutableReference },
        .{ begin ++ "const x=s.tasks;}", error.BorrowedSlice },
        .{ begin ++ "const x=s.tasks[i];x.points=0;}", error.ImmutableValue },
        .{ begin ++ "d.save(&s.tasks[i]);}", error.OpaqueCall },
        .{ begin ++ "const ptr=&s.tasks[i];s.tasks[i].points=ptr;}", error.EscapingReference },
        .{ begin ++ "const bad=@intFromPtr(draft);}", error.UnsupportedExpression },
        .{ begin ++ "const f=helper; f(draft);} fn helper(t:*d.Task) void {t.points=0;}", error.UnknownName },
        .{ begin ++ "const ref=draft; const ref=&s.tasks[i];}", error.DuplicateName },
        .{ begin ++ "} fn unused(t:*d.Task) void {external(t);}", error.OpaqueCall },
        .{ begin ++ "} fn leak(t:*d.Task) *d.Task {return t;}", error.UnsupportedResult },
        .{ preamble ++ "pub fn see(s:*const Project,i:usize) u16 {s.tasks[i].points=7;return 0;}", error.ReadOnly },
        .{ preamble ++ "pub fn see(s:*const Project,i:usize) u16 {edit(&s.tasks[i]);return 0;} fn edit(t:*d.Task) void {t.points=1;}", error.ReadOnly },
    };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (cases) |c| {
        const src = try a.dupeSentinel(u8, c[0], 0);
        inline for (.{ Mode.concrete, Mode.generic }) |mode| {
            var site: ErrorSite = .{};
            try std.testing.expectError(c[1], lower(a, src, mode, &site));
            try std.testing.expect(site.line >= 3);
        }
    }
}
