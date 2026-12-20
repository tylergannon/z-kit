//! Instrument field loads and stores in a closed subset of ordinary Zig.
//! Borrowing a field or indexing a slice to take an address does no lookup.
//! Parameter types and aliases are unchanged. All calls must stay in-module.
const std = @import("std");
const Ast = std.zig.Ast;
const Node = Ast.Node.Index;
const Text = []const u8;
const Allocator = std.mem.Allocator;
const header = "const d = @import(\"domain\");\nconst Task = d.Task;\n";

fn eq(x: Text, y: Text) bool {
    return std.mem.eql(u8, x, y);
}

fn scalar(ty: Text) bool {
    return eq(ty, "u32") or eq(ty, "bool") or eq(ty, "u8") or eq(ty, "usize");
}

fn name(t: Ast, tok: Ast.TokenIndex) !Text {
    const id = t.tokenSlice(tok);
    if (t.tokenTag(tok) != .identifier or id[0] == '@' or eq(id, "_") or eq(id, "ctx") or
        eq(id, "rt") or eq(id, "d") or eq(id, "Task")) return error.ReservedName;
    return id;
}

const Emitter = struct {
    t: Ast,
    a: Allocator,
    w: *std.Io.Writer,
    results: std.StringHashMapUnmanaged(Text) = .empty,
    locals: std.StringArrayHashMapUnmanaged(void) = .empty,
    reader: bool = false,
    used_ctx: bool = false,

    fn collect(self: *Emitter, n: Node) !void {
        const t = self.t;
        if (t.nodeTag(n) != .fn_decl) return error.ExpectedFunction;
        var buf: [1]Node = undefined;
        const f = t.fullFnProto(&buf, n).?;
        if (f.extern_export_inline_token != null or f.ast.align_expr != .none or f.ast.addrspace_expr != .none or
            f.ast.section_expr != .none or f.ast.callconv_expr != .none) return error.UnsupportedSignature;
        const id = try name(t, f.name_token orelse return error.UnsupportedSignature);
        const ret = t.getNodeSource(f.ast.return_type.unwrap() orelse return error.UnsupportedSignature);
        if (!eq(ret, "void") and !scalar(ret)) return error.UnsupportedResult;
        if (self.results.contains(id)) return error.DuplicateName;
        try self.results.put(self.a, id, ret);
    }

    fn bind(self: *Emitter, id: Text) !void {
        if (self.results.contains(id) or self.locals.contains(id)) return error.DuplicateName;
        try self.locals.put(self.a, id, {});
    }

    fn function(self: *Emitter, n: Node) !void {
        const t = self.t;
        var buf: [1]Node = undefined;
        const f = t.fullFnProto(&buf, n).?;
        const id = t.tokenSlice(f.name_token.?);
        const result = self.results.get(id).?;
        self.locals.clearRetainingCapacity();
        self.reader = !eq(result, "void");
        self.used_ctx = false;
        if (f.visib_token != null) try self.w.writeAll("pub ");
        try self.w.print("fn {s}(ctx: *d.Context", .{id});
        var params = f.iterate(&t);
        while (params.next()) |p| {
            if (p.comptime_noalias != null or p.anytype_ellipsis3 != null) return error.UnsupportedSignature;
            const arg = try name(t, p.name_token orelse return error.UnsupportedSignature);
            const ty = t.getNodeSource(p.type_expr orelse return error.UnsupportedSignature);
            if (!scalar(ty) and !eq(ty, "[]const u8") and !eq(ty, "*Task") and !eq(ty, "*const Task") and !eq(ty, "[]Task") and
                !eq(ty, "[]const Task") and !eq(ty, "*d.Flags") and !eq(ty, "*const d.Flags")) return error.UnsupportedParameter;
            try self.bind(arg);
            try self.w.print(", {s}: {s}", .{ arg, ty });
        }
        try self.w.print(") {s} {{\n", .{result});
        var body = std.Io.Writer.Allocating.init(self.a);
        {
            const out = self.w;
            self.w = &body.writer;
            defer self.w = out;
            try self.statements(t.nodeData(n).node_and_node[1]);
        }
        // A helper using only plain arguments has no instrumentation.
        if (!self.used_ctx) try self.w.writeAll("_ = ctx;\n");
        try self.w.writeAll(body.written());
        try self.w.writeAll("}\n");
    }

    fn statements(self: *Emitter, block: Node) anyerror!void {
        const t = self.t;
        const w = self.w;
        var buf: [2]Node = undefined;
        for (t.blockStatements(&buf, block) orelse return error.ExpectedBlock) |n| {
            switch (t.nodeTag(n)) {
                .assign => {
                    if (self.reader) return error.WriteInView;
                    const lhs, const rhs = t.nodeData(n).node_and_node;
                    self.used_ctx = true;
                    try w.writeAll("rt.set(ctx, &");
                    try self.leaf(lhs);
                    try w.writeAll(", ");
                    try self.expr(rhs);
                    try w.writeAll(")");
                },
                .simple_var_decl => {
                    const v = t.fullVarDecl(n).?;
                    const tok = v.ast.mut_token;
                    if (v.comptime_token != null or v.ast.type_node != .none) return error.UnsupportedLocal;
                    const init = v.ast.init_node.unwrap() orelse return error.UnsupportedLocal;
                    if (t.tokenTag(tok) == .keyword_var and t.nodeTag(init) != .array_access) return error.UnsupportedLocal;
                    const id = try name(t, tok + 1);
                    try w.print("{s} {s} = ", .{ t.tokenSlice(tok), id });
                    try self.expr(init);
                    try self.bind(id);
                },
                .for_simple => {
                    const loop = t.fullFor(n).?;
                    const tok = loop.payload_token;
                    if (loop.inline_token != null or loop.label_token != null or t.tokenTag(tok) != .asterisk or
                        t.tokenTag(tok + 2) != .pipe) return error.UnsupportedLoop;
                    const id = try name(t, tok + 1);
                    try w.writeAll("for (");
                    try self.expr(loop.ast.inputs[0]);
                    try w.print(") |*{s}| {{\n", .{id});
                    const outer = self.locals.count();
                    defer self.locals.shrinkRetainingCapacity(outer);
                    try self.bind(id);
                    try self.statements(loop.ast.then_expr);
                    try w.writeAll("}\n");
                    continue;
                },
                .@"return" => {
                    try w.writeAll("return ");
                    try self.expr(t.nodeData(n).opt_node.unwrap() orelse return error.ExpectedValue);
                },
                .call, .call_comma, .call_one, .call_one_comma => try self.expr(n),
                else => return error.UnsupportedStatement,
            }
            try w.writeAll(";\n");
        }
    }

    // Only names, nested Flags and indexed tasks can be lvalue bases.
    // Recursing into the index as a value preserves any reads there.
    fn place(self: *Emitter, n: Node) anyerror!void {
        const t = self.t;
        const w = self.w;
        switch (t.nodeTag(n)) {
            .identifier => {
                const id = t.getNodeSource(n);
                if (!self.locals.contains(id)) return error.UnknownLocation;
                try w.writeAll(id);
            },
            .array_access => {
                const base, const index = t.nodeData(n).node_and_node;
                try self.place(base);
                try w.writeAll("[");
                try self.expr(index);
                try w.writeAll("]");
            },
            .field_access => {
                const base, const tok = t.nodeData(n).node_and_token;
                const key = t.tokenSlice(tok);
                if (!eq(key, "flags") and !eq(key, "backup")) return error.UnsupportedBorrow;
                try self.place(base);
                try w.print(".{s}", .{key});
            },
            else => return error.UnsupportedLocation,
        }
    }

    fn leaf(self: *Emitter, n: Node) !void {
        if (self.t.nodeTag(n) != .field_access) return error.ExpectedScalarField;
        const base, const tok = self.t.nodeData(n).node_and_token;
        const key = self.t.tokenSlice(tok);
        if (!eq(key, "done") and !eq(key, "points") and !eq(key, "urgent") and
            !eq(key, "title") and !eq(key, "note")) return error.ExpectedScalarField;
        try self.place(base);
        try self.w.print(".{s}", .{key});
    }

    fn expr(self: *Emitter, n: Node) anyerror!void {
        const t = self.t;
        const w = self.w;
        const data = t.nodeData(n);
        switch (t.nodeTag(n)) {
            .array_access => {
                self.used_ctx = true;
                try w.writeAll("rt.copyTask(ctx, &");
                try self.place(n);
                try w.writeAll(")");
            },
            .field_access => {
                const base, const token = data.node_and_token;
                if (eq(t.tokenSlice(token), "len")) {
                    try self.expr(base);
                    return w.writeAll(".len");
                }
                self.used_ctx = true;
                try w.writeAll("rt.get(ctx, &");
                try self.leaf(n);
                try w.writeAll(")");
            },
            .address_of => {
                try w.writeAll("&");
                try self.place(data.node);
            },
            .identifier => {
                const id = t.getNodeSource(n);
                if (!self.locals.contains(id) and !eq(id, "true") and !eq(id, "false")) return error.UnknownIdentifier;
                try w.writeAll(id);
            },
            .number_literal, .string_literal => try w.writeAll(t.getNodeSource(n)),
            .bool_not => {
                try w.writeAll("!");
                try self.expr(data.node);
            },
            .grouped_expression => try self.expr(data.node_and_token[0]),
            .bool_and, .bool_or, .add_sat, .sub_sat, .equal_equal, .bang_equal, .bit_and => {
                const left, const right = data.node_and_node;
                try w.writeAll("(");
                try self.expr(left);
                try w.print(" {s} ", .{t.tokenSlice(t.nodeMainToken(n))});
                try self.expr(right);
                try w.writeAll(")");
            },
            .@"if" => {
                const f = t.fullIf(n).?;
                if (f.payload_token != null or f.error_token != null) return error.UnsupportedIf;
                try w.writeAll("(if (");
                try self.expr(f.ast.cond_expr);
                try w.writeAll(") ");
                try self.expr(f.ast.then_expr);
                try w.writeAll(" else ");
                try self.expr(f.ast.else_expr.unwrap() orelse return error.UnsupportedIf);
                try w.writeAll(")");
            },
            .call, .call_comma, .call_one, .call_one_comma => {
                var buf: [1]Node = undefined;
                const call = t.fullCall(&buf, n).?.ast;
                if (t.nodeTag(call.fn_expr) != .identifier) return error.OpaqueCall;
                const id = t.getNodeSource(call.fn_expr);
                const result = self.results.get(id) orelse return error.OpaqueCall;
                if (self.reader and eq(result, "void")) return error.WriteInView;
                self.used_ctx = true;
                try w.print("{s}(ctx", .{id});
                for (call.params) |arg| {
                    try w.writeAll(", ");
                    try self.expr(arg);
                }
                try w.writeAll(")");
            },
            else => return error.UnsupportedExpression,
        }
    }
};

pub fn lower(a: Allocator, source: [:0]const u8) !Text {
    var t = try Ast.parse(a, source, .{});
    defer t.deinit(a);
    if (t.errors.len != 0) return error.Syntax;
    const decls = t.rootDecls();
    if (decls.len < 3 or !eq(t.getNodeSource(decls[0]), "const d = @import(\"domain\")") or
        !eq(t.getNodeSource(decls[1]), "const Task = d.Task")) return error.ExpectedDomain;
    var out = std.Io.Writer.Allocating.init(a);
    try out.writer.writeAll(header ++ "const rt = @import(\"runtime\");\n");
    var e: Emitter = .{ .a = a, .t = t, .w = &out.writer };
    for (decls[2..]) |n| try e.collect(n);
    for (decls[2..]) |n| try e.function(n);
    var generated = try Ast.parse(a, try a.dupeSentinel(u8, out.written(), 0), .{});
    defer generated.deinit(a);
    if (generated.errors.len != 0) return error.InvalidOutput;
    var formatted = std.Io.Writer.Allocating.init(a);
    try generated.render(a, &formatted.writer, .{});
    return formatted.written();
}

test "instrument the scalar access, preserve pointer aliases and plain helper calls" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const source = header ++
        \\pub fn adjust(items: []Task, slot: usize, value: u32) void {
        \\    const other = &items[slot];
        \\    const x = &other.backup;
        \\    change(x, other.points, value);
        \\}
        \\fn change(f: *d.Flags, before: u32, after: u32) void {
        \\    f.urgent = differs(before, after);
        \\}
        \\fn differs(a: u32, b: u32) bool {
        \\    return a != b;
        \\}
    ;
    const result = try lower(arena.allocator(), source);
    try std.testing.expect(std.mem.find(u8, result, "const x = &other.backup;") != null);
    try std.testing.expect(std.mem.find(u8, result, "change(ctx, x, rt.get(ctx, &other.points), value);") != null);
    try std.testing.expect(std.mem.find(u8, result, "rt.set(ctx, &f.urgent, differs(ctx, before, after));") != null);
    try std.testing.expectEqual(1, std.mem.count(u8, result, "rt.get("));
    try std.testing.expectEqual(1, std.mem.count(u8, result, "rt.set("));
}

test "reject unchecked operations, including writes through view helpers" {
    const begin = header ++ "fn hidden(item: *Task) void { ";
    const cases = [_]struct { [:0]const u8, anyerror }{
        .{ begin ++ "item.* = item.*; }", error.ExpectedScalarField },
        .{ begin ++ "item.flags = item.backup; }", error.ExpectedScalarField },
        .{ begin ++ "if (true) item.done = true; }", error.UnsupportedStatement },
        .{ begin ++ "const x = item; external(x); }", error.OpaqueCall },
        .{ begin ++ "item.done = if (false) d.testIt(item) else false; }", error.OpaqueCall },
        .{ begin ++ "const ptr = @intFromPtr(item); }", error.UnsupportedExpression },
        .{ begin ++ "const ctx = item; ctx.done = true; }", error.ReservedName },
        .{ begin ++ "item.done = true; } fn view(row: *Task) bool { hidden(row); return row.done; }", error.WriteInView },
        .{ header ++ "fn escape(x: *Task) *Task { return x; }", error.UnsupportedResult },
        .{ header ++ "fn copy(rows: []Task) void { for (rows) |row| { const x = row.done; } }", error.UnsupportedLoop },
    };
    for (cases) |case| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        try std.testing.expectError(case[1], lower(arena.allocator(), case[0]));
    }
}

test "text lengths read the slice once, and a saved slice stays local" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const source = header ++
        \\pub fn record(row: *Task, replacement: []const u8) void {
        \\    const saved = row.note;
        \\    row.note = replacement;
        \\    row.title = saved;
        \\}
        \\fn chars(row: *const Task) usize {
        \\    return row.note.len;
        \\}
    ;
    const out = try lower(arena.allocator(), source);
    try std.testing.expectEqual(2, std.mem.count(u8, out, "rt.get(ctx, &row.note)"));
    try std.testing.expect(std.mem.find(u8, out, "return rt.get(ctx, &row.note).len;") != null);
    try std.testing.expect(std.mem.find(u8, out, "rt.set(ctx, &row.title, saved);") != null);
}

test "reject text escapes, mutable bytes and taking the address of a slice field" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const begin = header ++ "fn edit(row: *Task) void { ";
    try std.testing.expectError(error.UnsupportedResult, lower(a, header ++ "fn leak(row: *Task) []const u8 { return row.note; }"));
    try std.testing.expectError(error.UnsupportedParameter, lower(a, header ++ "fn change(buf: []u8) void { buf[0] = 1; }"));
    try std.testing.expectError(error.ExpectedScalarField, lower(a, begin ++ "row.note[0] = 1; }"));
    try std.testing.expectError(error.UnsupportedExpression, lower(a, begin ++ "const raw = @constCast(row.title); }"));
    try std.testing.expectError(error.UnsupportedBorrow, lower(a, begin ++ "const ptr = &row.title; }"));
}
