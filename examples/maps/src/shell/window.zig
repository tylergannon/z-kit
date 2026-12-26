//! The one document Maps is written in, and the GTK window that shows it.
//!
//! What only GTK's own window can say or do is asked for here, so the parts of
//! the app need no widget of the document's: they name elements by their ids.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const native = @import("z_kit").native;
const zui = @import("zui_rt");
const ui = @import("../ui.zig");

/// What a `<surface>` shows. `create` gives a widget that draws itself.
pub const Surface = extern struct {
    create: *const fn (?*anyopaque, native.sdk.Ref, [*:0]const u8, *?*anyopaque) callconv(.c) ?*c.GtkWidget,
    destroy: ?*const fn (?*anyopaque, ?*anyopaque) callconv(.c) void = null,
    context: ?*anyopaque = null,

    /// A widget its owner has made already and keeps.
    pub fn of(widget: *c.GtkWidget) Surface {
        return .{ .context = widget, .create = hand };
    }

    fn hand(widget: ?*anyopaque, _: native.sdk.Ref, _: [*:0]const u8, _: *?*anyopaque) callconv(.c) ?*c.GtkWidget {
        return @ptrCast(@alignCast(widget));
    }
};

const Host = opaque {};
extern fn zv_gtk_new(u32, *const fn (?*anyopaque, u32, *const native.sdk.Input) callconv(.c) c_int, ?*anyopaque, [*:0]const u8, c_int, c_int) ?*Host;
extern fn zv_gtk_register_surface(*Host, [*:0]const u8, Surface) void;
extern fn zv_gtk_root(*Host) ?*c.GtkWidget;
extern fn zv_gtk_present(*Host) void;
extern fn zv_gtk_run(*Host) void;
extern fn zv_gtk_free(*Host) void;
extern fn zv_gtk_apply(?*anyopaque, u32, [*]const native.sdk.Op, usize) c_int;

/// Keep it at one address from `open` to `close`.
pub const Window = struct {
    doc: native.Document,
    host: ?*Host = null,

    pub fn open(self: *Window, rt: *g.Runtime) !void {
        self.* = .{ .doc = .init(rt.allocator) };
        errdefer self.doc.deinit();
        self.doc.hooks = zui.hooksWithReport(rt, ui.report);
        const host = zv_gtk_new(native.sdk.version, input, self, "Maps", 1280, 800) orelse return error.NoGtkDisplay;
        errdefer zv_gtk_free(host);
        try self.doc.bind(.{ .context = host, .apply = zv_gtk_apply });
        self.host = host;
    }

    /// Close the scopes that write to the document first.
    pub fn close(self: *Window) void {
        if (self.host) |host| zv_gtk_free(host);
        self.host = null;
        self.doc.deinit();
    }

    /// Before the batch that shows the first surface of this kind.
    pub fn register(self: *Window, kind: [*:0]const u8, surface: Surface) void {
        zv_gtk_register_surface(self.host.?, kind, surface);
    }

    /// GTK's own window. There is none until the document is committed.
    pub fn gtk(self: *Window) ?*c.GtkWindow {
        return @ptrCast(@alignCast(zv_gtk_root(self.host orelse return null)));
    }

    pub fn present(self: *Window) void {
        zv_gtk_present(self.host.?);
    }

    /// Until the window is closed.
    pub fn run(self: *Window) void {
        zv_gtk_run(self.host.?);
    }

    /// Runs what waits and sends its changes, so that they are in the frame about to be painted.
    pub fn flush(self: *Window, rt: *g.Runtime) !void {
        try zui.settle(rt);
        try self.doc.commitPending();
    }

    /// Nothing is done for an element that is not there.
    pub fn perform(self: *Window, id: []const u8, command: native.sdk.Command) !void {
        if (self.doc.getElementById(id)) |node| try self.doc.perform(node, command);
    }

    pub fn copy(self: *Window, text: [*:0]const u8) void {
        c.gdk_clipboard_set_text(c.gtk_widget_get_clipboard(ui.widget(self.gtk() orelse return)), text);
    }

    /// Whether the keyboard is on something inside an element of this class.
    pub fn focusIn(self: *Window, class: [*:0]const u8) bool {
        var at: ?*c.GtkWidget = c.gtk_window_get_focus(self.gtk() orelse return false);
        while (at) |widget| : (at = c.gtk_widget_get_parent(widget)) {
            if (c.gtk_widget_has_css_class(widget, class) != 0) return true;
        }
        return false;
    }

    /// Whether the keyboard is on the same side of a split as this widget.
    pub fn focusOnSide(self: *Window, inside: *c.GtkWidget) bool {
        const focus = c.gtk_window_get_focus(self.gtk() orelse return false) orelse return false;
        const split = c.gtk_widget_get_ancestor(inside, c.gtk_paned_get_type()) orelse return false;
        var side = inside;
        while (c.gtk_widget_get_parent(side)) |parent| : (side = parent) if (parent == split) break;
        return focus == side or c.gtk_widget_is_ancestor(focus, side) != 0;
    }

    /// Before what has the keyboard goes, while GTK can still follow it through the containers around it.
    pub fn dropFocus(self: *Window) void {
        c.gtk_window_set_focus(self.gtk() orelse return, null);
    }

    fn input(raw: ?*anyopaque, version: u32, event: *const native.sdk.Input) callconv(.c) c_int {
        if (version != native.sdk.version) return @backingInt(native.sdk.Answer.stop);
        const self: *Window = @ptrCast(@alignCast(raw.?));
        const answer = self.doc.answer(event);
        if (answer == .stop) if (self.doc.failure) |err| std.log.err("Maps input failed: {t}", .{err});
        return @backingInt(answer);
    }
};
