//! Recognize a sum by syntax, then emit one instrumented row evaluator.
//! Failed recognition discards the entire rewrite, including helper bodies.
const std = @import("std");
const Ast = std.zig.Ast;
const Node = Ast.Node.Index;
const Text = []const u8;
const Allocator = std.mem.Allocator;

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 3) return error.Usage;
    const cwd = std.Io.Dir.cwd();
    const src = try cwd.readFileAllocOptions(init.io, args[1], a, .limited(1024 * 1024), .of(u8), 0);
    const output = try lower(a, src);
    try cwd.writeFile(init.io, .{ .sub_path = args[2], .data = output });
}

fn eq(a: Text, b: Text) bool {
    return std.mem.eql(u8, a, b);
}

const Function = struct {
    decl: Node,
    public: bool,
    edit: bool,
};

const Emitter = struct {
    t: Ast,
    a: Allocator,
    w: *std.Io.Writer,
    functions: std.StringArrayHashMapUnmanaged(Function) = .empty,
    structs: std.StringHashMapUnmanaged(void) = .empty,
    reducer: Text = "",
    rows: Text = "",
    row_type: Text = "",
    sum: Text = "",
    mode: enum { reduce, read, edit } = .reduce,
    uses_context: bool = false,
    adds: usize = 0,
    unit: bool = true,
    // Struct values passed into a pure reader are borrowed for the duration of
    // the call so a short-circuited field access doesn't subscribe the copy.
    borrowed: std.StringHashMapUnmanaged(void) = .empty,

    fn index(self: *Emitter) !void {
        const t = self.t;
        for (t.rootDecls()) |n| {
            if (t.fullVarDecl(n)) |v| {
                const id = t.tokenSlice(v.ast.mut_token + 1);
                var members: [2]Node = undefined;
                const c = t.fullContainerDecl(&members, v.ast.init_node.unwrap() orelse return error.ExpectedType) orelse return error.ExpectedType;
                if (v.visib_token == null or t.tokenTag(c.ast.main_token) != .keyword_struct) return error.ExpectedPublicStruct;
                try self.structs.put(self.a, id, {});
                try self.w.print("const {s} = __plain.{s};\n", .{ id, id });
                continue;
            }
            var buf: [1]Node = undefined;
            if (t.nodeTag(n) != .fn_decl) return error.ExpectedFunction;
            const f = t.fullFnProto(&buf, n).?;
            const id = t.tokenSlice(f.name_token.?);
            const ret = t.getNodeSource(f.ast.return_type.unwrap() orelse return error.ExpectedResult);
            const edit = eq(ret, "void");
            const public = f.visib_token != null;
            try self.functions.put(self.a, id, .{ .decl = n, .public = public, .edit = edit });
            if (!public or edit) continue;
            if (!eq(ret, "usize") or f.ast.params.len != 1 or self.reducer.len != 0) return error.ExpectedOneReduction;
            var params = f.iterate(&t);
            const p = params.next().?;
            const ty = t.fullPtrType(p.type_expr.?) orelse return error.ExpectedSlice;
            if (ty.size != .slice or ty.const_token == null) return error.ExpectedSlice;
            self.reducer = id;
            self.rows = t.tokenSlice(p.name_token.?);
            self.row_type = t.getNodeSource(ty.ast.child_type);
        }
        if (!self.structs.contains(self.row_type)) return error.ExpectedRowStruct;
    }

    // Pointer fields can lead outside the current row even if a reader never
    // mentions the collection. Admit only self-contained values and borrowed
    // immutable byte strings. Unrecognized layouts use the original reduction.
    fn checkTypes(self: *Emitter) !void {
        const t = self.t;
        for (t.tokens.items(.tag), 0..) |tag, i| {
            if (tag == .identifier and t.tokenSlice(@intCast(i))[0] == '@') return error.Unsupported;
        }
        for (t.rootDecls()) |n| {
            const v = t.fullVarDecl(n) orelse continue;
            var buf: [2]Node = undefined;
            const c = t.fullContainerDecl(&buf, v.ast.init_node.unwrap().?).?;
            if (c.layout_token != null) return error.Unsupported;
            for (c.ast.members) |member| {
                const f = t.fullContainerField(member) orelse return error.Unsupported;
                const ty = f.ast.type_expr.unwrap() orelse return error.Unsupported;
                if (f.comptime_token != null) return error.Unsupported;
                if (t.fullPtrType(ty)) |ptr| {
                    if (ptr.size == .slice and ptr.const_token != null and eq(t.getNodeSource(ptr.ast.child_type), "u8")) continue;
                    return error.Unsupported;
                }
                if (t.nodeTag(ty) != .identifier) return error.Unsupported;
                const name = t.getNodeSource(ty);
                if (self.structs.contains(name) or eq(name, "bool") or eq(name, "usize") or eq(name, "isize")) continue;
                if (name.len < 2 or (name[0] != 'u' and name[0] != 'i')) return error.Unsupported;
                for (name[1..]) |ch| if (!std.ascii.isDigit(ch)) return error.Unsupported;
            }
        }
    }

    // A single ordered reference to the collection (the loop input), and
    // no access to the running total except a + assignment. All other uses
    // of either identifier are refused in checkName, including address-taking.
    fn reduction(self: *Emitter) !void {
        try self.checkTypes();
        const t = self.t;
        const decl = self.functions.get(self.reducer).?.decl;
        const body = t.nodeData(decl).node_and_node[1];
        var buf: [2]Node = undefined;
        const parts = t.blockStatements(&buf, body) orelse return error.Unsupported;
        if (parts.len != 3 or t.nodeTag(parts[2]) != .@"return") return error.Unsupported;
        const acc = t.fullVarDecl(parts[0]) orelse return error.Unsupported;
        self.sum = t.tokenSlice(acc.ast.mut_token + 1);
        if (!eq(t.getNodeSource(acc.ast.init_node.unwrap() orelse return error.Unsupported), "0") or
            !eq(t.getNodeSource(acc.ast.type_node.unwrap() orelse return error.Unsupported), "usize") or
            !eq(t.getNodeSource(t.nodeData(parts[2]).opt_node.unwrap() orelse return error.Unsupported), self.sum))
            return error.Unsupported;
        const loop = t.fullFor(parts[1]) orelse return error.Unsupported;
        if (loop.ast.inputs.len != 1 or loop.ast.else_expr != .none or loop.label_token != null or
            !eq(t.getNodeSource(loop.ast.inputs[0]), self.rows)) return error.Unsupported;
        const by_ref = t.tokenTag(loop.payload_token) == .asterisk;
        const capture = loop.payload_token + @as(u32, @intFromBool(by_ref));
        if (t.tokenTag(capture + 1) != .pipe) return error.Unsupported;
        const row = t.tokenSlice(capture);
        if (!by_ref) try self.borrowed.put(self.a, row, {});
        self.mode = .reduce;
        try self.w.print("const __Trace = __rt.Reads({s});\n", .{self.row_type});
        try self.w.print("fn __eval(__ctx: *__Trace, {s}: *const {s}) usize {{\nvar {s}: usize = 0;\n", .{ row, self.row_type, self.sum });
        try self.statement(loop.ast.then_expr);
        if (!self.uses_context) try self.w.writeAll("_ = __ctx;\n");
        if (self.adds == 0) return error.Unsupported;
        try self.w.print("return {s};\n}}\n", .{self.sum});
        try self.w.print("pub const incremental = true;\npub const Plan = __rt.Incremental({s}, {s}, __eval);\n", .{ self.row_type, if (self.unit and self.adds == 1) "u1" else "usize" });
        for (self.functions.keys(), self.functions.values()) |name, func| {
            if (!eq(name, self.reducer)) try self.function(name, func, false);
        }
    }

    fn fallback(self: *Emitter) !void {
        try self.w.print("pub const incremental = false;\npub const Plan = __rt.Scan({s}, __plain.{s});\n", .{ self.row_type, self.reducer });
        for (self.functions.keys(), self.functions.values()) |name, func| {
            if (func.edit and func.public) try self.function(name, func, true);
        }
    }

    fn function(self: *Emitter, name: Text, func: Function, scan: bool) !void {
        const t = self.t;
        const w = self.w;
        var buf: [1]Node = undefined;
        const f = t.fullFnProto(&buf, func.decl).?;
        self.mode = if (func.edit) .edit else .read;
        self.uses_context = false;
        self.borrowed.clearRetainingCapacity();
        if (func.public) try w.writeAll("pub ");
        try w.print("fn {s}(__ctx: {s}", .{ name, if (func.edit) "*Plan" else "?*__Trace" });
        var params = f.iterate(&t);
        while (params.next()) |p| {
            const id = t.tokenSlice(p.name_token orelse return error.MissingName);
            const ty = t.getNodeSource(p.type_expr orelse return error.MissingType);
            const borrow = !func.edit and self.structs.contains(ty);
            if (borrow) try self.borrowed.put(self.a, id, {});
            try w.print(", {s}: {s}{s}", .{ id, if (borrow) "*const " else "", ty });
        }
        try w.print(") {s} {{\n", .{t.getNodeSource(f.ast.return_type.unwrap().?)});
        if (scan) {
            try w.print("_ = __ctx; __plain.{s}(", .{name});
            params = f.iterate(&t);
            while (params.next()) |p| try w.print("{s},", .{t.tokenSlice(p.name_token.?)});
            try w.writeAll(");\n");
        } else {
            try self.block(t.nodeData(func.decl).node_and_node[1]);
            if (!self.uses_context) try w.writeAll("_ = __ctx;\n");
        }
        try w.writeAll("}\n");
    }

    fn block(self: *Emitter, n: Node) anyerror!void {
        var buf: [2]Node = undefined;
        for (self.t.blockStatements(&buf, n) orelse return error.Unsupported) |s| try self.statement(s);
    }

    fn statement(self: *Emitter, n: Node) anyerror!void {
        const t = self.t;
        const w = self.w;
        const data = t.nodeData(n);
        switch (t.nodeTag(n)) {
            .block, .block_semicolon, .block_two, .block_two_semicolon => {
                try w.writeAll("{\n");
                try self.block(n);
                return w.writeAll("}\n");
            },
            .if_simple, .@"if" => {
                const branch = t.fullIf(n).?;
                if (branch.payload_token != null or branch.error_token != null) return error.Unsupported;
                try w.writeAll("if (");
                try self.expr(branch.ast.cond_expr);
                try w.writeAll(") {\n");
                try self.statement(branch.ast.then_expr);
                if (branch.ast.else_expr.unwrap()) |other| {
                    try w.writeAll("} else {\n");
                    try self.statement(other);
                }
                return w.writeAll("}\n");
            },
            .for_simple => {
                if (self.mode != .edit) return error.Unsupported;
                const loop = t.fullFor(n).?;
                const tok = loop.payload_token;
                if (loop.label_token != null or loop.inline_token != null or
                    t.tokenTag(tok) != .asterisk or t.tokenTag(tok + 2) != .pipe) return error.Unsupported;
                try w.writeAll("for (");
                try self.expr(loop.ast.inputs[0]);
                try w.print(") |*{s}| {{\n", .{t.tokenSlice(tok + 1)});
                try self.statement(loop.ast.then_expr);
                return w.writeAll("}\n");
            },
            .@"continue" => switch (self.mode) {
                .reduce => try w.print("return {s}", .{self.sum}),
                .edit => try w.writeAll("continue"),
                .read => return error.Unsupported,
            },
            .@"return" => {
                if (self.mode == .reduce) return error.Unsupported;
                try w.writeAll("return ");
                if (data.opt_node.unwrap()) |value| try self.expr(value);
            },
            .simple_var_decl => {
                const v = t.fullVarDecl(n).?;
                const tok = v.ast.mut_token;
                if (t.tokenTag(tok) != .keyword_const and self.mode != .edit) return error.Unsupported;
                try w.print("{s} {s}", .{ t.tokenSlice(tok), t.tokenSlice(tok + 1) });
                if (v.ast.type_node.unwrap()) |ty| {
                    if (t.nodeTag(ty) != .identifier and t.fullPtrType(ty) == null) return error.Unsupported;
                    try w.print(": {s}", .{t.getNodeSource(ty)});
                }
                try w.writeAll(" = ");
                try self.expr(v.ast.init_node.unwrap() orelse return error.Unsupported);
            },
            .assign, .assign_add, .assign_sub, .assign_mul, .assign_div, .assign_mod, .assign_bit_xor, .assign_bit_and, .assign_bit_or, .assign_add_sat, .assign_sub_sat, .assign_add_wrap, .assign_sub_wrap => {
                const lhs, var rhs = data.node_and_node;
                if (self.mode == .reduce) {
                    if (!eq(t.getNodeSource(lhs), self.sum)) return error.Unsupported;
                    if (t.nodeTag(n) == .assign and t.nodeTag(rhs) == .add) {
                        const a, const b = t.nodeData(rhs).node_and_node;
                        if (eq(t.getNodeSource(a), self.sum)) rhs = b else if (eq(t.getNodeSource(b), self.sum)) rhs = a else return error.Unsupported;
                    } else if (t.nodeTag(n) != .assign_add) return error.Unsupported;
                    self.adds += 1;
                    self.unit = self.unit and eq(t.getNodeSource(rhs), "1");
                    try w.print("{s} += ", .{self.sum});
                    try self.expr(rhs);
                } else {
                    if (self.mode != .edit) return error.Unsupported;
                    self.uses_context = true;
                    var base = lhs;
                    while (t.nodeTag(base) == .field_access) base = t.nodeData(base).node_and_token[0];
                    if (base != lhs and t.nodeTag(base) == .identifier) {
                        try w.print("__ctx.member({s}, &", .{t.getNodeSource(base)});
                    } else try w.writeAll("__ctx.set(&");
                    try self.place(lhs);
                    try w.writeAll(", ");
                    if (t.nodeTag(n) != .assign) {
                        const op = t.tokenSlice(t.nodeMainToken(n));
                        try self.place(lhs);
                        try w.print(" {s} (", .{op[0 .. op.len - 1]});
                    }
                    try self.expr(rhs);
                    if (t.nodeTag(n) != .assign) try w.writeAll(")");
                    try w.writeAll(")");
                }
            },
            .call, .call_one, .call_one_comma, .call_comma => try self.expr(n),
            else => return error.Unsupported,
        }
        try w.writeAll(";\n");
    }

    fn checkName(self: *Emitter, id: Text) !void {
        if (self.mode == .reduce and (eq(id, self.rows) or eq(id, self.sum))) return error.Unsupported;
    }

    // Traversing to a nested member does not read the enclosing struct.
    fn place(self: *Emitter, n: Node) anyerror!void {
        const t = self.t;
        const w = self.w;
        const data = t.nodeData(n);
        switch (t.nodeTag(n)) {
            .identifier => {
                const id = t.getNodeSource(n);
                try self.checkName(id);
                try w.writeAll(id);
                if (self.borrowed.contains(id)) try w.writeAll(".*");
            },
            .field_access => {
                const base, const tok = data.node_and_token;
                try self.place(base);
                try w.print(".{s}", .{t.tokenSlice(tok)});
            },
            .deref => {
                try self.place(data.node);
                try w.writeAll(".*");
            },
            .array_access => {
                if (self.mode != .edit) return error.Unsupported;
                const base, const idx = data.node_and_node;
                try self.place(base);
                try w.writeAll("[");
                try self.expr(idx);
                try w.writeAll("]");
            },
            else => return error.Unsupported,
        }
    }

    fn expr(self: *Emitter, n: Node) anyerror!void {
        const t = self.t;
        const w = self.w;
        const data = t.nodeData(n);
        switch (t.nodeTag(n)) {
            .identifier, .field_access, .deref, .array_access => {
                if (self.mode == .edit or (t.nodeTag(n) == .identifier and !self.borrowed.contains(t.getNodeSource(n)))) return self.place(n);
                self.uses_context = true;
                try w.writeAll("__rt.read(__ctx, &");
                try self.place(n);
                try w.writeAll(")");
            },
            .address_of => {
                try w.writeAll("&");
                try self.place(data.node);
            },
            .number_literal, .string_literal, .char_literal, .enum_literal => try w.writeAll(t.getNodeSource(n)),
            .bool_not, .bit_not, .negation => {
                try w.writeAll(t.tokenSlice(t.nodeMainToken(n)));
                try self.expr(data.node);
            },
            .grouped_expression => {
                try w.writeAll("(");
                try self.expr(data.node_and_token[0]);
                try w.writeAll(")");
            },
            .equal_equal, .bang_equal, .less_than, .greater_than, .less_or_equal, .greater_or_equal, .bool_and, .bool_or, .bit_and, .bit_or, .bit_xor, .add, .sub, .mul, .mod, .div, .add_sat, .sub_sat, .mul_sat, .shl, .shr, .add_wrap, .sub_wrap, .mul_wrap => {
                const lhs, const rhs = data.node_and_node;
                try w.writeAll("(");
                try self.expr(lhs);
                try w.print(" {s} ", .{t.tokenSlice(t.nodeMainToken(n))});
                try self.expr(rhs);
                try w.writeAll(")");
            },
            .@"if" => {
                const branch = t.fullIf(n).?;
                if (branch.payload_token != null or branch.error_token != null) return error.Unsupported;
                try w.writeAll("(if (");
                try self.expr(branch.ast.cond_expr);
                try w.writeAll(") ");
                try self.expr(branch.ast.then_expr);
                try w.writeAll(" else ");
                try self.expr(branch.ast.else_expr.unwrap() orelse return error.Unsupported);
                try w.writeAll(")");
            },
            .call, .call_comma, .call_one, .call_one_comma => {
                var args: [1]Node = undefined;
                const c = t.fullCall(&args, n).?.ast;
                const id = t.getNodeSource(c.fn_expr);
                const func = self.functions.get(id) orelse return error.Unsupported;
                if (eq(id, self.reducer) or (func.edit and self.mode != .edit)) return error.Unsupported;
                var buf: [1]Node = undefined;
                const f = t.fullFnProto(&buf, func.decl).?;
                const context = self.mode != .edit or func.edit;
                if (context) self.uses_context = true;
                try w.print("{s}({s}", .{ id, if (context) "__ctx" else "null" });
                if (f.ast.params.len != c.params.len) return error.Unsupported;
                for (c.params, f.ast.params) |arg, ty| {
                    try w.writeAll(", ");
                    if (!func.edit and self.structs.contains(t.getNodeSource(ty))) {
                        try w.writeAll("&");
                        try self.place(arg);
                    } else try self.expr(arg);
                }
                try w.writeAll(")");
            },
            .builtin_call, .builtin_call_comma, .builtin_call_two, .builtin_call_two_comma => {
                const id = t.tokenSlice(t.nodeMainToken(n));
                const allowed = [_]Text{ "@intFromBool", "@as", "@intCast", "@min", "@max", "@abs", "@truncate", "@divTrunc", "@mod", "@intFromEnum" };
                for (allowed) |a| {
                    if (eq(a, id)) break;
                } else return error.Unsupported;
                try w.print("{s}(", .{id});
                var buf: [2]Node = undefined;
                for (t.builtinCallParams(&buf, n).?, 0..) |arg, i| {
                    if (i != 0) try w.writeAll(", ");
                    try self.expr(arg);
                }
                try w.writeAll(")");
            },
            else => {
                var buf: [2]Node = undefined;
                const s = t.fullStructInit(&buf, n) orelse return error.Unsupported;
                if (s.ast.type_expr.unwrap()) |ty| try self.expr(ty) else try w.writeAll(".");
                try w.writeAll("{");
                for (s.ast.fields) |value| {
                    try w.print(".{s} = ", .{t.tokenSlice(t.firstToken(value) - 2)});
                    try self.expr(value);
                    try w.writeAll(",");
                }
                try w.writeAll("}");
            },
        }
    }
};

fn lower(a: Allocator, source: [:0]const u8) !Text {
    var t = try Ast.parse(a, source, .{});
    defer t.deinit(a);
    if (t.errors.len != 0) return error.Syntax;
    var out = std.Io.Writer.Allocating.init(a);
    try out.writer.writeAll("const __rt = @import(\"runtime\");\nconst __plain = @import(\"plain\");\n");
    var e = Emitter{ .a = a, .t = t, .w = &out.writer };
    try e.index();
    const start = out.writer.end;
    e.reduction() catch |err| switch (err) {
        error.Unsupported => {
            out.writer.end = start;
            try e.fallback();
        },
        else => return err,
    };
    var generated = try Ast.parse(a, try a.dupeSentinel(u8, out.written(), 0), .{});
    defer generated.deinit(a);
    if (generated.errors.len != 0) return error.InvalidOutput;
    var formatted = std.Io.Writer.Allocating.init(a);
    try generated.render(a, &formatted.writer, .{});
    return formatted.written();
}

test "value captures and nested calls keep the read behind the branch" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const output = try lower(arena.allocator(),
        \\pub const Sample = struct { active: bool, amount: usize };
        \\fn amountOf(s: Sample) usize { return if (s.active) s.amount else 0; }
        \\pub fn score(xs: []const Sample) usize {
        \\    var amount: usize = 0;
        \\    for (xs) |s| { amount += amountOf(s); }
        \\    return amount;
        \\}
        \\pub fn adjust(r: *Sample, n: usize) void { r.amount += n; }
    );
    try std.testing.expect(std.mem.find(u8, output, "incremental = true") != null);
    try std.testing.expect(std.mem.find(u8, output, "if (__rt.read(__ctx, &s.*.active)) __rt.read(__ctx, &s.*.amount)") != null);
    try std.testing.expect(std.mem.find(u8, output, "__ctx.member(r, &r.amount") != null);
}

test "never erase access to another row, a pointer field or the running total" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const start = "pub const A = struct { n: usize }; pub fn f(xs: []const A) usize { var s: usize = 0; for (xs) |*a| { ";
    const end = " } return s; }";
    for ([_][:0]const u8{
        start ++ "s += xs[0].n + a.n;" ++ end,
        start ++ "if (s < 5) s += a.n;" ++ end,
        start ++ "s = s + (s * a.n);" ++ end,
        "pub const A = struct { next: *const A, n: usize }; pub fn f(xs: []const A) usize { var s: usize = 0; for (xs) |*a| { s += a.next.n;" ++ end,
    }) |src| {
        const output = try lower(arena.allocator(), src);
        try std.testing.expect(std.mem.find(u8, output, "incremental = false") != null);
    }
}

test "allocation failure on initialization and append leaves the plan disposable" {
    const Fixture = struct {
        const rt = @import("runtime.zig");
        const Row = struct { n: usize };
        fn value(trace: *rt.Reads(Row), row: *const Row) usize {
            return trace.get(&row.n);
        }
        fn exercise(a: Allocator) !void {
            var rows = [_]Row{ .{ .n = 2 }, .{ .n = 4 } };
            var plan = try rt.Incremental(Row, usize, value).init(a, rows[0..1]);
            defer plan.deinit();
            try plan.append(&rows);
            try std.testing.expectEqual(1, plan.flush().rows);
            try std.testing.expectEqual(6, plan.total);
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, Fixture.exercise, .{});
}
