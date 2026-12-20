//! Lower an additive fold only when the complete body can be expressed in
//! terms of its single captured row. The input slice and accumulator are
//! deliberately absent from the expression environment.
const std = @import("std");
const Ast = std.zig.Ast;
const Node = Ast.Node.Index;
const Writer = std.Io.Writer;
const Text = []const u8;
const Allocator = std.mem.Allocator;
const unsupported = error.Unsupported;

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 3) return error.Usage;
    const cwd = std.Io.Dir.cwd();
    const src = try cwd.readFileAllocOptions(init.io, args[1], a, .limited(1024 * 1024), .of(u8), 0);
    try cwd.writeFile(init.io, .{ .sub_path = args[2], .data = try lower(a, src) });
}

fn eq(a: Text, b: Text) bool {
    return std.mem.eql(u8, a, b);
}

const Kind = enum { value, reader, writer };
const Expr = struct {
    code: Text,
    kind: Kind = .value,
    ty: Text = "",
};
const Binding = struct { name: Text, value: Expr };
const Param = struct { name: Text, ty: Node };
const Func = struct {
    name: Text,
    public: bool,
    params: []const Param,
    result: Node,
    body: Node,
};
const Field = struct { parent: Text, name: Text, ty: Text };

const Pass = struct {
    t: Ast,
    a: Allocator,
    functions: std.ArrayList(Func) = .empty,
    types: std.ArrayList(Text) = .empty,
    fields: std.ArrayList(Field) = .empty,
    locals: std.ArrayList(Binding) = .empty,
    reduction: ?Func = null,
    row: Text = "",
    accumulator: ?Text = null,
    terms: usize = 0,
    unit: bool = true,
    plain_fields: bool = true,

    fn fmt(p: *Pass, comptime pattern: Text, args: anytype) !Text {
        return std.fmt.allocPrint(p.a, pattern, args);
    }

    fn collect(p: *Pass, decl: Node) !void {
        const t = p.t;
        if (t.fullVarDecl(decl)) |v| {
            const init = v.ast.init_node.unwrap() orelse return;
            var buf: [2]Node = undefined;
            const container = t.fullContainerDecl(&buf, init) orelse return;
            const name = t.tokenSlice(v.ast.mut_token + 1);
            try p.types.append(p.a, name);
            if (container.layout_token != null or t.tokenTag(container.ast.main_token) != .keyword_struct)
                p.plain_fields = false;
            for (container.ast.members) |m| {
                const field = t.fullContainerField(m) orelse continue;
                const ty = field.ast.type_expr.unwrap() orelse continue;
                // A pointer or mutable slice could refer to another row.
                if (t.nodeTag(ty) != .identifier and !eq(t.getNodeSource(ty), "[]const u8"))
                    p.plain_fields = false;
                try p.fields.append(p.a, .{ .parent = name, .name = t.tokenSlice(field.ast.main_token), .ty = t.getNodeSource(ty) });
            }
            return;
        }
        if (t.nodeTag(decl) != .fn_decl) return;
        var buf: [1]Node = undefined;
        const proto = t.fullFnProto(&buf, decl).?;
        var params: std.ArrayList(Param) = .empty;
        var it = proto.iterate(&t);
        while (it.next()) |arg| {
            try params.append(p.a, .{
                .name = t.tokenSlice(arg.name_token orelse return error.InvalidParameter),
                .ty = arg.type_expr orelse return error.InvalidParameter,
            });
        }
        const f = Func{
            .name = t.tokenSlice(proto.name_token.?),
            .public = proto.visib_token != null,
            .params = params.items,
            .result = proto.ast.return_type.unwrap() orelse return error.InvalidResult,
            .body = t.nodeData(decl).node_and_node[1],
        };
        if (f.public and eq(t.getNodeSource(f.result), "usize")) {
            if (p.reduction != null or f.params.len != 1) return error.InvalidReduction;
            const span = t.fullPtrType(f.params[0].ty) orelse return error.InvalidReduction;
            if (span.size != .slice or span.const_token == null) return error.InvalidReduction;
            p.row = t.getNodeSource(span.ast.child_type);
            p.reduction = f;
        } else try p.functions.append(p.a, f);
    }

    fn typeName(p: *Pass, name: Text) !Text {
        for (p.types.items) |ty| {
            if (eq(ty, name)) return p.fmt("__h_plain.{s}", .{name});
        }
        return name;
    }

    fn rawType(p: *Pass, n: Node) !Text {
        if (p.t.fullPtrType(n)) |ptr| {
            const child = try p.typeName(p.t.getNodeSource(ptr.ast.child_type));
            return p.fmt("{s}{s}{s}", .{
                switch (ptr.size) {
                    .one => "*",
                    .slice => "[]",
                    else => return unsupported,
                },
                if (ptr.const_token != null) "const " else "",
                child,
            });
        }
        return p.typeName(p.t.getNodeSource(n));
    }

    fn kind(p: *Pass, ty: Node) !Kind {
        const ptr = p.t.fullPtrType(ty) orelse return .value;
        if (ptr.size == .slice and ptr.const_token != null and eq(p.t.getNodeSource(ptr.ast.child_type), "u8")) return .value;
        if (ptr.size != .one) return unsupported;
        return if (ptr.const_token != null) .reader else .writer;
    }

    fn bind(p: *Pass, name: Text, e: Expr) !void {
        if (name[0] == '@') return unsupported;
        try p.locals.append(p.a, .{ .name = name, .value = e });
    }

    fn local(p: *Pass, name: Text) !Expr {
        for (p.locals.items) |binding| if (eq(binding.name, name)) return binding.value;
        return unsupported;
    }

    // A location keeps its path until consumed as a value, forwarded by
    // address, or assigned. Primitive values and snapshots use normal Zig.
    fn access(p: *Pass, n: Node) anyerror!Expr {
        const t = p.t;
        const data = t.nodeData(n);
        switch (t.nodeTag(n)) {
            .grouped_expression => return p.access(data.node_and_token[0]),
            .deref => return p.access(data.node),
            .field_access => {
                const base, const field = data.node_and_token;
                const parent = try p.access(base);
                const name = t.tokenSlice(field);
                if (parent.kind == .value) return .{ .code = try p.fmt("({s}).{s}", .{ parent.code, name }) };
                for (p.fields.items) |f| {
                    if (eq(f.parent, parent.ty) and eq(f.name, name)) {
                        if (name[0] == '@') return unsupported;
                        return .{ .code = try p.fmt("{s}.child(\"{s}\")", .{ parent.code, name }), .ty = f.ty, .kind = parent.kind };
                    }
                }
                if (eq(name, "len")) return .{ .code = try p.fmt("{s}.get().len", .{parent.code}) };
                return unsupported;
            },
            else => return p.expr(n),
        }
    }

    fn value(p: *Pass, n: Node) anyerror!Text {
        const e = try p.expr(n);
        if (e.kind != .value) return unsupported;
        return e.code;
    }

    // A by-value parameter of a pure reader may keep a read-only projection
    // for this call. A copy in a mutator must instead retain its old values.
    fn project(p: *Pass, f: Func, param: Param) bool {
        if (eq(p.t.getNodeSource(f.result), "void")) return false;
        const ty = p.t.getNodeSource(param.ty);
        for (p.types.items) |name| if (eq(ty, name)) return true;
        return false;
    }

    fn call(p: *Pass, n: Node, is_stmt: bool) anyerror!Expr {
        const t = p.t;
        var buf: [1]Node = undefined;
        const c = t.fullCall(&buf, n).?.ast;
        if (t.nodeTag(c.fn_expr) != .identifier) return unsupported;
        const name = t.getNodeSource(c.fn_expr);
        for (p.functions.items) |f| {
            if (!eq(name, f.name)) continue;
            if (c.params.len != f.params.len or is_stmt != eq(t.getNodeSource(f.result), "void")) return unsupported;
            var out = Writer.Allocating.init(p.a);
            try out.writer.print("__h_fn_{s}(", .{name});
            for (f.params, c.params, 0..) |param, arg, i| {
                const projection = p.project(f, param);
                const got = if (projection) try p.access(arg) else try p.expr(arg);
                const want = if (projection) Kind.reader else try p.kind(param.ty);
                if (i != 0) try out.writer.writeAll(", ");
                if (projection and got.kind == .value) {
                    try out.writer.print(".{{.ptr = &({s})}}", .{got.code});
                    continue;
                }
                try out.writer.writeAll(got.code);
                if (want != got.kind) {
                    if (want == .reader and got.kind == .writer) try out.writer.writeAll(".asConst()") else return unsupported;
                }
            }
            try out.writer.writeByte(')');
            return .{ .code = out.written() };
        }
        return unsupported;
    }

    fn builtin(p: *Pass, n: Node) anyerror!Expr {
        const name = p.t.tokenSlice(p.t.nodeMainToken(n));
        for ([_]Text{ "@intFromBool", "@intCast", "@as", "@min", "@max", "@abs", "@divTrunc", "@mod", "@truncate", "@popCount" }) |allowed| {
            if (eq(name, allowed)) break;
        } else return unsupported;
        var buf: [2]Node = undefined;
        const params = p.t.builtinCallParams(&buf, n).?;
        var out = Writer.Allocating.init(p.a);
        try out.writer.print("{s}(", .{name});
        for (params, 0..) |arg, i| {
            if (i != 0) try out.writer.writeAll(", ");
            if (i == 0 and eq(name, "@as")) {
                if (p.t.nodeTag(arg) != .identifier) return unsupported;
                try out.writer.writeAll(try p.rawType(arg));
            } else try out.writer.writeAll(try p.value(arg));
        }
        try out.writer.writeByte(')');
        return .{ .code = out.written() };
    }

    fn expr(p: *Pass, n: Node) anyerror!Expr {
        const t = p.t;
        const data = t.nodeData(n);
        const op = t.tokenSlice(t.nodeMainToken(n));
        var buf: [2]Node = undefined;
        if (t.fullStructInit(&buf, n)) |init| {
            var out = Writer.Allocating.init(p.a);
            if (init.ast.type_expr.unwrap()) |ty| {
                if (t.nodeTag(ty) != .identifier) return unsupported;
                try out.writer.writeAll(try p.rawType(ty));
            } else try out.writer.writeByte('.');
            try out.writer.writeByte('{');
            for (init.ast.fields) |field| {
                const first = t.firstToken(field);
                if (t.tokenTag(first - 1) != .equal or t.tokenTag(first - 2) != .identifier) return unsupported;
                try out.writer.print(".{s} = {s},", .{ t.tokenSlice(first - 2), try p.value(field) });
            }
            try out.writer.writeByte('}');
            return .{ .code = out.written() };
        }
        switch (t.nodeTag(n)) {
            .identifier => {
                if (eq(op, "true") or eq(op, "false")) return .{ .code = op };
                return p.local(op);
            },
            .number_literal, .string_literal, .char_literal, .enum_literal => return .{ .code = t.getNodeSource(n) },
            .field_access, .deref => {
                const e = try p.access(n);
                if (e.kind == .value) return e;
                return .{ .code = try p.fmt("{s}.get()", .{e.code}) };
            },
            .address_of => {
                const e = try p.access(data.node);
                if (e.kind == .value) return unsupported;
                return e;
            },
            .grouped_expression => return p.expr(data.node_and_token[0]),
            .bool_not, .bit_not, .negation => return .{ .code = try p.fmt("({s}{s})", .{ op, try p.value(data.node) }) },
            .bool_and, .bool_or, .equal_equal, .bang_equal, .less_than, .greater_than, .less_or_equal, .greater_or_equal, .add, .sub, .mul, .div, .mod, .shl, .shr, .add_sat, .sub_sat, .mul_sat, .bit_and, .bit_or, .bit_xor => {
                const lhs, const rhs = data.node_and_node;
                return .{ .code = try p.fmt("({s} {s} {s})", .{ try p.value(lhs), op, try p.value(rhs) }) };
            },
            .@"if" => {
                const cond = t.fullIf(n).?;
                if (cond.payload_token != null or cond.error_token != null) return unsupported;
                const yes = try p.expr(cond.ast.then_expr);
                const no = try p.expr(cond.ast.else_expr.unwrap() orelse return unsupported);
                if (yes.kind != no.kind or !eq(yes.ty, no.ty)) return unsupported;
                return .{ .code = try p.fmt("(if ({s}) {s} else {s})", .{ try p.value(cond.ast.cond_expr), yes.code, no.code }), .kind = yes.kind, .ty = yes.ty };
            },
            .call, .call_comma, .call_one, .call_one_comma => return p.call(n, false),
            .builtin_call, .builtin_call_comma, .builtin_call_two, .builtin_call_two_comma => return p.builtin(n),
            else => return unsupported,
        }
    }

    fn statement(p: *Pass, n: Node, w: *Writer) anyerror!void {
        const t = p.t;
        var buf: [2]Node = undefined;
        if (t.blockStatements(&buf, n)) |stmts| {
            const mark = p.locals.items.len;
            defer p.locals.shrinkRetainingCapacity(mark);
            try w.writeAll("{\n");
            for (stmts) |s| try p.statement(s, w);
            try w.writeAll("}\n");
            return;
        }
        switch (t.nodeTag(n)) {
            .@"if", .if_simple => {
                const cond = t.fullIf(n).?;
                if (cond.payload_token != null or cond.error_token != null) return unsupported;
                try w.print("if ({s}) {{\n", .{try p.value(cond.ast.cond_expr)});
                try p.statement(cond.ast.then_expr, w);
                if (cond.ast.else_expr.unwrap()) |other| {
                    try w.writeAll("} else {\n");
                    try p.statement(other, w);
                }
                try w.writeAll("}\n");
            },
            .simple_var_decl => {
                const v = t.fullVarDecl(n).?;
                const id = t.tokenSlice(v.ast.mut_token + 1);
                const e = try p.expr(v.ast.init_node.unwrap() orelse return unsupported);
                const code = try p.fmt("__h_local_{d}", .{v.ast.mut_token});
                try w.print("{s} {s}", .{ t.tokenSlice(v.ast.mut_token), code });
                if (v.ast.type_node.unwrap()) |ty| {
                    if (e.kind != .value) return unsupported;
                    try w.print(": {s}", .{try p.rawType(ty)});
                }
                try w.print(" = {s};\n", .{e.code});
                try p.bind(id, .{ .code = code, .kind = e.kind, .ty = e.ty });
            },
            .assign, .assign_add, .assign_sub, .assign_mul, .assign_div, .assign_mod, .assign_bit_or, .assign_bit_and, .assign_bit_xor => {
                const lhs, var rhs = t.nodeData(n).node_and_node;
                const op = t.tokenSlice(t.nodeMainToken(n));
                if (p.accumulator) |acc| {
                    if (eq(t.getNodeSource(lhs), acc)) {
                        if (t.nodeTag(n) == .assign and t.nodeTag(rhs) == .add) {
                            const x, const y = t.nodeData(rhs).node_and_node;
                            if (eq(t.getNodeSource(x), acc)) rhs = y else if (eq(t.getNodeSource(y), acc)) rhs = x else return unsupported;
                        } else if (t.nodeTag(n) != .assign_add) return unsupported;
                        p.terms += 1;
                        p.unit = p.unit and eq(t.getNodeSource(rhs), "1");
                        try w.print("__h_contribution += {s};\n", .{try p.value(rhs)});
                        return;
                    }
                }
                if (eq(t.getNodeSource(lhs), "_")) {
                    try w.print("_ = {s};\n", .{(try p.expr(rhs)).code});
                    return;
                }
                const location = try p.access(lhs);
                const value_code = try p.value(rhs);
                switch (location.kind) {
                    .reader => return unsupported,
                    .value => try w.print("{s} {s} {s};\n", .{ location.code, op, value_code }),
                    .writer => if (t.nodeTag(n) == .assign) {
                        try w.print("{s}.set({s});\n", .{ location.code, value_code });
                    } else {
                        try w.print("{s}.set({s}.get() {s} {s});\n", .{ location.code, location.code, op[0 .. op.len - 1], value_code });
                    },
                }
            },
            .@"continue" => {
                if (p.accumulator == null or !eq(t.getNodeSource(n), "continue")) return unsupported;
                try w.writeAll("return __h_contribution;\n");
            },
            .@"return" => {
                if (p.accumulator != null) return unsupported;
                if (t.nodeData(n).opt_node.unwrap()) |v| {
                    try w.print("return {s};\n", .{try p.value(v)});
                } else try w.writeAll("return;\n");
            },
            .call, .call_comma, .call_one, .call_one_comma => try w.print("{s};\n", .{(try p.call(n, true)).code}),
            else => return unsupported,
        }
    }

    fn emitMap(p: *Pass, f: Func, w: *Writer) !void {
        const t = p.t;
        var buf: [2]Node = undefined;
        const stmts = t.blockStatements(&buf, f.body) orelse return unsupported;
        if (stmts.len != 3) return unsupported;
        const v = t.fullVarDecl(stmts[0]) orelse return unsupported;
        const acc = t.tokenSlice(v.ast.mut_token + 1);
        if (t.tokenTag(v.ast.mut_token) != .keyword_var or
            !eq(t.getNodeSource(v.ast.type_node.unwrap() orelse return unsupported), "usize") or
            !eq(t.getNodeSource(v.ast.init_node.unwrap() orelse return unsupported), "0") or
            t.nodeTag(stmts[2]) != .@"return" or
            !eq(t.getNodeSource(t.nodeData(stmts[2]).opt_node.unwrap() orelse return unsupported), acc)) return unsupported;
        const loop = t.fullFor(stmts[1]) orelse return unsupported;
        if (loop.ast.inputs.len != 1 or loop.ast.else_expr != .none or loop.inline_token != null or
            !eq(t.getNodeSource(loop.ast.inputs[0]), f.params[0].name)) return unsupported;
        const payload = loop.payload_token + @as(u32, @intFromBool(t.tokenTag(loop.payload_token) == .asterisk));
        if (t.tokenTag(payload + 1) != .pipe) return unsupported;
        const item = t.tokenSlice(payload);
        p.accumulator = acc;
        defer p.accumulator = null;
        const arg: Text = if (eq(item, "_")) "_" else "__h_row";
        try p.bind(item, .{ .kind = .reader, .ty = p.row, .code = arg });
        try w.print("fn __h_map({s}: __h.Ref(*const __h_plain.{s})) usize {{\nvar __h_contribution: usize = 0;\n", .{ arg, p.row });
        try p.statement(loop.ast.then_expr, w);
        if (p.terms == 0) return unsupported;
        try w.writeAll("return __h_contribution;\n}\n");
    }

    fn helper(p: *Pass, f: Func, w: *Writer) !void {
        if (f.name[0] == '@' or try p.kind(f.result) != .value) return unsupported;
        p.locals.clearRetainingCapacity();
        try w.print("fn __h_fn_{s}(", .{f.name});
        for (f.params, 0..) |param, i| {
            if (i != 0) try w.writeAll(", ");
            const code = if (eq(param.name, "_")) "_" else try p.fmt("__h_arg{d}", .{i});
            const projection = p.project(f, param);
            const k = if (projection) Kind.reader else try p.kind(param.ty);
            const raw = try p.rawType(param.ty);
            const ty = if (k == .value) raw else try p.fmt("__h.Ref({s}{s})", .{ if (projection) "*const " else "", raw });
            try w.print("{s}: {s}", .{ code, ty });
            const target = if (k == .value) "" else if (projection) p.t.getNodeSource(param.ty) else p.t.getNodeSource(p.t.fullPtrType(param.ty).?.ast.child_type);
            try p.bind(param.name, .{ .code = code, .kind = k, .ty = target });
        }
        try w.print(") {s} ", .{try p.rawType(f.result)});
        try p.statement(f.body, w);
    }

    fn wrapper(p: *Pass, f: Func, w: *Writer, incremental: bool) !void {
        var borrow = false;
        if (incremental) {
            for (f.params) |param| {
                if (try p.kind(param.ty) != .writer) continue;
                if (!eq(p.t.getNodeSource(p.t.fullPtrType(param.ty).?.ast.child_type), p.row)) return unsupported;
                borrow = true;
            }
        }
        try w.print("pub inline fn {s}({s}: *Plan", .{ f.name, if (borrow) "__h_plan" else "_" });
        for (f.params, 0..) |param, i| try w.print(", __h_arg{d}: {s}", .{ i, try p.rawType(param.ty) });
        try w.print(") void {{\n{s}{s}(", .{ if (incremental) "__h_fn_" else "__h_plain.", f.name });
        for (f.params, 0..) |param, i| {
            if (i != 0) try w.writeAll(", ");
            const k = if (incremental) try p.kind(param.ty) else Kind.value;
            switch (k) {
                .value => try w.print("__h_arg{d}", .{i}),
                .reader => try w.print(".{{.ptr = __h_arg{d}}}", .{i}),
                .writer => try w.print("__h_plan.borrow(__h_arg{d})", .{i}),
            }
        }
        try w.writeAll(");\n}\n");
    }

    fn emit(p: *Pass, incremental: bool) !Text {
        var out = Writer.Allocating.init(p.a);
        const w = &out.writer;
        const f = p.reduction orelse return error.MissingReduction;
        try w.writeAll("const __h_plain = @import(\"plain\");\nconst __h_rt = @import(\"runtime\");\n");
        try w.print("pub const incremental = {};\n", .{incremental});
        if (incremental) {
            if (!p.plain_fields) return unsupported;
            try p.emitMap(f, w);
            try w.print("const __h = __h_rt.Handles(__h_plain.{s}, {});\npub const Plan = __h.Plan(__h_map);\n", .{ p.row, p.unit and p.terms == 1 });
            for (p.functions.items) |function| try p.helper(function, w);
        } else {
            try w.print("pub const Plan = __h_rt.Fallback(__h_plain.{s}, __h_plain.{s});\n", .{ p.row, f.name });
        }
        for (p.functions.items) |function| {
            if (function.public) try p.wrapper(function, w, incremental);
        }
        return out.written();
    }
};

fn lower(a: Allocator, source: [:0]const u8) !Text {
    var t = try Ast.parse(a, source, .{});
    defer t.deinit(a);
    if (t.errors.len != 0) return error.Syntax;
    var pass = Pass{ .a = a, .t = t };
    for (t.rootDecls()) |decl| try pass.collect(decl);
    const output = pass.emit(true) catch |err| switch (err) {
        error.Unsupported => try pass.emit(false),
        else => return err,
    };
    var generated = try Ast.parse(a, try a.dupeSentinel(u8, output, 0), .{});
    defer generated.deinit(a);
    if (generated.errors.len != 0) return error.InvalidOutput;
    return generated.renderAlloc(a);
}

test "exclude the source slice and the previous subtotal, including inside nested expressions" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const prefix =
        \\pub const Entry = struct { n: usize };
        \\fn times(x: usize, y: usize) usize { return x * y; }
        \\pub fn amount(input: []const Entry) usize {
        \\    var total: usize = 0;
        \\    for (input) |*entry| {
        \\        total +=
    ;
    const suffix = "; } return total; }";
    const independent = try lower(arena.allocator(), prefix ++ "times(entry.n, 2)" ++ suffix);
    try std.testing.expect(std.mem.containsAtLeast(u8, independent, 1, "incremental = true"));
    inline for (.{ "times(entry.n, total)", "times(entry.n, input[0].n)", "if (input.len > 1) entry.n else 0" }) |term| {
        const dependent = try lower(arena.allocator(), prefix ++ term ++ suffix);
        try std.testing.expect(std.mem.containsAtLeast(u8, dependent, 1, "incremental = false"));
    }
}
