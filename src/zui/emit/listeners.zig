//! Emits element event adapters with registration-owned contexts and Owner-scoped detachment.
const std = @import("std");
const src = @import("../source.zig");
const plan = @import("../plan.zig");
const output = @import("writer.zig");
const state = @import("state.zig");
const Writer = output.Writer;

pub fn event(w: *Writer, pass: output.Pass, site: plan.Site, ev: plan.Event) src.Error!void {
    const first = w.pos;
    const name = ev.name.text(w.source);
    var defs: plan.Constants = .{};
    if (ev.handler == .deferred) try defs.add(w.source.arena, ev.handler.deferred);
    const captures = switch (ev.handler) {
        .named => &.{},
        .deferred => |expr| try locals(w, expr, defs),
    };
    if (pass == .mount) {
        // Capture handles, never a pointer into a row or the position at mount.
        if (captures.len != 0) {
            try w.write("    {\n        const zui_capture = .{ .state = zui_state");
            for (captures, 0..) |ref, i| {
                try w.print(", .v{d} = ", .{i});
                try state.local(w, ref.symbol, "zui_locals");
            }
            try w.write(" };\n    ");
        }
        try w.print("    try zui_rt.listen(zui_owner, zui_doc, zui_{s}, .{f}, ", .{ site.name, std.zig.fmtId(@tagName(ev.kind)) });
        if (captures.len == 0) {
            try w.print("zui_state, zui_{s}_{s});\n", .{ name, site.name });
        } else {
            try w.print("zui_capture, zui_{s}_{s}(@TypeOf(zui_capture)).call);\n    }}\n", .{ name, site.name });
        }
    } else {
        if (captures.len == 0) {
            try w.print("fn zui_{s}_{s}(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {{\n", .{ name, site.name });
        } else {
            try w.print("fn zui_{s}_{s}(comptime zui_Context: type) type {{\n", .{ name, site.name });
            try w.write(
                \\    return struct {
                \\        fn call(zui_capture: zui_Context, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
                \\            const zui_state = zui_capture.state;
                \\
            );
        }
        const indent = if (captures.len == 0) "    " else "            ";
        try w.print("{s}const zui_pin = (zui_state.get() orelse return).clone();\n{s}defer zui_pin.deinit();\n", .{ indent, indent });
        switch (ev.handler) {
            .named => |span| {
                try w.write("    try ");
                try w.copy(span);
                try w.write("(zui_pin.get(), zui_event);\n");
            },
            .deferred => |expr| try deferred(w, expr, defs, captures, indent),
        }
        if (captures.len != 0) try w.write("        }\n    };\n");
        try w.write("}\n");
    }
    try w.mark(first, ev.name.start, .start);
}

fn locals(w: *Writer, expr: plan.Expr, defs: plan.Constants) src.Error![]const plan.Reference {
    var result: std.ArrayList(plan.Reference) = .empty;
    for (defs.ordered.items) |sym| try addLocals(w, &result, sym.initializer.?.*);
    try addLocals(w, &result, expr);
    return result.items;
}

fn addLocals(w: *Writer, result: *std.ArrayList(plan.Reference), expr: plan.Expr) src.Error!void {
    for (expr.refs) |ref| switch (ref.symbol.kind) {
        .item, .index, .parameter => if (state.localIndex(result.items, ref) == null) {
            try result.append(w.source.arena, ref);
        },
        else => {},
    };
}

fn deferred(w: *Writer, expr: plan.Expr, defs: plan.Constants, captures: []const plan.Reference, indent: []const u8) src.Error!void {
    try w.print("{s}const props = zui_pin.get().props;\n{s}_ = &props;\n", .{ indent, indent });
    try w.print("{s}const event = zui_event;\n{s}_ = &event;\n", .{ indent, indent });
    // Resolve each live row signal once at dispatch. A stale row skips the
    // handler, but the same errors from user code must still reach Document.
    for (captures, 0..) |ref, i| {
        const start = w.pos;
        try w.print("{s}const zui_local_{d} = zui_capture.v{d}", .{ indent, i, i });
        if (ref.symbol.kind != .parameter) {
            try w.write(".getUntracked() catch |zui_err| switch (@as(anyerror, zui_err)) { error.Absent, error.Disposed => return, else => return zui_err }");
        }
        try w.write(";\n");
        try w.mark(start, ref.token.start, .start);
    }
    try state.constants(w, defs.ordered.items, indent, .{ .captures = captures });
    try w.print("{s}return ", .{indent});
    try state.emitExpression(w, expr, .{ .captures = captures });
    try w.write(";\n");
}

// Only handles cross the mount boundary. In particular, a keyed row can
// publish another choice without remounting its listener.
fn choiceEvaluator(w: *Writer, site: plan.Site, choice: plan.Expr, defs: plan.Constants, captures: []const plan.Reference) src.Error!void {
    const first = w.pos;
    try w.print("const zui_Choice_{s} = struct {{ state: zui_Slot", .{site.name});
    for (captures, 0..) |ref, i| {
        try w.print(", v{d}: @TypeOf(@as({s}, undefined).get(\"{f}\"))", .{ i, ref.symbol.frame orelse w.locals.?, std.zig.fmtString(ref.symbol.name.text(w.source)) });
    }
    try w.write(" };\n");
    try w.print("fn zui_choice_{s}(zui_ctx: zui_Choice_{s}, comptime zui_Value: type, comptime zui_tracked: bool) anyerror!zui_Value {{\n", .{ site.name, site.name });
    try w.write(
        \\    const zui_pin = (zui_ctx.state.get() orelse return error.Disposed).clone();
        \\    defer zui_pin.deinit();
        \\    const props = zui_pin.get().props;
        \\    _ = &props;
        \\    const zui_runtime = zui_ctx.state.rt;
        \\    const zui_observer = zui_runtime.observer;
        \\    if (!zui_tracked) zui_runtime.observer = null;
        \\    defer if (!zui_tracked) { zui_runtime.observer = zui_observer; };
        \\
    );
    for (captures, 0..) |ref, i| {
        const start = w.pos;
        try w.print("    const zui_local_{d} = ", .{i});
        if (ref.symbol.kind == .parameter) {
            try w.print("zui_ctx.v{d};\n", .{i});
        } else {
            try w.print("try if (zui_tracked) zui_ctx.v{d}.get() else zui_ctx.v{d}.getUntracked();\n", .{ i, i });
        }
        try w.mark(start, ref.token.start, .start);
    }
    try state.constants(w, defs.ordered.items, "    ", .{ .captures = captures });
    try w.write("    return @as(zui_Value, ");
    try state.emitExpression(w, choice, .{ .captures = captures });
    try w.write(");\n}\n");
    try w.mark(first, choice.span.start, .start);
}

// Evaluate the target once. Keep the primary error in the generated
// module so it resolves to the target expression in the template.
fn checkedTarget(w: *Writer, bind: plan.Binding) src.Error!void {
    try w.write("        const zui_target = ");
    try state.expression(w, bind.target);
    try w.write(";\n");
    const check = w.pos;
    if (bind.choice != null) {
        try w.write("        if (comptime zui_rt.groupTargetHasPointers(@TypeOf(zui_target))) @compileError(\"bind:group requires a value type without pointers\");\n");
    } else {
        try w.print("        if (comptime zui_rt.scalarBindError(@TypeOf(zui_target), .{s})) |zui_message| @compileError(zui_message);\n", .{bind.name.text(w.source)});
    }
    try w.mark(check, bind.target.span.start, .start);
}

pub fn binding(w: *Writer, pass: output.Pass, site: plan.Site, bind: plan.Binding) src.Error!void {
    var choices: plan.Constants = .{};
    const captures: []const plan.Reference = if (bind.choice) |choice| blk: {
        try choices.add(w.source.arena, choice);
        break :blk try locals(w, choice, choices);
    } else &.{};
    if (pass == .declarations) {
        if (bind.choice) |choice| try choiceEvaluator(w, site, choice, choices, captures);
        return;
    }
    const first = w.pos;
    try w.write(
        \\    {
        \\        const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
        \\        defer zui_pin.deinit();
        \\        const props = zui_pin.get().props;
        \\        _ = &props;
        \\
    );
    var defs: plan.Constants = .{};
    try defs.add(w.source.arena, bind.target);
    try state.constants(w, defs.ordered.items, "        ", .{});
    const name = bind.name.text(w.source);
    if (std.mem.eql(u8, name, "this")) {
        try w.write("        ");
        try state.expression(w, bind.target);
        try w.print(" = zui_{s};\n", .{site.name});
    } else if (bind.choice != null) {
        try checkedTarget(w, bind);
        try w.print("        const zui_choice_ctx = zui_Choice_{s}{{ .state = zui_state", .{site.name});
        for (captures, 0..) |ref, i| {
            try w.print(", .v{d} = ", .{i});
            try state.local(w, ref.symbol, "zui_locals");
        }
        try w.write(" };\n");
        try w.print("        try zui_rt.bindGroup(zui_owner, zui_doc, zui_{s}, zui_target, zui_choice_ctx, zui_choice_{s});\n", .{ site.name, site.name });
    } else {
        const kind = std.meta.stringToEnum(enum { value, checked, open, position, selected_index, amount }, name).?;
        const helper = switch (kind) {
            .value => "bindValue",
            .checked => "bindChecked",
            .open => "bindOpen",
            .position => "bindPosition",
            .selected_index => "bindSelectedIndex",
            .amount => "bindAmount",
        };
        const scalar = kind != .value and kind != .checked;
        if (scalar) try checkedTarget(w, bind);
        try w.print("        try zui_rt.{s}(zui_owner, zui_doc, zui_{s}, ", .{ helper, site.name });
        if (scalar) try w.write("zui_target") else try state.expression(w, bind.target);
        try w.write(");\n");
    }
    try w.write("    }\n");
    try w.mark(first, bind.name.start, .start);
}
