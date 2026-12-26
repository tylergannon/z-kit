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
    const captures = switch (ev.handler) {
        .named => &.{},
        .deferred => |expr| try locals(w, expr),
    };
    if (pass == .mount) {
        // Capture handles, never a pointer into a row or the position at mount.
        if (captures.len != 0) {
            try w.write("    {\n        const zui_capture = .{ .state = zui_state");
            for (captures, 0..) |ref, i| {
                try w.print(", .v{d} = zui_locals.get(\"{f}\")", .{ i, std.zig.fmtString(ref.symbol.name.text(w.source)) });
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
            .deferred => |expr| try deferred(w, expr, captures, indent),
        }
        if (captures.len != 0) try w.write("        }\n    };\n");
        try w.write("}\n");
    }
    try w.mark(first, ev.name.start, .start);
}

fn localIndex(refs: []const plan.Reference, ref: plan.Reference) ?usize {
    for (refs, 0..) |other, i| if (ref.symbol.name.start == other.symbol.name.start) return i;
    return null;
}

fn locals(w: *Writer, expr: plan.Expr) src.Error![]const plan.Reference {
    var result: std.ArrayList(plan.Reference) = .empty;
    for (expr.refs) |ref| switch (ref.symbol.kind) {
        .item, .index, .parameter => if (localIndex(result.items, ref) == null) {
            try result.append(w.source.arena, ref);
        },
        else => {},
    };
    return result.items;
}

fn deferred(w: *Writer, expr: plan.Expr, captures: []const plan.Reference, indent: []const u8) src.Error!void {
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
    // Use expression context even for block and conditional handler bodies.
    try w.write(indent);
    try w.write("return ");
    var start = expr.span.start;
    var from: usize = 0;
    for (expr.refs, 0..) |ref, i| {
        const which = localIndex(captures, ref) orelse continue;
        try state.expression(w, .{ .span = .{ .start = start, .end = ref.token.start }, .refs = expr.refs[from..i] });
        const pos = w.pos;
        try w.print("zui_local_{d}", .{which});
        try w.mark(pos, ref.token.start, .start);
        start = ref.token.end;
        from = i + 1;
    }
    try state.expression(w, .{ .span = .{ .start = start, .end = expr.span.end }, .refs = expr.refs[from..] });
    try w.write(";\n");
}

pub fn binding(w: *Writer, pass: output.Pass, site: plan.Site, bind: plan.Binding) src.Error!void {
    if (pass != .mount) return;
    const first = w.pos;
    try w.write(
        \\    {
        \\        const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
        \\        defer zui_pin.deinit();
        \\        const props = zui_pin.get().props;
        \\        _ = &props;
        \\
    );
    const name = bind.name.text(w.source);
    if (std.mem.eql(u8, name, "this")) {
        try w.write("        ");
        try state.expression(w, bind.target);
        try w.print(" = zui_{s};\n", .{site.name});
    } else {
        const helper = if (std.mem.eql(u8, name, "value")) "bindValue" else "bindChecked";
        try w.print("        try zui_rt.{s}(zui_owner, zui_doc, zui_{s}, ", .{ helper, site.name });
        try state.expression(w, bind.target);
        try w.write(");\n");
    }
    try w.write("    }\n");
    try w.mark(first, bind.name.start, .start);
}
