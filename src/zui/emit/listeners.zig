//! Emits element event adapters with registration-owned contexts and Owner-scoped detachment.
const src = @import("../source.zig");
const plan = @import("../plan.zig");
const output = @import("writer.zig");
const Writer = output.Writer;

pub fn event(w: *Writer, pass: output.Pass, site: plan.Site, ev: plan.Event) src.Error!void {
    const first = w.pos;
    const name = ev.name.text(w.source);
    if (pass == .mount) {
        // Register on the element itself. Document owns propagation, including target-only focus and blur.
        try w.print("    try zui_rt.listen(zui_owner, zui_doc, zui_{s}, .{s}, zui_state, zui_{s}_{s});\n", .{
            site.name, @tagName(ev.kind), name, site.name,
        });
    } else {
        try w.print("fn zui_{s}_{s}(zui_state: zui_Slot, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {{\n", .{ name, site.name });
        try w.write(
            \\    const zui_pin = (zui_state.get() orelse return).clone();
            \\    defer zui_pin.deinit();
            \\
        );
        try w.write("    try ");
        switch (ev.handler) {
            .named => |span| try w.copy(span),
            .deferred => |expr| return w.source.unsupported(expr.span.start, "deferred event statement"),
        }
        try w.write("(zui_pin.get(), zui_event);\n}\n");
    }
    try w.mark(first, ev.name.start, .start);
}

pub fn binding(w: *Writer, _: output.Pass, site: plan.Site, _: plan.Binding) src.Error!void {
    return w.unsupported(site, "binding");
}
