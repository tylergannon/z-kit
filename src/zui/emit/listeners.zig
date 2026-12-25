//! Emits element event adapters with registration-owned contexts and Owner-scoped detachment.
const src = @import("../source.zig");
const plan = @import("../plan.zig");
const output = @import("writer.zig");
const Writer = output.Writer;

// This bootstrap targets the concrete Document until the shared runtime is linked.
fn prelude(w: *Writer) src.Error!void {
    try w.write(
        \\const zui_Listener = struct { owner: zui_g.Owner, state: zui_Slot };
        \\const zui_Detach = struct { doc: *zui_ui.Document, token: zui_ui.Listener, rt: *zui_g.Runtime };
        \\fn zui_drop(raw: ?*anyopaque) void {
        \\    const ctx: *zui_Listener = @ptrCast(@alignCast(raw.?));
        \\    ctx.owner.rt.allocator.destroy(ctx);
        \\}
        \\fn zui_detach(ctx: zui_Detach) void {
        \\    ctx.doc.removeEventListener(ctx.token) catch |err| {
        \\        if (err != error.DocumentStopped) ctx.rt.recordImmediateFailure(err);
        \\    };
        \\}
        \\fn zui_listen(owner: zui_g.Owner, state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node, kind: zui_ui.events.Kind, call: zui_ui.Callback) !void {
        \\    const ctx = try owner.rt.allocator.create(zui_Listener);
        \\    ctx.* = .{ .owner = owner, .state = state };
        \\    const token = doc.addEventListener(node, kind, call, ctx, zui_drop) catch |err| {
        \\        zui_drop(ctx);
        \\        return err;
        \\    };
        \\    const detach = zui_Detach{ .doc = doc, .token = token, .rt = owner.rt };
        \\    errdefer zui_detach(detach);
        \\    try owner.onCleanup(detach, zui_detach);
        \\}
        \\
    );
}

pub fn event(w: *Writer, pass: output.Pass, site: plan.Site, ev: plan.Event) src.Error!void {
    if (!w.has_listener_prelude) {
        try prelude(w);
        w.has_listener_prelude = true;
    }
    const first = w.pos;
    const name = ev.name.text(w.source);
    if (pass == .mount) {
        try w.print("    try zui_listen(zui_owner, zui_state, zui_doc, zui_{s}, .{s}, zui_{s}_{s});\n", .{ site.name, @tagName(ev.kind), name, site.name });
    } else {
        try w.print("fn zui_{s}_{s}(raw: ?*anyopaque, _: *zui_ui.Document, event: zui_ui.Event) anyerror!void {{\n", .{ name, site.name });
        try w.write(
            \\    const ctx = @as(*zui_Listener, @ptrCast(@alignCast(raw.?))).*;
            \\    if (!ctx.owner.isActive()) return;
            \\    const pin = (ctx.state.get() orelse return).clone();
            \\    defer pin.deinit();
            \\
        );
        try w.write("    try ");
        switch (ev.handler) {
            .named => |span| try w.copy(span),
            .deferred => |expr| return w.source.unsupported(expr.span.start, "deferred event statement"),
        }
        try w.write("(pin.get(), event);\n}\n");
    }
    try w.mark(first, ev.name.start, .start);
}

pub fn classes(w: *Writer, _: output.Pass, site: plan.Site, _: []const plan.Property) src.Error!void {
    return w.unsupported(site, "class");
}

pub fn binding(w: *Writer, _: output.Pass, site: plan.Site, _: plan.Binding) src.Error!void {
    return w.unsupported(site, "binding");
}
