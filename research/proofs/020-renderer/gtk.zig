const std = @import("std");
const sdk = @import("sdk");
const ui = @import("renderer.zig");
const App = @import("examples.zig").App;

const Native = opaque {};
extern fn zgtk_new(ctx: *anyopaque, dispatch: sdk.ZvDispatch) ?*Native;
extern fn zgtk_free(h: *Native) void;
extern fn zgtk_apply(ctx: ?*anyopaque, ops: [*c]const sdk.ZvOp, count: usize) callconv(.c) c_int;
extern fn zgtk_show(h: *Native, root: ui.Id) void;
extern fn zgtk_step(h: *Native) c_int;

const Window = struct {
    h: *Native,
    r: ui.Renderer,
    app: App,
    failure: ?anyerror = null,

    fn init(w: *Window, a: std.mem.Allocator) !void {
        const h = zgtk_new(w, dispatch) orelse return error.NoGtkDisplay;
        w.* = .{ .h = h, .r = .init(a, .{ .ctx = h, .apply_ops = zgtk_apply }), .app = undefined };
        errdefer w.deinit();
        try w.app.mount(&w.r);
        zgtk_show(h, w.app.root);
    }

    fn deinit(w: *Window) void {
        zgtk_free(w.h);
        w.r.deinit();
    }

    fn dispatch(ctx: ?*anyopaque, target: u32, name: [*c]const u8, value: [*c]const u8) callconv(.c) void {
        const w: *Window = @ptrCast(@alignCast(ctx.?));
        if (w.failure != null) return;
        w.app.send(.{ .target = target, .name = std.mem.span(name), .value = std.mem.span(value) }) catch |err| {
            w.failure = err;
        };
    }
};

pub fn main(init: std.process.Init) !void {
    var w: Window = undefined;
    try w.init(std.heap.c_allocator);
    defer w.deinit();
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len == 2 and std.mem.eql(u8, args[1], "--keyboard")) return keyboard(&w);
    while (zgtk_step(w.h) != 0) if (w.failure) |err| return err;
}

// headless.py sends real keys after the native entry has focus.
extern fn zgtk_cursor(*Native, Id) c_int;
fn keyboard(w: *Window) !void {
    const h = w.h;
    zgtk_frame(h);
    zgtk_select(h, w.app.entry, 0, 0);
    zgtk_frame(h);
    zgtk_click(h, w.app.increment);
    zgtk_click(h, w.app.toggle);
    zgtk_frame(h);
    const start = zgtk_events(h);
    std.debug.print("ready for keys\n", .{});
    while (zgtk_events(h) < start + 9) {
        if (zgtk_step(h) == 0) return error.Closed;
        if (w.failure) |err| return err;
    }
    zgtk_frame(h);
    for ([_]Id{ w.app.entry, w.app.preview }) |id| {
        if (!std.mem.eql(u8, "red xpear", std.mem.span(zgtk_text(h, id)))) return error.IncorrectText;
    }
    if (w.failure) |err| return err;
    if (zgtk_cursor(h, w.app.entry) != 5) return error.IncorrectCaret;
    std.debug.print("GTK keyboard passed (red xpear, cursor 5, preview matches)\n", .{});

    // A programmatic same-length substitution should leave the caret in place.
    const echoes = zgtk_echoes(h);
    try w.r.setAttribute(w.app.entry, "value", .{ .string = "RED XPEAR" });
    try w.r.commit();
    zgtk_frame(h);
    if (zgtk_events(h) != start + 9) return error.UnexpectedEdit;
    if (zgtk_cursor(h, w.app.entry) != 5 or
        !std.mem.eql(u8, "RED XPEAR", std.mem.span(zgtk_text(h, w.app.entry)))) return error.BadReplacement;
    std.debug.print("Programmatic uppercase replacement: cursor 5 -> {d}, suppressed {d} echoes\n", .{
        zgtk_cursor(h, w.app.entry), zgtk_echoes(h) - echoes,
    });

    // Control: same row and destination as the focused move test, but tell
    // the host to detach first. Report platform behaviour without requiring a bug.
    const row = w.app.rows[1];
    zgtk_type(h, row.field, "Fresh ", 0);
    zgtk_select(h, row.field, 1, 4);
    zgtk_frame(h);
    if (zgtk_focused(h, row.field) == 0 or zgtk_selected(h, row.field, 1, 4) == 0) return error.NoSelection;
    try w.r.remove(row.root);
    try w.r.insert(w.app.list, row.root, w.app.rows[0].root);
    try w.r.commit();
    zgtk_frame(h);
    if (zgtk_first(h, w.app.list) != row.root) return error.WrongOrder;
    std.debug.print("Control (remove then insert): focus = {}, selection = {}\n", .{
        zgtk_focused(h, row.field) != 0, zgtk_selected(h, row.field, 1, 4) != 0,
    });
}

const t = std.testing;
const Id = ui.Id;
extern fn zgtk_frame(*Native) void;
extern fn zgtk_events(*Native) c_uint;
extern fn zgtk_echoes(*Native) c_uint;
extern fn zgtk_batches(*Native) c_uint;
extern fn zgtk_widget(*Native, Id) ?*anyopaque;
extern fn zgtk_sensitive(*Native, Id) c_int;
extern fn zgtk_text(*Native, Id) [*:0]const u8;
extern fn zgtk_first(*Native, Id) Id;
extern fn zgtk_next(*Native, Id) Id;
extern fn zgtk_mapped(*Native, Id) c_int;
extern fn zgtk_click(*Native, Id) void;
extern fn zgtk_type(*Native, Id, [*:0]const u8, c_int) void;
extern fn zgtk_select(*Native, Id, c_int, c_int) void;
extern fn zgtk_focused(*Native, Id) c_int;
extern fn zgtk_selected(*Native, Id, c_int, c_int) c_int;

const Driver = struct {
    w: *Window,
    fn check(d: Driver, events: c_uint) !void {
        zgtk_frame(d.w.h);
        if (d.w.failure) |err| return err;
        try t.expectEqual(events + 1, zgtk_events(d.w.h));
        try t.expectEqual(events + 2, zgtk_batches(d.w.h)); // includes mount
    }
    pub fn click(d: Driver, id: Id) !void {
        const events = zgtk_events(d.w.h);
        zgtk_click(d.w.h, id);
        try d.check(events);
    }
    pub fn typeText(d: Driver, id: Id, value: [:0]const u8, pos: c_int) !void {
        const events = zgtk_events(d.w.h);
        zgtk_type(d.w.h, id, value, pos);
        try d.check(events);
    }
    pub fn text(d: Driver, id: Id, expected: []const u8) !void {
        try t.expectEqualStrings(expected, std.mem.span(zgtk_text(d.w.h, id)));
    }
    pub fn sensitive(d: Driver, id: Id, expected: bool) !void {
        try t.expectEqual(expected, zgtk_sensitive(d.w.h, id) != 0);
    }
    pub fn visible(d: Driver, id: Id, expected: bool) !void {
        try t.expectEqual(expected, zgtk_mapped(d.w.h, id) != 0);
    }
    pub fn identity(d: Driver, id: Id) *anyopaque {
        return zgtk_widget(d.w.h, id).?;
    }
    pub fn adjacent(d: Driver, id: Id, next: Id) !void {
        try t.expectEqual(next, zgtk_next(d.w.h, id));
    }
    pub fn children(d: Driver, id: Id, expected: []const Id) !void {
        var child = zgtk_first(d.w.h, id);
        for (expected) |key| {
            try t.expectEqual(key, child);
            child = zgtk_next(d.w.h, key);
        }
        try t.expectEqual(0, child);
    }
};

test "same five examples observed through GTK, one batch per event, no text echo" {
    var w: Window = undefined;
    try w.init(t.allocator);
    defer w.deinit();
    zgtk_frame(w.h);
    try t.expectEqual(1, zgtk_batches(w.h));
    const before = zgtk_echoes(w.h);
    try @import("scenario.zig").exercise(&w.app, Driver{ .w = &w });
    try t.expect(zgtk_echoes(w.h) > before);
}

test "reordering the focused row keeps widget, focus and selected text" {
    var w: Window = undefined;
    try w.init(t.allocator);
    defer w.deinit();
    const d = Driver{ .w = &w };
    const row = w.app.rows[1];
    zgtk_frame(w.h);
    try d.typeText(row.field, "Fresh ", 0);
    zgtk_select(w.h, row.field, 1, 4);
    zgtk_frame(w.h);
    try t.expect(zgtk_focused(w.h, row.field) != 0);
    try t.expect(zgtk_selected(w.h, row.field, 1, 4) != 0);
    const widget = d.identity(row.field);
    try d.click(row.move); // activate without giving the button focus
    try t.expectEqual(row.root, zgtk_first(w.h, w.app.list));
    try t.expectEqual(widget, d.identity(row.field));
    try d.text(row.field, "Fresh Wash apples");
    try t.expect(zgtk_focused(w.h, row.field) != 0);
    try t.expect(zgtk_selected(w.h, row.field, 1, 4) != 0);
}

test "native removal resets attributes and reparenting a detached child preserves identity" {
    var w: Window = undefined;
    try w.init(t.allocator);
    defer w.deinit();
    const r = &w.r;
    const d = Driver{ .w = &w };
    const field = w.app.rows[0].field;
    const widget = d.identity(field);
    const fragment = try r.createFragment();
    try r.insert(fragment, field, null);
    try r.removeAttribute(w.app.clear, "sensitive");
    try r.removeAttribute(field, "value");
    try r.commit();
    zgtk_frame(w.h);
    try d.visible(field, false);
    try d.sensitive(w.app.clear, true);
    try r.insert(w.app.rows[1].root, fragment, w.app.rows[1].field);
    try r.commit();
    zgtk_frame(w.h);
    try t.expectEqual(widget, d.identity(field));
    try d.visible(field, true);
    try d.text(field, "");
    try d.adjacent(field, w.app.rows[1].field);
    try t.expectEqual(0, zgtk_events(w.h));
}

test "a second direct child of a GTK button is rejected at commit" {
    var w: Window = undefined;
    try w.init(t.allocator);
    defer w.deinit();
    const extra = try w.r.createText("extra");
    try w.r.insert(w.app.increment, extra, null);
    try t.expectError(error.HostRejected, w.r.commit());
}

test "equal character counts preserve a selection even when byte lengths differ" {
    var w: Window = undefined;
    try w.init(t.allocator);
    defer w.deinit();
    const r = &w.r;
    const id = w.app.entry;
    zgtk_frame(w.h);
    try r.setAttribute(id, "value", .{ .string = "cafe" });
    try r.commit();
    zgtk_select(w.h, id, 1, 4);
    try r.setAttribute(id, "value", .{ .string = "café" });
    try r.commit();
    zgtk_frame(w.h);
    try t.expectEqualStrings("café", std.mem.span(zgtk_text(w.h, id)));
    try t.expect(zgtk_selected(w.h, id, 1, 4) != 0);
    try t.expectEqual(0, zgtk_events(w.h));
}
