//! The integrator owns exhaustive plan dispatch and stateless Document mount order.
const std = @import("std");
const ui = @import("z_kit").native;
const src = @import("../source.zig");
const plan = @import("../plan.zig");
const out = @import("writer.zig");
const state = @import("state.zig");
const listeners = @import("listeners.zig");
const blocks = @import("blocks.zig");
const Writer = out.Writer;

pub fn emit(s: *src.Source, module: plan.Module) src.Error!out.Output {
    var w = try Writer.init(s);
    try state.declarations(&w, module.script);
    try body(&w, .declarations, module.body, "zui_fragment", "null");
    if (singleWindow(module.body)) |window| {
        for (module.script.symbols) |symbol| {
            if (symbol.kind != .module and symbol.kind != .handler) continue;
            const name = symbol.name.text(s);
            if (std.mem.eql(u8, name, "mountRoot") or std.mem.eql(u8, name, "@\"mountRoot\""))
                return s.fail(symbol.name.start, "'mountRoot' is reserved for generated window components", .{});
        }
        try windowMount(&w, window);
    } else try fragmentMount(&w, module.body);
    return .{ .zig = w.code.items, .map = w.mappings.items };
}

// Snippet declarations emit no siblings. Other dynamic output must still
// use a fragment because there may be zero or multiple top-level nodes.
fn singleWindow(ops: plan.Body) ?plan.Op {
    var window: ?plan.Op = null;
    for (ops) |op| {
        if (op.data == .snippet) continue;
        if (window != null or op.data != .element or op.data.element.kind != .window) return null;
        window = op;
    }
    return window;
}

// A window is its own staging tree. Both entry points attach it only after
// the component has initialized, with Owner cleanup preceding node disposal.
fn windowMount(w: *Writer, window: plan.Op) src.Error!void {
    try w.write(
        \\pub fn mountRoot(zui_owner: zui_g.Owner, zui_doc: *zui_ui.Document, zui_props: Props) anyerror!void {
        \\    try zui_mountWindow(zui_owner, zui_doc, null, null, zui_props);
        \\}
        \\pub fn mount(zui_owner: zui_g.Owner, zui_doc: *zui_ui.Document, zui_parent: zui_ui.Node, zui_before: ?zui_ui.Node, zui_props: Props) anyerror!void {
        \\    try zui_mountWindow(zui_owner, zui_doc, zui_parent, zui_before, zui_props);
        \\}
        \\fn zui_mountWindow(zui_owner: zui_g.Owner, zui_doc: *zui_ui.Document, zui_parent: ?zui_ui.Node, zui_before: ?zui_ui.Node, zui_props: Props) anyerror!void {
        \\    var zui_stage: ?zui_ui.Node = null;
        \\    errdefer if (zui_stage) |zui_node| zui_doc.discardTree(zui_node);
        \\    errdefer zui_owner.deinit();
        \\    const zui_state = try zui_init(zui_owner, zui_props);
        \\    _ = &zui_state;
        \\
    );
    const first = w.pos;
    const name = window.site.name;
    try w.print("    const zui_{s} = try zui_doc.createElement(.window);\n    zui_stage = zui_{s};\n", .{ name, name });
    try w.mark(first, window.data.element.tag.start, .start);
    try contents(w, .mount, window.site, window.data.element);
    try w.print(
        \\    if (zui_parent) |zui_into|
        \\        try zui_doc.insert(zui_into, zui_{s}, zui_before)
        \\    else
        \\        try zui_doc.mount(zui_{s});
        \\}}
        \\
    , .{ name, name });
}

fn fragmentMount(w: *Writer, ops: plan.Body) src.Error!void {
    try w.write(
        \\pub fn mount(zui_owner: zui_g.Owner, zui_doc: *zui_ui.Document, zui_parent: zui_ui.Node, zui_before: ?zui_ui.Node, zui_props: Props) anyerror!void {
        \\    var zui_stage: ?zui_ui.Node = null;
        \\    defer if (zui_stage) |zui_node| zui_doc.discardTree(zui_node);
        \\    errdefer zui_owner.deinit();
        \\    const zui_fragment = try zui_doc.createFragment();
        \\    zui_stage = zui_fragment;
        \\    const zui_state = try zui_init(zui_owner, zui_props);
        \\    _ = &zui_state;
        \\
    );
    try body(w, .mount, ops, "zui_fragment", "null");
    try w.write("    try zui_doc.insert(zui_parent, zui_fragment, zui_before);\n");
    try w.write("}\n");
}

fn body(w: *Writer, pass: out.Pass, ops: plan.Body, parent: []const u8, before: []const u8) src.Error!void {
    for (ops) |op| {
        const site = op.site;
        switch (op.data) {
            .element => |e| {
                if (pass == .mount) {
                    const first = w.pos;
                    try w.print("    const zui_{s} = try zui_doc.createElement(.{f});\n", .{ site.name, std.zig.fmtId(@tagName(e.kind)) });
                    try insert(w, site, parent, before);
                    try w.mark(first, e.tag.start, .start);
                }
                try contents(w, pass, site, e);
            },
            .text, .effect_text, .text_run => {
                if (pass == .mount) {
                    const first = w.pos;
                    const bytes = if (op.data == .text) op.data.text.text(w.source) else "";
                    try w.print("    const zui_{s} = try zui_doc.createText(\"{f}\");\n", .{ site.name, std.zig.fmtString(bytes) });
                    try insert(w, site, parent, before);
                    try w.mark(first, site.span.start, .start);
                }
                if (op.data == .effect_text) try effect(w, pass, site, .{ .text = op.data.effect_text });
                if (op.data == .text_run) try effect(w, pass, site, .{ .parts = op.data.text_run });
            },
            .component => |component| try state.component(w, pass, site, component, parent, before, body),
            .if_block => |arms| try blocks.conditional(w, pass, site, arms, parent, before, body),
            .each_block => |each| try blocks.each(w, pass, site, each, parent, before, body),
            .snippet => |item| try blocks.snippet(w, pass, site, item, body),
            .render => |expr| try blocks.render(w, pass, site, expr, parent, before),
        }
    }
}

fn contents(w: *Writer, pass: out.Pass, site: plan.Site, e: plan.Element) src.Error!void {
    for (e.args) |arg| switch (arg) {
        .attr => |prop| if (pass == .mount) try attribute(w, site, prop),
        .effect_attr => |prop| try effect(w, pass, site, .{ .attr = prop }),
        .class => |classes| try effect(w, pass, site, .{ .classes = classes }),
        .event => |ev| try listeners.event(w, pass, site, ev),
        .bind_value,
        .bind_checked,
        .bind_group,
        .bind_open,
        .bind_position,
        .bind_selected_index,
        .bind_amount,
        .bind_this,
        => |binding| try listeners.binding(w, pass, site, binding),
    };
    const name = try std.fmt.allocPrint(w.source.arena, "zui_{s}", .{site.name});
    try body(w, pass, e.children, name, "null");
}

fn insert(w: *Writer, site: plan.Site, parent: []const u8, before: []const u8) src.Error!void {
    try w.print("    try (zui_rt.Mount{{ .owner = zui_owner, .doc = zui_doc, .parent = {s}, .before = {s} }}).insert(zui_{s});\n", .{ parent, before, site.name });
}

fn attribute(w: *Writer, site: plan.Site, prop: plan.Attribute) src.Error!void {
    const first = w.pos;
    try w.print("    try zui_doc.setAttribute(zui_{s}, .{f}, ", .{ site.name, std.zig.fmtId(@tagName(prop.key)) });
    switch (prop.value) {
        .flag => try w.write("true"),
        .literal => |span| {
            const bytes = span.text(w.source);
            switch (prop.key) {
                inline else => |key| switch (ui.AttributeValue(key)) {
                    []const u8 => try w.print("\"{f}\"", .{std.zig.fmtString(bytes)}),
                    bool => try w.copy(span),
                    u32 => try w.print("{d}", .{std.fmt.parseInt(u32, bytes, 10) catch unreachable}),
                    f64 => try w.print("{d}", .{std.fmt.parseFloat(f64, bytes) catch unreachable}),
                    else => try w.print(".{f}", .{std.zig.fmtId(bytes)}),
                },
            }
        },
        .expr => unreachable,
    }
    try w.write(");\n");
    try w.mark(first, prop.name.start, .start);
}

const Update = union(enum) { attr: plan.Attribute, text: plan.Expr, parts: []const plan.Value, classes: plan.Classes };

fn stringValue(w: *Writer, value: plan.Value) src.Error!void {
    switch (value) {
        .literal => |span| try w.print("\"{f}\"", .{std.zig.fmtString(span.text(w.source))}),
        .expr => |expr| try state.expression(w, expr),
        .flag => unreachable,
    }
}

fn effect(w: *Writer, pass: out.Pass, site: plan.Site, update: Update) src.Error!void {
    const name = switch (update) {
        .attr => |prop| @tagName(prop.key),
        .classes => "class",
        .text, .parts => "text",
    };
    const first = w.pos;
    const context = if (w.locals != null)
        try std.fmt.allocPrint(w.source.arena, "zui_Effect_{s}_{s}", .{ name, site.name })
    else
        "zui_Effect";
    if (pass == .mount) {
        try w.print("    _ = try zui_g.RenderEffect.new(zui_owner, {s}{{ .state = zui_state, .doc = zui_doc, .node = zui_{s}", .{ context, site.name });
        if (w.locals != null) try w.write(", .locals = zui_locals");
        try w.print(" }}, effect_{s}_{s});\n", .{ name, site.name });
    } else {
        if (w.locals) |frame| {
            try w.print("const {s} = struct {{ state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node, locals: {s} }};\n", .{ context, frame });
        }
        try w.print("fn effect_{s}_{s}(zui_ctx: {s}) anyerror!void {{\n", .{ name, site.name, context });
        if (w.locals != null) try w.write("    const zui_locals = zui_ctx.locals;\n    _ = &zui_locals;\n");
        try w.write(
            \\    const zui_pin = (zui_ctx.state.get() orelse return).clone();
            \\    defer zui_pin.deinit();
            \\    const props = zui_pin.get().props;
            \\    _ = &props;
            \\
        );
        var defs: plan.Constants = .{};
        const arena = w.source.arena;
        switch (update) {
            .attr => |prop| try defs.add(arena, prop.value.expr),
            .text => |expr| try defs.add(arena, expr),
            .parts => |parts| for (parts) |part| {
                if (part == .expr) try defs.add(arena, part.expr);
            },
            .classes => |classes| {
                if (classes.base) |base| {
                    if (base == .expr) try defs.add(arena, base.expr);
                }
                for (classes.toggles) |toggle| try defs.add(arena, toggle.target);
            },
        }
        try state.constants(w, defs.ordered.items, "    ", .{});
        switch (update) {
            .attr => |prop| {
                try w.print("    try zui_ctx.doc.setAttribute(zui_ctx.node, .{f}, ", .{std.zig.fmtId(name)});
                try state.expression(w, prop.value.expr);
            },
            .text => |expr| {
                try w.write("    try zui_ctx.doc.setText(zui_ctx.node, ");
                try state.expression(w, expr);
            },
            .parts => |parts| {
                try w.write("    try zui_rt.setCaption(zui_ctx.doc, zui_ctx.node, &.{ ");
                for (parts, 0..) |part, i| {
                    if (i != 0) try w.write(", ");
                    try stringValue(w, part);
                }
                try w.write(" }");
            },
            .classes => |classes| {
                try w.write("    try zui_rt.setClasses(zui_ctx.doc, zui_ctx.node, ");
                if (classes.base) |base| try stringValue(w, base) else try w.write("\"\"");
                try w.write(", &.{\n");
                for (classes.toggles) |toggle| {
                    const assignment = w.pos;
                    try w.print("        .{{ .name = \"{f}\", .enabled = ", .{std.zig.fmtString(toggle.name.text(w.source))});
                    try state.expression(w, toggle.target);
                    try w.write(" },\n");
                    try w.mark(assignment, toggle.target.span.start, .start);
                }
                try w.write("    }");
            },
        }
        try w.write(");\n}\n");
    }
    const origin = switch (update) {
        .attr => |prop| prop.value.expr.span,
        .text => |expr| expr.span,
        .classes => site.span,
        .parts => site.span,
    };
    try w.mark(first, origin.start, .start);
}
