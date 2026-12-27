//! Its own file so the GTK widget class is written once and knows nothing of maps.
//!
//! A bare GTK widget whose picture is built from GPU nodes by its host.
//!
//! `GtkDrawingArea` hands out one window-sized Cairo picture that is uploaded
//! to the GPU afresh every frame. This widget instead lets the map view put
//! textures straight into the frame's snapshot, so a frame costs the GPU a few
//! rectangles and the CPU almost nothing.
const c = @import("c");

pub const Host = struct {
    ctx: *anyopaque,
    /// Builds the frame. `w` and `h` are the widget's size in window units.
    snapshot: *const fn (ctx: *anyopaque, snapshot: *c.GtkSnapshot, w: f32, h: f32) void,
    resized: *const fn (ctx: *anyopaque, w: f32, h: f32) void,
};

const Canvas = extern struct {
    parent: c.GtkWidget,
    /// Null once the host has gone; GTK can keep the widget a moment longer.
    host: ?*const Host,
};

var type_id: c.GType = 0;

fn classInit(class: c.gpointer, _: c.gpointer) callconv(.c) void {
    const widget_class: *c.GtkWidgetClass = @ptrCast(@alignCast(class));
    widget_class.snapshot = onSnapshot;
    widget_class.size_allocate = onAllocate;
}

fn instanceInit(instance: [*c]c.GTypeInstance, _: c.gpointer) callconv(.c) void {
    const self: *Canvas = @ptrCast(@alignCast(instance));
    self.host = null;
}

fn getType() c.GType {
    if (type_id == 0) {
        type_id = c.g_type_register_static_simple(c.gtk_widget_get_type(), "ZkMapCanvas", @sizeOf(c.GtkWidgetClass), classInit, @sizeOf(Canvas), instanceInit, 0);
    }
    return type_id;
}

fn onSnapshot(widget: [*c]c.GtkWidget, snapshot: ?*c.GtkSnapshot) callconv(.c) void {
    const self: *Canvas = @ptrCast(@alignCast(widget));
    const host = self.host orelse return;
    const w: f32 = @floatFromInt(c.gtk_widget_get_width(widget));
    const h: f32 = @floatFromInt(c.gtk_widget_get_height(widget));
    if (w < 1 or h < 1) return;
    // Nothing the host draws may spill over its neighbours.
    const bounds: c.graphene_rect_t = .{ .origin = .{ .x = 0, .y = 0 }, .size = .{ .width = w, .height = h } };
    c.gtk_snapshot_push_clip(snapshot, &bounds);
    host.snapshot(host.ctx, snapshot.?, w, h);
    c.gtk_snapshot_pop(snapshot);
}

fn onAllocate(widget: [*c]c.GtkWidget, w: c_int, h: c_int, _: c_int) callconv(.c) void {
    const self: *Canvas = @ptrCast(@alignCast(widget));
    const host = self.host orelse return;
    host.resized(host.ctx, @floatFromInt(w), @floatFromInt(h));
}

/// A new canvas. `host` must stay at its address until `detach`.
pub fn new(host: *const Host) *c.GtkWidget {
    const widget: *c.GtkWidget = @ptrCast(@alignCast(c.g_object_new(getType(), null)));
    const self: *Canvas = @ptrCast(@alignCast(widget));
    self.host = host;
    return widget;
}

/// Cuts the widget off from its host, which may then be freed.
pub fn detach(widget: *c.GtkWidget) void {
    const self: *Canvas = @ptrCast(@alignCast(widget));
    self.host = null;
}

/// Device pixels per window unit, so cached tiles are as sharp as direct drawing.
pub fn scale(area: *c.GtkWidget) f64 {
    const native = c.gtk_widget_get_native(area) orelse return 1;
    const surface = c.gtk_native_get_surface(native) orelse return 1;
    return c.gdk_surface_get_scale(surface);
}
