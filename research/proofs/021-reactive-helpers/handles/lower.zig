//! Parse the closed author grammar. Only host parameters cross the raw-pointer
//! boundary. Public functions are host-only entry points. All local aliases,
//! choices and private helper calls carry typed handles. A function returning
//! a scalar is a view, so it may read but cannot invoke a mutator.
const std = @import("std");
const Ast = std.zig.Ast;
const Node = Ast.Node.Index;
const Text = []const u8;
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

fn eq(a: Text, b: Text) bool {
    return std.mem.eql(u8, a, b);
}

const Kind = enum {
    scalar,
    text,
    task,
    read_task,
    flags,
    read_flags,
    slice,
    draft,

    fn parameter(ty: Text) !Kind {
        if (eq(ty, "[]const u8")) return .text;
        if (eq(ty, "*Task") or eq(ty, "*d.Task")) return .task;
        if (eq(ty, "*const Task") or eq(ty, "*const d.Task")) return .read_task;
        if (eq(ty, "*d.Flags")) return .flags;
        if (eq(ty, "*const d.Flags")) return .read_flags;
        if (eq(ty, "[]Task") or eq(ty, "[]d.Task")) return .slice;
        if (eq(ty, "bool") or eq(ty, "usize") or eq(ty, "u8") or eq(ty, "u32")) return .scalar;
        return error.UnsupportedType;
    }
};

const Expr = struct { kind: Kind = .scalar, code: Text };
const Param = struct { name: Text, ty: Text, kind: Kind };
const Decl = struct { name: Text, entry: bool, args: []const Param, result: Text, body: Node };
const Member = struct { base: Expr, name: Text, kind: Kind };
const Binding = struct { name: Text, kind: Kind };
const Pass = struct {
    a: Allocator,
    t: Ast,
    decls: std.StringHashMapUnmanaged(Decl) = .empty,
    locals: std.ArrayList(Binding) = .empty,

    fn fmt(p: *Pass, comptime pattern: Text, args: anytype) !Text {
        return std.fmt.allocPrint(p.a, pattern, args);
    }

    fn name(p: *Pass, tok: Ast.TokenIndex) !Text {
        const id = p.t.tokenSlice(tok);
        if (id[0] == '@' or eq(id, "_") or eq(id, "d") or eq(id, "Task") or
            eq(id, "ctx") or eq(id, "rt") or std.mem.startsWith(u8, id, "__h_"))
            return error.ReservedName;
        return id;
    }

    fn lookup(p: *Pass, id: Text) ?Kind {
        for (p.locals.items) |local| if (eq(local.name, id)) return local.kind;
        return null;
    }

    fn bind(p: *Pass, id: Text, kind: Kind) !void {
        if (p.lookup(id) != null or p.decls.contains(id)) return error.DuplicateName;
        try p.locals.append(p.a, .{ .name = id, .kind = kind });
    }

    fn collect(p: *Pass, n: Node) !void {
        const t = p.t;
        if (t.nodeTag(n) != .fn_decl) return error.UnsupportedDeclaration;
        var buf: [1]Node = undefined;
        const f = t.fullFnProto(&buf, n).?;
        const id = try p.name(f.name_token orelse return error.ExpectedName);
        if (p.decls.contains(id)) return error.DuplicateName;
        if (f.extern_export_inline_token != null or f.ast.align_expr != .none or
            f.ast.addrspace_expr != .none or f.ast.section_expr != .none or f.ast.callconv_expr != .none)
            return error.UnsupportedSignature;
        const result = t.getNodeSource(f.ast.return_type.unwrap() orelse return error.ExpectedResult);
        if (!eq(result, "void") and try Kind.parameter(result) != .scalar) return error.PointerReturn;
        const entry = f.visib_token != null;
        var args: std.ArrayList(Param) = .empty;
        var it = f.iterate(&t);
        while (it.next()) |arg| {
            if (arg.comptime_noalias != null or arg.anytype_ellipsis3 != null) return error.UnsupportedSignature;
            const ty = t.getNodeSource(arg.type_expr orelse return error.ExpectedType);
            const kind = try Kind.parameter(ty);
            if (entry and (kind == .flags or kind == .read_flags)) return error.ExpectedTask;
            try args.append(p.a, .{ .name = try p.name(arg.name_token orelse return error.ExpectedName), .ty = ty, .kind = kind });
        }
        try p.decls.put(p.a, id, .{ .name = id, .entry = entry, .args = args.items, .result = result, .body = t.nodeData(n).node_and_node[1] });
    }

    fn scalar(p: *Pass, n: Node) anyerror!Text {
        const value = try p.expr(n);
        if (value.kind != .scalar) return error.ExpectedScalar;
        return value.code;
    }

    // Projections and address taking keep the original location. In contrast,
    // a mutable local initialized by value owns its own untracked storage.
    fn location(p: *Pass, n: Node) anyerror!Expr {
        const t = p.t;
        switch (t.nodeTag(n)) {
            .identifier => {
                const id = t.getNodeSource(n);
                const kind = p.lookup(id) orelse return error.UnknownName;
                if (kind == .draft) return .{ .code = try p.fmt("rt.local(&{s})", .{id}), .kind = .task };
                return .{ .code = id, .kind = kind };
            },
            .array_access => {
                const base, const index = t.nodeData(n).node_and_node;
                const span = try p.location(base);
                if (span.kind != .slice) return error.ExpectedSlice;
                return .{ .kind = .task, .code = try p.fmt("{s}.at({s})", .{ span.code, try p.scalar(index) }) };
            },
            .field_access => {
                const base, const field = t.nodeData(n).node_and_token;
                const id = t.tokenSlice(field);
                if (!eq(id, "flags") and !eq(id, "backup")) return error.UnsupportedChild;
                const parent = try p.location(base);
                const kind: Kind = switch (parent.kind) {
                    .task => .flags,
                    .read_task => .read_flags,
                    else => return error.ExpectedTask,
                };
                return .{ .kind = kind, .code = try p.fmt("{s}.child(\"{s}\")", .{ parent.code, id }) };
            },
            else => return error.UnsupportedLocation,
        }
    }

    fn member(p: *Pass, n: Node) !Member {
        if (p.t.nodeTag(n) != .field_access) return error.ExpectedField;
        const base, const field = p.t.nodeData(n).node_and_token;
        const parent = try p.location(base);
        const id = p.t.tokenSlice(field);
        const kind: Kind = switch (parent.kind) {
            .task, .read_task => if (eq(id, "done") or eq(id, "points"))
                .scalar
            else if (eq(id, "title") or eq(id, "note"))
                .text
            else
                return error.UnsupportedField,
            .flags, .read_flags => if (eq(id, "urgent")) .scalar else return error.UnsupportedField,
            else => return error.UnsupportedField,
        };
        return .{ .base = parent, .name = id, .kind = kind };
    }

    fn call(p: *Pass, n: Node, statement: bool) anyerror!Text {
        const t = p.t;
        var buf: [1]Node = undefined;
        const c = t.fullCall(&buf, n).?.ast;
        if (t.nodeTag(c.fn_expr) != .identifier) return error.OpaqueCall;
        const callee = p.decls.get(t.getNodeSource(c.fn_expr)) orelse return error.OpaqueCall;
        if (callee.entry) return error.PublicHelper;
        if (c.params.len != callee.args.len or statement != eq(callee.result, "void"))
            return error.InvalidCall;
        var out = Writer.Allocating.init(p.a);
        try out.writer.print("{s}(", .{callee.name});
        for (c.params, callee.args, 0..) |arg, param, i| {
            const actual = try p.expr(arg);
            if (i != 0) try out.writer.writeAll(", ");
            try out.writer.writeAll(actual.code);
            if (param.kind != actual.kind) {
                if ((param.kind == .read_task and actual.kind == .task) or
                    (param.kind == .read_flags and actual.kind == .flags))
                    try out.writer.writeAll(".asConst()")
                else
                    return error.IncompatibleArgument;
            }
        }
        try out.writer.writeByte(')');
        return out.written();
    }

    fn expr(p: *Pass, n: Node) anyerror!Expr {
        const t = p.t;
        const data = t.nodeData(n);
        switch (t.nodeTag(n)) {
            .identifier => {
                const id = t.getNodeSource(n);
                if (eq(id, "true") or eq(id, "false")) return .{ .code = id };
                if (p.lookup(id) == .draft) return error.ExpectedDraftAddress;
                return p.location(n);
            },
            .address_of => switch (t.nodeTag(data.node)) {
                .identifier => if (p.lookup(t.getNodeSource(data.node)) == .draft)
                    return p.location(data.node)
                else
                    return error.UnsupportedAddress,
                .field_access, .array_access => return p.location(data.node),
                else => return error.UnsupportedAddress,
            },
            .field_access => {
                const base, const field = data.node_and_token;
                if (eq(t.tokenSlice(field), "len")) {
                    const text = try p.expr(base);
                    if (text.kind != .text) return error.ExpectedText;
                    return .{ .code = try p.fmt("{s}.len", .{text.code}) };
                }
                const m = try p.member(n);
                return .{ .kind = m.kind, .code = try p.fmt("{s}.get(\"{s}\")", .{ m.base.code, m.name }) };
            },
            .string_literal => return .{ .kind = .text, .code = t.getNodeSource(n) },
            .number_literal => return .{ .code = t.getNodeSource(n) },
            .bool_not => return .{ .code = try p.fmt("(!{s})", .{try p.scalar(data.node)}) },
            .grouped_expression => return p.expr(data.node_and_token[0]),
            .bool_and, .bool_or, .add_sat, .sub_sat, .bit_and, .equal_equal, .bang_equal => {
                const x, const y = data.node_and_node;
                return .{ .code = try p.fmt("({s} {s} {s})", .{ try p.scalar(x), t.tokenSlice(t.nodeMainToken(n)), try p.scalar(y) }) };
            },
            .@"if" => {
                const cond = t.fullIf(n).?;
                if (cond.payload_token != null or cond.error_token != null) return error.UnsupportedCondition;
                const yes = try p.expr(cond.ast.then_expr);
                const no = try p.expr(cond.ast.else_expr.unwrap() orelse return error.ExpectedElse);
                if (yes.kind != no.kind) return error.IncompatibleChoice;
                return .{ .kind = yes.kind, .code = try p.fmt("(if ({s}) {s} else {s})", .{ try p.scalar(cond.ast.cond_expr), yes.code, no.code }) };
            },
            .call_one, .call, .call_comma, .call_one_comma => return .{ .code = try p.call(n, false) },
            else => return error.UnsupportedExpression,
        }
    }

    fn loop(p: *Pass, n: Node, w: *Writer, result: Text) anyerror!void {
        const t = p.t;
        const f = t.fullFor(n).?;
        if (f.inline_token != null or f.label_token != null or f.ast.inputs.len != 1 or f.ast.else_expr != .none or
            t.tokenTag(f.payload_token) != .asterisk or t.tokenTag(f.payload_token + 2) != .pipe)
            return error.UnsupportedLoop;
        const span = try p.location(f.ast.inputs[0]);
        if (span.kind != .slice) return error.ExpectedSlice;
        const item = try p.name(f.payload_token + 1);
        const idx = try p.fmt("__h_i{d}", .{f.ast.for_token});
        try w.print("for (0..{s}.rows.len) |{s}| {{\nconst {s} = {s}.at({s});\n", .{ span.code, idx, item, span.code, idx });
        try p.bind(item, .task);
        defer _ = p.locals.pop();
        try p.block(f.ast.then_expr, w, result);
        try w.writeAll("}\n");
    }

    fn block(p: *Pass, node: Node, w: *Writer, result: Text) anyerror!void {
        const t = p.t;
        const start = p.locals.items.len;
        defer p.locals.shrinkRetainingCapacity(start);
        var buf: [2]Node = undefined;
        const stmts = t.blockStatements(&buf, node) orelse return error.ExpectedBlock;
        for (stmts) |s| switch (t.nodeTag(s)) {
            .simple_var_decl => {
                const v = t.fullVarDecl(s).?;
                const token = v.ast.mut_token;
                if (v.ast.type_node != .none or v.comptime_token != null) return error.UnsupportedLocal;
                const id = try p.name(token + 1);
                const rhs = v.ast.init_node.unwrap() orelse return error.ExpectedInitializer;
                if (t.tokenTag(token) == .keyword_var) {
                    if (t.nodeTag(rhs) != .array_access) return error.UnsupportedLocal;
                    const source = try p.location(rhs);
                    try p.bind(id, .draft);
                    try w.print("var {s} = {s}.copy();\n", .{ id, source.code });
                } else {
                    const value = try p.expr(rhs);
                    try p.bind(id, value.kind);
                    try w.print("const {s} = {s};\n", .{ id, value.code });
                }
            },
            .assign => {
                if (!eq(result, "void")) return error.WriteInView;
                const to, const from = t.nodeData(s).node_and_node;
                const m = try p.member(to);
                if (m.base.kind == .read_task or m.base.kind == .read_flags) return error.ReadOnly;
                const value = try p.expr(from);
                if (m.kind != value.kind) return error.IncompatibleAssignment;
                try w.print("{s}.set(\"{s}\", {s});\n", .{ m.base.code, m.name, value.code });
            },
            .call_one, .call, .call_comma, .call_one_comma => {
                if (!eq(result, "void")) return error.WriteInView;
                try w.print("{s};\n", .{try p.call(s, true)});
            },
            .for_simple, .@"for" => try p.loop(s, w, result),
            .@"return" => {
                if (eq(result, "void")) return error.UnsupportedReturn;
                try w.print("return {s};\n", .{try p.scalar(t.nodeData(s).opt_node.unwrap() orelse return error.UnsupportedReturn)});
            },
            else => return error.UnsupportedStatement,
        };
    }

    fn function(p: *Pass, f: Decl, w: *Writer) !void {
        p.locals.clearRetainingCapacity();
        if (f.entry) try w.writeAll("pub ");
        try w.print("fn {s}(", .{f.name});
        if (f.entry) try w.writeAll("ctx: *d.Context");
        for (f.args, 0..) |arg, i| {
            try p.bind(arg.name, arg.kind);
            if (f.entry or i != 0) try w.writeAll(", ");
            if (arg.kind == .scalar or arg.kind == .text) {
                try w.print("{s}: {s}", .{ arg.name, arg.ty });
            } else if (f.entry) {
                try w.print("__h_{s}: {s}", .{ arg.name, arg.ty });
            } else if (arg.kind == .slice) {
                try w.print("{s}: rt.Span", .{arg.name});
            } else {
                try w.print("{s}: rt.Ref({s})", .{ arg.name, arg.ty });
            }
        }
        try w.print(") {s} {{\n", .{f.result});
        if (f.entry) {
            var has_reference = false;
            for (f.args) |arg| {
                if (arg.kind == .scalar or arg.kind == .text) continue;
                has_reference = true;
                const constructor = if (arg.kind == .slice) "rt.Span.init" else "rt.borrow";
                try w.print("const {s} = {s}(ctx, __h_{s});\n", .{ arg.name, constructor, arg.name });
            }
            if (!has_reference) try w.writeAll("_ = ctx;\n");
        }
        try p.block(f.body, w, f.result);
        try w.writeAll("}\n");
    }
};

const prelude = "const d = @import(\"domain\");\nconst Task = d.Task;\n";

pub fn lower(a: Allocator, source: [:0]const u8) !Text {
    var t = try Ast.parse(a, source, .{});
    defer t.deinit(a);
    if (t.errors.len != 0) return error.Syntax;
    const decls = t.rootDecls();
    if (decls.len < 3 or !eq(t.getNodeSource(decls[0]), "const d = @import(\"domain\")") or
        !eq(t.getNodeSource(decls[1]), "const Task = d.Task")) return error.ExpectedPrelude;
    var pass = Pass{ .a = a, .t = t };
    var out = Writer.Allocating.init(a);
    try out.writer.writeAll(prelude ++ "const rt = @import(\"runtime\");\n");
    for (decls[2..]) |decl| try pass.collect(decl);
    for (decls[2..]) |decl| try pass.function(pass.decls.get(try pass.name(t.nodeMainToken(decl) + 1)).?, &out.writer);
    var emitted = try Ast.parse(a, try a.dupeSentinel(u8, out.written(), 0), .{});
    defer emitted.deinit(a);
    if (emitted.errors.len != 0) return error.InvalidOutput;
    return emitted.renderAlloc(a);
}

test "a helper after its caller keeps one body across two same-typed paths" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const source = prelude ++
        \\pub fn update(item: *Task) void {
        \\    modify(&item.backup);
        \\    modify(&item.flags);
        \\}
        \\fn modify(value: *d.Flags) void {
        \\    value.urgent = !value.urgent;
        \\}
    ;
    const output = try lower(arena.allocator(), source);
    try std.testing.expectEqual(1, std.mem.count(u8, output, "fn modify(value: rt.Ref(*d.Flags))"));
    try std.testing.expectEqual(1, std.mem.count(u8, output, "rt.borrow("));
    try std.testing.expectEqual(2, std.mem.count(u8, output, "modify(item.child("));
    try std.testing.expectEqual(1, std.mem.count(u8, output, "value.get(\"urgent\")"));
}

test "reject view mutations, lost identity, unsupported calls and ill-typed aliases before Zig analysis" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const writer = prelude ++ "fn act(t: *Task) void { t.done = true; }\n";
    try std.testing.expectError(error.WriteInView, lower(a, writer ++ "pub fn view(t: *Task) bool { t.done = true; return t.done; }"));
    try std.testing.expectError(error.WriteInView, lower(a, writer ++ "fn view(t: *Task) bool { act(t); return t.done; }"));
    try std.testing.expectError(error.ReadOnly, lower(a, writer ++ "fn bad(t: *const Task) void { t.flags.urgent = true; }"));
    try std.testing.expectError(error.IncompatibleArgument, lower(a, writer ++ "fn bad(t: *const Task) void { act(t); }"));
    try std.testing.expectError(error.UnsupportedField, lower(a, writer ++ "fn bad(t: *Task) void { const copy = t.flags; copy.urgent = true; }"));
    try std.testing.expectError(error.OpaqueCall, lower(a, writer ++ "fn bad(t: *Task) void { d.keep(&t.flags); }"));
    try std.testing.expectError(error.PointerReturn, lower(a, writer ++ "fn bad(t: *Task) *d.Flags { return &t.flags; }"));
    try std.testing.expectError(error.PublicHelper, lower(a, prelude ++ "pub fn enter(t: *Task) void { t.done = true; } fn bad(t: *Task) void { enter(t); }"));
}

test "a text binding reads each selected slice only once and a local captures its old value" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const source = prelude ++
        \\pub fn update(item: *Task, value: []const u8) void {
        \\    const old = item.note;
        \\    replace(item, value);
        \\    item.title = old;
        \\}
        \\fn replace(item: *Task, value: []const u8) void {
        \\    item.note = value;
        \\}
        \\pub fn size(item: *const Task, first: bool) usize {
        \\    return if (first) item.title.len else item.note.len;
        \\}
    ;
    const output = try lower(arena.allocator(), source);
    for ([_]Text{
        "const old = item.get(\"note\");",
        "item.set(\"title\", old);",
        "item.set(\"note\", value);",
        "item.get(\"title\").len",
        "item.get(\"note\").len",
    }) |pattern| try std.testing.expectEqual(1, std.mem.count(u8, output, pattern));
    try std.testing.expectEqual(3, std.mem.count(u8, output, ".get("));
}

test "reject mutable bytes, escaping slices and pointer access" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectError(error.UnsupportedType, lower(a, prelude ++ "fn bad(t: *Task, s: []u8) void { t.title = s; }"));
    try std.testing.expectError(error.PointerReturn, lower(a, prelude ++ "fn bad(t: *Task) []const u8 { return t.title; }"));
    try std.testing.expectError(error.ExpectedField, lower(a, prelude ++ "fn bad(t: *Task) void { t.note[0] = 0; }"));
    try std.testing.expectError(error.UnsupportedChild, lower(a, prelude ++ "fn bad(t: *Task) void { const addr = t.note.ptr; }"));
    try std.testing.expectError(error.IncompatibleAssignment, lower(a, prelude ++ "fn bad(t: *Task) void { t.note = t.points; }"));
}
