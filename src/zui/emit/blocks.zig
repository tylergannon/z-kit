//! Emits stateless block callbacks with lexical captures held by value.
const std = @import("std");
const src = @import("../source.zig");
const plan = @import("../plan.zig");
const out = @import("writer.zig");
const state = @import("state.zig");
const zig = @import("../parse/zig.zig");
const Writer = out.Writer;
const Str = []const u8;

fn name(w: *Writer, comptime fmt: Str, args: anytype) src.Error!Str {
    return std.fmt.allocPrint(w.source.arena, fmt, args);
}

fn point(w: *Writer, parent: Str, before: Str) src.Error!void {
    try w.print(".{{ .owner = zui_owner, .doc = zui_doc, .parent = {s}, .before = {s} }}", .{ parent, before });
}

// The block owns the effect separately from the row/branch Owners. Capture only
// the generational state slot and enclosing lexical handles, never a mount point.
fn context(w: *Writer, pass: out.Pass, site: plan.Site) src.Error!Str {
    const locals = w.locals orelse return if (pass == .mount) "zui_state" else "zui_Slot";
    const ty = try name(w, "zui_Ctx_{s}", .{site.name});
    if (pass == .mount) return name(w, "{s}{{ .state = zui_state, .locals = zui_locals }}", .{ty});
    try w.print("const {s} = struct {{ state: zui_Slot, locals: {s} }};\n", .{ ty, locals });
    return ty;
}

fn unpack(w: *Writer, locals: ?Str) src.Error!void {
    if (locals != null) {
        try w.write("    const zui_state = zui_ctx.state;\n    const zui_locals = zui_ctx.locals;\n    _ = &zui_locals;\n");
    } else try w.write("    const zui_state = zui_ctx;\n");
}

fn pinState(w: *Writer) src.Error!void {
    try w.write(
        \\    const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
        \\    defer zui_pin.deinit();
        \\
    );
}

fn pin(w: *Writer) src.Error!void {
    try pinState(w);
    try w.write(
        \\    const props = zui_pin.get().props;
        \\    _ = &props;
        \\
    );
}

fn mountScope(w: *Writer) src.Error!void {
    try w.write(
        \\    const zui_owner = zui_at.owner;
        \\    const zui_doc = zui_at.doc;
        \\    _ = &zui_owner;
        \\    _ = &zui_doc;
        \\    _ = &zui_state;
        \\
    );
}

fn nested(w: *Writer, pass: out.Pass, body: plan.Body, emit: out.Body) src.Error!void {
    try emit(w, pass, body, "zui_at.parent", "zui_at.before");
}

pub fn conditional(w: *Writer, pass: out.Pass, site: plan.Site, arms: []const plan.Arm, parent: Str, before: Str, emit: out.Body) src.Error!void {
    const first = w.pos;
    const ctx = try context(w, pass, site);
    if (pass == .mount) {
        try w.write("    try zui_rt.IfBlock.mount(");
        try point(w, parent, before);
        try w.print(", {s}, zui_select_{s}, zui_branch_{s});\n", .{ ctx, site.name, site.name });
    } else {
        try w.print("fn zui_select_{s}(zui_ctx: {s}) anyerror!?usize {{\n", .{ site.name, ctx });
        try unpack(w, w.locals);
        try pin(w);
        // A later arm's reads are conditional too. Emit new dependencies
        // below preceding returns and reuse those already in scope.
        var defs: plan.Constants = .{};
        for (arms, 0..) |arm, i| {
            const prior = defs.ordered.items.len;
            if (arm.condition) |cond| try defs.add(w.source.arena, cond);
            try state.constants(w, defs.ordered.items[prior..], "    ", .{});
            try w.write("    ");
            if (arm.condition) |cond| {
                try w.write("if (");
                try state.expression(w, cond);
                try w.write(") ");
            }
            try w.print("return {d};\n", .{i});
        }
        if (arms[arms.len - 1].condition != null) try w.write("    return null;\n");
        try w.write("}\n");
        for (arms) |arm| try nested(w, .declarations, arm.body, emit);
        try w.print("fn zui_branch_{s}(zui_ctx: {s}, zui_arm: usize, zui_at: zui_rt.Mount) anyerror!void {{\n", .{ site.name, ctx });
        try unpack(w, w.locals);
        try mountScope(w);
        try w.write("    switch (zui_arm) {\n");
        for (arms, 0..) |arm, i| {
            try w.print("        {d} => {{\n", .{i});
            try nested(w, .mount, arm.body, emit);
            try w.write("        },\n");
        }
        try w.write("        else => unreachable,\n    }\n}\n");
    }
    try w.mark(first, site.span.start, .start);
}

// A frame has a nominal type per lexical scope. Resolve shadowing at comptime,
// keeping outer handles accessible even in nested loops with reused names.
fn frame(w: *Writer, ty: Str, values: Str, params: ?[]const Str) src.Error!void {
    try w.print("const {s} = struct {{\n", .{ty});
    if (w.locals) |outer| try w.print("    outer: {s},\n", .{outer});
    const fields = if (params != null) "@TypeOf(zui_names)" else "zui_Values";
    const result = if (params != null) "zui_Arg(@field(zui_names, zui_name))" else "@FieldType(zui_Values, zui_name)";
    if (params) |names| {
        try w.print("    values: zui_Call.zui_Context,\n    const zui_Call = {s};\n", .{values});
        try w.write("    const zui_names = .{ ");
        for (names, 0..) |param, i| try w.print(".{f} = {d}, ", .{ std.zig.fmtId(param), i });
        try w.write("};\n");
        // The getter holds only the caller's state slot and lexical handles.
        // A comptime tuple field (including an untyped integer) needs no
        // runtime context. Its value is already encoded in the tuple type.
        try w.write(
            \\    fn zui_Arg(comptime zui_i: usize) type {
            \\        const zui_fields = @typeInfo(zui_Call.zui_Args).@"struct";
            \\        const zui_static = zui_fields.field_attrs[zui_i].@"comptime";
            \\        const zui_Value = zui_fields.field_types[zui_i];
            \\        return struct {
            \\            ctx: if (zui_static) void else zui_Call.zui_Context,
            \\            fn init(zui_ctx: zui_Call.zui_Context) @This() {
            \\                return .{ .ctx = if (comptime zui_static) {} else zui_ctx };
            \\            }
            \\            pub fn get(zui_arg: @This()) anyerror!zui_Value {
            \\                if (comptime zui_static) return @as(zui_Call.zui_Args, undefined)[zui_i];
            \\                return (try zui_Call.zui_eval(zui_arg.ctx))[zui_i];
            \\            }
            \\            pub fn getUntracked(zui_arg: @This()) anyerror!zui_Value {
            \\                if (comptime zui_static) return zui_arg.get();
            \\                const zui_runtime = zui_arg.ctx.state.rt;
            \\                const zui_observer = zui_runtime.observer;
            \\                zui_runtime.observer = null;
            \\                defer zui_runtime.observer = zui_observer;
            \\                return zui_arg.get();
            \\            }
            \\        };
            \\    }
            \\
        );
    } else {
        try w.print("    values: {s},\n", .{values});
        try w.write("    const zui_Values = @FieldType(@This(), \"values\");\n");
    }
    try w.write("    pub fn get(zui_self: @This(), comptime zui_name: []const u8) ");
    if (w.locals) |outer| {
        try w.print("if (@hasField({s}, zui_name)) {s} else @TypeOf(@as({s}, undefined).get(zui_name)) {{\n", .{ fields, result, outer });
        try w.print("        if (comptime !@hasField({s}, zui_name)) return zui_self.outer.get(zui_name);\n", .{fields});
    } else try w.print("{s} {{\n", .{result});
    if (params != null) {
        try w.write(
            \\        return zui_Arg(@field(zui_names, zui_name)).init(zui_self.values);
            \\    }
            \\
        );
    } else try w.write("        return @field(zui_self.values, zui_name);\n    }\n");
    try w.write("    pub fn enclosing(zui_self: @This(), comptime zui_T: type) zui_T {\n");
    if (w.locals != null) try w.write("        if (comptime zui_T != @This()) return zui_self.outer.enclosing(zui_T);\n");
    try w.write("        return zui_self;\n    }\n};\n");
}

fn rowFrame(w: *Writer, loop: plan.Each, ty: Str, value: Str, signal: bool) src.Error!void {
    const item_type = if (signal) try name(w, "zui_g.ReadSignal({s})", .{value}) else value;
    const index_field = if (loop.index) |idx| try name(w, ", {f}: {s}", .{
        std.zig.fmtId(idx.name.text(w.source)), if (signal) "zui_g.ReadSignal(usize)" else "usize",
    }) else "";
    const fields = try name(w, "struct {{ {f}: {s}{s} }}", .{ std.zig.fmtId(loop.item.name.text(w.source)), item_type, index_field });
    try frame(w, ty, fields, null);
}

// Before reconciliation there are no row signals. Use the current snapshot
// for this key's bindings only, leaving enclosing row signals tracked.
fn keyExpr(w: *Writer, loop: plan.Each) src.Error!plan.Expr {
    const refs = try w.source.arena.dupe(plan.Reference, loop.key.refs);
    for (refs) |*ref| {
        if (ref.symbol.name.start == loop.item.name.start or
            (loop.index != null and ref.symbol.name.start == loop.index.?.name.start))
            ref.symbol.kind = .parameter;
    }
    return .{ .span = loop.key.span, .refs = refs };
}

fn rowValues(w: *Writer, loop: plan.Each, ty: Str, signal: bool) src.Error!void {
    try w.print("{s}{{ ", .{ty});
    if (w.locals != null) try w.write(".outer = zui_ctx.locals, ");
    try w.print(".values = .{{ .{f} = {s}", .{ std.zig.fmtId(loop.item.name.text(w.source)), if (signal) "zui_row.value" else "zui_item" });
    if (loop.index) |index| try w.print(", .{f} = {s}", .{ std.zig.fmtId(index.name.text(w.source)), if (signal) "zui_row.index" else "zui_index" });
    try w.write(" } }");
}

// Inference must not run an initializer (or register a read) at mount time.
fn typeOperand(w: *Writer, expr: plan.Expr, tuple: bool) src.Error!void {
    var defs: plan.Constants = .{};
    try defs.add(w.source.arena, expr);
    if (defs.ordered.items.len != 0) {
        try w.write("zui_infer: {\n");
        try state.constants(w, defs.ordered.items, "        ", .{});
        try w.write("        break :zui_infer ");
    }
    if (tuple) try w.write(".{ ");
    try state.expression(w, expr);
    if (tuple) try w.write(" }");
    if (defs.ordered.items.len != 0) try w.write(";\n    }");
}

// Zig performs all inference. @TypeOf checks authored try expressions in an
// error-returning context without executing the collection or key expression.
fn infer(w: *Writer, ty: Str, expr: plan.Expr, locals: ?Str) src.Error!void {
    try w.print("fn {s}_type() anyerror!type {{\n", .{ty});
    try w.write("    const zui_pin: zui_g.Arc(State) = undefined;\n    _ = &zui_pin;\n    const props: Props = undefined;\n    _ = &props;\n");
    if (locals) |scope| try w.print("    const zui_locals: {s} = undefined;\n    _ = &zui_locals;\n", .{scope});
    try w.write("    return @TypeOf(");
    try typeOperand(w, expr, false);
    try w.write(");\n}\n");
    try w.print("const {s} = {s}_type() catch unreachable;\n", .{ ty, ty });
}

pub fn each(w: *Writer, pass: out.Pass, site: plan.Site, loop: plan.Each, parent: Str, before: Str, emit: out.Body) src.Error!void {
    const first = w.pos;
    const ctx = try context(w, pass, site);
    const block = try name(w, "zui_Each_{s}", .{site.name});
    const fallback = loop.fallback.len != 0;
    if (pass == .mount) {
        try w.print("    try {s}.mount(", .{block});
        try point(w, parent, before);
        try w.print(", {s}, zui_collect_{s}, zui_row_{s}, ", .{ ctx, site.name, site.name });
        if (fallback) try w.print("zui_empty_{s}", .{site.name}) else try w.write("null");
        try w.write(");\n");
        return w.mark(first, site.span.start, .start);
    }

    const items = try name(w, "zui_Items_{s}", .{site.name});
    const vec = try name(w, "zui_vec_{s}", .{site.name});
    const value = try name(w, "zui_Value_{s}", .{site.name});
    const key = try name(w, "zui_Key_{s}", .{site.name});
    const inputs = try name(w, "zui_Inputs_{s}", .{site.name});
    const row = try name(w, "zui_Row_{s}", .{site.name});
    const key_expr = try keyExpr(w, loop);
    try infer(w, items, loop.items, w.locals);
    try w.print("const {s} = @typeInfo({s}) == .@\"struct\" and @hasDecl({s}, \"store_vec\");\n", .{ vec, items, items });
    try w.print("const {s} = if ({s}) {s}.Element else @import(\"std\").meta.Elem({s});\n", .{ value, vec, items, items });
    try rowFrame(w, loop, inputs, value, false);
    try infer(w, key, key_expr, inputs);
    try w.print("const {s} = zui_rt.EachBlock(if ({s} == []u8) []const u8 else {s}, {s});\n", .{ block, key, key, value });

    try w.print("fn zui_collect_{s}(zui_ctx: {s}, zui_scratch: @import(\"std\").mem.Allocator) anyerror![]const {s}.Entry {{\n", .{ site.name, ctx, block });
    try w.print("    const zui_state = {s};\n", .{if (w.locals == null) "zui_ctx" else "zui_ctx.state"});
    try pin(w);
    var defs: plan.Constants = .{};
    try defs.add(w.source.arena, loop.items);
    try defs.add(w.source.arena, key_expr);
    try state.constants(w, defs.ordered.items, "    ", .{ .locals = "zui_ctx.locals" });
    try w.write("    const zui_items = zui_collection: {\n");
    if (w.locals != null) try w.write("        const zui_locals = zui_ctx.locals;\n        _ = &zui_locals;\n");
    try w.write("        break :zui_collection ");
    try state.expression(w, loop.items);
    try w.write(";\n    };\n");
    try w.print("    const zui_values = if (comptime {s}) zui_items.slice() else zui_items;\n", .{vec});
    try w.print("    const zui_entries = try zui_scratch.alloc({s}.Entry, zui_values.len);\n", .{block});
    try w.write(if (loop.index == null)
        "    for (zui_values, zui_entries) |zui_item, *zui_entry"
    else
        "    for (zui_values, zui_entries, 0..) |zui_item, *zui_entry, zui_index");
    try w.write("| {\n        const zui_locals = ");
    try rowValues(w, loop, inputs, false);
    try w.write(";\n        _ = &zui_locals;\n        const zui_key = ");
    try state.expression(w, key_expr);
    try w.write(";\n");
    try w.print("        zui_entry.* = .{{ .key = if (comptime {s} == []const u8 or {s} == []u8) try zui_scratch.dupe(u8, zui_key) else zui_key, .value = zui_item }};\n", .{ key, key });
    try w.write("    }\n    return zui_entries;\n}\n");

    if (fallback) {
        try nested(w, .declarations, loop.fallback, emit);
        try w.print("fn zui_empty_{s}(zui_ctx: {s}, zui_at: zui_rt.Mount) anyerror!void {{\n", .{ site.name, ctx });
        try unpack(w, w.locals);
        try mountScope(w);
        try nested(w, .mount, loop.fallback, emit);
        try w.write("}\n");
    }
    try rowFrame(w, loop, row, value, true);
    const outer = w.locals;
    defer w.locals = outer;
    w.locals = row;
    try nested(w, .declarations, loop.body, emit);
    w.locals = outer;
    try w.print("fn zui_row_{s}(zui_ctx: {s}, zui_row: {s}.Row, zui_at: zui_rt.Mount) anyerror!void {{\n", .{ site.name, ctx, block });
    try w.print("    const zui_state = {s};\n    const zui_locals = ", .{if (outer == null) "zui_ctx" else "zui_ctx.state"});
    try rowValues(w, loop, row, true);
    try w.write(";\n    _ = &zui_locals;\n");
    try mountScope(w);
    w.locals = row;
    try nested(w, .mount, loop.body, emit);
    try w.write("}\n");
    try w.mark(first, site.span.start, .start);
}

// One body specialized on the caller's typed thunk. Its lexical parent is
// the declaration scope, while arguments resolve against the call site.
pub fn snippet(w: *Writer, pass: out.Pass, site: plan.Site, item: plan.Snippet, emit: out.Body) src.Error!void {
    if (pass == .mount) return;
    const first = w.pos;
    const outer = w.locals;
    defer w.locals = outer;
    const scope_type = try name(w, "zui_Params_{s}", .{site.name});
    const args = try name(w, "zui_Call_{s}", .{site.name});
    var params: std.ArrayList(Str) = .empty;
    var tokens = std.zig.Tokenizer.init(try w.source.arena.dupeSentinel(u8, item.params.text(w.source), 0));
    while (true) {
        const token = tokens.next();
        if (token.tag == .eof) break;
        if (token.tag == .identifier) try params.append(w.source.arena, tokens.buffer[token.loc.start..token.loc.end]);
    }

    try w.write("fn zui_snippet_");
    try w.copy(item.name);
    try w.print("(comptime {s}: type) type {{\n    return struct {{\n", .{args});
    try frame(w, scope_type, args, params.items);
    w.locals = scope_type;
    try nested(w, .declarations, item.body, emit);
    try w.print("fn run(zui_ctx: {s}.zui_Context, zui_at: zui_rt.Mount) anyerror!void {{\n", .{args});
    try w.print("    if (@typeInfo({s}.zui_Args).@\"struct\".field_types.len != {d}) @compileError(\"expected {d} snippet arguments\");\n", .{ args, params.items.len, params.items.len });
    try w.write("    const zui_state = zui_ctx.state;\n");
    try mountScope(w);
    try w.print("    const zui_locals = {s}{{ ", .{scope_type});
    if (outer) |scope| try w.print(".outer = zui_ctx.locals.enclosing({s}), ", .{scope});
    try w.write(".values = zui_ctx };\n    _ = &zui_locals;\n");
    try nested(w, .mount, item.body, emit);
    try w.write("}\n    };\n}\n");
    try w.mark(first, site.span.start, .start);
}

pub fn render(w: *Writer, pass: out.Pass, site: plan.Site, expr: plan.Expr, parent: Str, before: Str) src.Error!void {
    const ast = try zig.tree(w.source, expr.span, .zon);
    const root = ast.rootDecls()[0];
    var buf: [1]std.zig.Ast.Node.Index = undefined;
    const call = ast.fullCall(&buf, root).?;
    const base = expr.span.start;
    const callee = src.Span{
        .start = base + ast.tokenStart(ast.firstToken(call.ast.fn_expr)),
        .end = base + ast.tokenStart(ast.lastToken(call.ast.fn_expr)) + ast.tokenSlice(ast.lastToken(call.ast.fn_expr)).len,
    };
    const first = w.pos;
    const constant = expr.refs.len != 0 and expr.refs[0].token.start == callee.start and expr.refs[0].symbol.kind == .constant;
    const prop = constant or ast.nodeTag(call.ast.fn_expr) == .field_access or
        std.mem.eql(u8, callee.text(w.source), "children") or
        (expr.refs.len != 0 and expr.refs[0].token.start == callee.start and expr.refs[0].symbol.kind == .props);
    if (prop) {
        if (pass == .declarations) return;
        try w.write("    {\n");
        try pin(w);
        if (call.ast.params.len != 0) return w.source.fail(callee.start, "snippet props take no arguments", .{});
        var defs: plan.Constants = .{};
        try defs.add(w.source.arena, expr);
        try state.constants(w, defs.ordered.items, "    ", .{});
        try w.write("    const zui_child = ");
        if (constant) {
            try state.expression(w, .{ .span = callee, .refs = expr.refs });
        } else {
            if (ast.nodeTag(call.ast.fn_expr) == .identifier) try w.write("props.");
            try w.copy(callee);
        }
        try w.write(";\n    const zui_optional: ?zui_rt.Snippet = zui_child;\n    if (zui_optional) |zui_content| try zui_content.render(");
        try point(w, parent, before);
        try w.write(");\n");
    } else {
        const args = src.Span{ .start = base + ast.tokenStart(call.ast.lparen) + 1, .end = base + ast.tokenStart(ast.lastToken(root)) };
        var refs = expr.refs;
        while (refs.len > 0 and refs[0].token.start < args.start) refs = refs[1..];
        const tuple = plan.Expr{ .span = args, .refs = refs };
        if (pass == .declarations) {
            try w.print("fn zui_Thunk_{s}(comptime zui_Result: type) type {{\n    return struct {{\n", .{site.name});
            try w.write("    const zui_Args = zui_Result;\n    const zui_Context = struct { state: zui_Slot");
            if (w.locals) |outer| try w.print(", locals: {s}", .{outer});
            try w.write(" };\n");
            try w.print("    const zui_eval = zui_args_{s};\n    fn zui_args_{s}(zui_ctx: zui_Context) anyerror!zui_Args {{\n", .{ site.name, site.name });
            try w.write("    const zui_state = zui_ctx.state;\n");
            if (w.locals != null) try w.write("    const zui_locals = zui_ctx.locals;\n    _ = &zui_locals;\n");
            try pinState(w);
            var defs: plan.Constants = .{};
            try defs.add(w.source.arena, tuple);
            try state.constants(w, defs.ordered.items, "    ", .{});
            try w.write("    return .{ ");
            try state.expression(w, tuple);
            try w.write(" };\n    }\n    };\n}\n");
            return w.mark(first, site.span.start, .start);
        }
        // Infer against the real caller types. @TypeOf does not execute the
        // expressions or retain any slices at mount.
        try w.write("    {\n");
        try pinState(w);
        try w.write("    try zui_snippet_");
        try w.copy(callee);
        try w.print("(zui_Thunk_{s}(@TypeOf(", .{site.name});
        try typeOperand(w, tuple, true);
        try w.write("))).run(.{ .state = zui_state");
        if (w.locals != null) try w.write(", .locals = zui_locals");
        try w.write(" }, ");
        try point(w, parent, before);
        try w.write(");\n");
    }
    try w.write("    }\n");
    try w.mark(first, site.span.start, .start);
}
