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

/// GTK callbacks cannot return errors; a failed reactive write is logged, not hidden.
pub fn report(result: anyerror!void) void {
    result catch |err| std.log.err("maps: {t}", .{err});
}

/// Whether `adding` more bytes fit beside the `have` already there.
pub fn roomFor(have: usize, adding: usize, capacity: usize) bool {
    return have + adding <= capacity;
}

test "text fits by its bytes, so a short-looking paste into a full field is turned away" {
    // 21 times a three-character word and two characters more: 65 characters, 195 bytes.
    const note_bytes = 21 * "\u{6771}\u{4EAC}\u{99C5}".len + "\u{6771}\u{53E3}".len;
    try std.testing.expect(!roomFor(note_bytes, "\u{5165}\u{53E3}\u{FF1A}".len, 200));
    try std.testing.expect(roomFor(note_bytes, "ab".len, 200));
    try std.testing.expect(roomFor(195, 5, 200));
}
