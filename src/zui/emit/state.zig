//! Emits the component's nominal data declarations separately from script functions.
const std = @import("std");
const src = @import("../source.zig");
const plan = @import("../plan.zig");
const output = @import("writer.zig");
const Writer = output.Writer;

pub fn declarations(w: *Writer, script: plan.Script) src.Error!void {
    try w.write(
        \\const zui_ui = @import("z_kit").native;
        \\const zui_g = @import("reactive_graph");
        \\
    );
    if (!script.has_props) try w.write("pub const Props = struct {};\n");
    try w.write("pub const State = struct { props: Props };\n");
    for (script.declarations) |decl| {
        switch (decl.kind) {
            .decl => try w.copy(decl.span),
            else => return w.source.unsupported(decl.span.start, "script declaration"),
        }
        if (w.pos.column != 1) try w.write("\n");
    }
    try w.write(
        \\const zui_Pin = zui_g.Arc(State);
        \\const zui_Slot = zui_g.ArenaItem(zui_Pin);
        \\fn zui_release(pin: *zui_Pin) void {
        \\    pin.deinit();
        \\}
        \\fn zui_init(owner: zui_g.Owner, props: Props) !zui_Slot {
        \\    const pin = try zui_Pin.new(owner.rt.allocator, .{ .props = props });
        \\    errdefer pin.deinit();
        \\    return zui_Slot.newWithDrop(owner, pin, zui_release);
        \\}
        \\const zui_Effect = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node };
        \\
    );
}

pub fn expression(w: *Writer, expr: plan.Expr) src.Error!void {
    try w.copy(expr.span);
    // Keep synthetic punctuation out of an authored line comment or multiline string.
    if (std.mem.indexOf(u8, expr.span.text(w.source), "//") != null or
        std.mem.indexOf(u8, expr.span.text(w.source), "\\\\") != null) try w.write("\n    ");
}

pub fn component(w: *Writer, _: output.Pass, site: plan.Site, _: plan.Component, _: []const u8, _: []const u8, _: output.Body) src.Error!void {
    return w.unsupported(site, "child component");
}
