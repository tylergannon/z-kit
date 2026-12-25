//! Small GTK conveniences shared by the views.
const std = @import("std");
const c = @import("c");

pub fn widget(p: anytype) *c.GtkWidget {
    return @ptrCast(@alignCast(p));
}

/// A handler as GTK wants it, whether it was passed as a function or as a pointer to one.
fn callback(handler: anytype) c.GCallback {
    return if (@typeInfo(@TypeOf(handler)) == .pointer) @ptrCast(handler) else @ptrCast(&handler);
}

/// Connects a C-ABI handler. GTK drops the connection when `instance` is finalized.
pub fn connect(instance: anytype, signal: [*:0]const u8, handler: anytype, data: ?*anyopaque) void {
    _ = c.g_signal_connect_data(@ptrCast(instance), signal, callback(handler), data, null, 0);
}

/// Signal connections whose callback data dies before the widgets might.
/// GTK can keep a closed view's widgets alive for a moment (pointer focus, a
/// pending frame), so the view disconnects everything before freeing itself.
pub const Connections = ConnectionsOf(24);

pub fn ConnectionsOf(comptime capacity: usize) type {
    return struct {
        items: [capacity]Item = undefined,
        len: usize = 0,

        const Self = @This();
        const Item = struct { instance: *c.GObject, id: c.gulong };

        pub fn connect(self: *Self, instance: anytype, signal: [*:0]const u8, handler: anytype, data: ?*anyopaque) void {
            if (self.len == self.items.len) @panic("ui.Connections is full; raise its capacity");
            const object: *c.GObject = @ptrCast(@alignCast(instance));
            const id = c.g_signal_connect_data(object, signal, callback(handler), data, null, 0);
            self.items[self.len] = .{ .instance = @ptrCast(@alignCast(c.g_object_ref(object))), .id = id };
            self.len += 1;
        }

        pub fn disconnectAll(self: *Self) void {
            for (self.items[0..self.len]) |item| {
                c.g_signal_handler_disconnect(item.instance, item.id);
                c.g_object_unref(item.instance);
            }
            self.len = 0;
        }
    };
}

pub fn addClass(w: *c.GtkWidget, name: [*:0]const u8) void {
    c.gtk_widget_add_css_class(w, name);
}

pub fn label(text: [*:0]const u8, class: ?[*:0]const u8) *c.GtkWidget {
    const w = widget(c.gtk_label_new(text));
    c.gtk_label_set_xalign(@ptrCast(w), 0);
    c.gtk_widget_set_halign(w, c.GTK_ALIGN_START);
    if (class) |name| addClass(w, name);
    return w;
}

pub fn box(orientation: c.GtkOrientation, spacing: c_int) *c.GtkWidget {
    return widget(c.gtk_box_new(orientation, spacing));
}

pub fn append(parent: *c.GtkWidget, child: *c.GtkWidget) void {
    c.gtk_box_append(@ptrCast(parent), child);
}

pub fn setText(w: *c.GtkWidget, text: []const u8) void {
    var buf: [1024]u8 = undefined;
    const n = @min(text.len, buf.len - 1);
    @memcpy(buf[0..n], text[0..n]);
    buf[n] = 0;
    c.gtk_label_set_text(@ptrCast(w), &buf);
}

pub fn setTextFmt(w: *c.GtkWidget, comptime fmt: []const u8, args: anytype) void {
    var buf: [1024]u8 = undefined;
    const text = std.mem.printSentinel(&buf, fmt, args, 0) catch return;
    c.gtk_label_set_text(@ptrCast(w), text.ptr);
}

pub fn a11yName(w: *c.GtkWidget, text: [*:0]const u8) void {
    c.gtk_accessible_update_property(@ptrCast(w), c.GTK_ACCESSIBLE_PROPERTY_LABEL, text, @as(c_int, -1));
}

/// GTK callbacks cannot return errors; a failed reactive write is logged, not hidden.
pub fn report(result: anyerror!void) void {
    result catch |err| std.log.err("maps: {t}", .{err});
}

/// Whether `adding` more bytes fit beside the `have` already there.
pub fn roomFor(have: usize, adding: usize, capacity: usize) bool {
    return have + adding <= capacity;
}

/// Holds a text field to what is kept of it, counted the way it is kept: in
/// bytes, not characters. Typing or pasting that would not fit whole is turned
/// away, with the field marked, so that nothing is ever cut off behind the user's back.
pub fn limitBytes(field: *c.GtkWidget, comptime capacity: usize) void {
    const Limit = struct {
        fn onInsert(editable: *c.GtkEditable, _: [*c]const u8, length: c_int, _: *c_int, _: ?*anyopaque) callconv(.c) void {
            const text = c.gtk_editable_get_text(editable);
            const have = std.mem.len(@as([*:0]const u8, text));
            const owner = c.gtk_widget_get_parent(widget(editable)) orelse widget(editable);
            if (roomFor(have, @intCast(@max(length, 0)), capacity)) {
                c.gtk_widget_remove_css_class(owner, "error");
                return;
            }
            c.g_signal_stop_emission_by_name(@ptrCast(editable), "insert-text");
            c.gtk_widget_add_css_class(owner, "error");
            c.gtk_widget_set_tooltip_text(owner, "No room for that: it would not fit whole, so nothing was added.");
            c.gtk_widget_error_bell(owner);
        }
        fn onDelete(editable: *c.GtkEditable, _: c_int, _: c_int, _: ?*anyopaque) callconv(.c) void {
            const owner = c.gtk_widget_get_parent(widget(editable)) orelse widget(editable);
            c.gtk_widget_remove_css_class(owner, "error");
            c.gtk_widget_set_tooltip_text(owner, null);
        }
    };
    const inner = c.gtk_editable_get_delegate(@ptrCast(@alignCast(field))) orelse return;
    connect(inner, "insert-text", Limit.onInsert, null);
    connect(inner, "delete-text", Limit.onDelete, null);
}

test "text fits by its bytes, so a short-looking paste into a full field is turned away" {
    // 21 times a three-character word and two characters more: 65 characters, 195 bytes.
    const note_bytes = 21 * "\u{6771}\u{4EAC}\u{99C5}".len + "\u{6771}\u{53E3}".len;
    try std.testing.expect(!roomFor(note_bytes, "\u{5165}\u{53E3}\u{FF1A}".len, 200));
    try std.testing.expect(roomFor(note_bytes, "ab".len, 200));
    try std.testing.expect(roomFor(195, 5, 200));
}
