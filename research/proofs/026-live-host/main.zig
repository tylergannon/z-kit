// Single-threaded Linux GTK host and trial probes. One command in flight.
const std = @import("std");
const c = @import("gtk");
const api = @import("abi.zig");
const Engine = @import("engine.zig").Engine;
const Handle = @import("store").Handle(u16);

var engine: Engine = undefined;
var guests: [3]?*const api.Guest = @splat(null);
var window: *c.GtkWidget = undefined;
var button: *c.GtkWidget = undefined;
var label: *c.GtkWidget = undefined;
var original: struct {
    window: *c.GtkWidget,
    button: *c.GtkWidget,
    label: *c.GtkWidget,
    store: *anyopaque,
    left: Handle,
    right: Handle,
} = undefined;
var pending: u8 = 0;
var delayed_ticket: u32 = 0;
var first_ticket: u32 = 0;
var accepted: u32 = 0;
var dropped: u32 = 0;

fn require(ok: bool) void {
    if (!ok) @panic("host invariant failed");
}

fn connect(obj: anytype, name: [*:0]const u8, callback: anytype) void {
    _ = c.g_signal_connect_data(@ptrCast(obj), name, @ptrCast(callback), null, null, 0);
}

fn load() void {
    const index = engine.generation;
    var buf: [64]u8 = undefined;
    const path = std.mem.printSentinel(&buf, "./app_{d}.so", .{index + 1}, 0) catch unreachable;
    // Keep images mapped. Old counters remain readable by the observer.
    const image = c.dlopen(path.ptr, c.RTLD_LOCAL | c.RTLD_NOW) orelse @panic(std.mem.span(c.dlerror()));
    const entry: api.Entry = @ptrCast(c.dlsym(image, "zv_guest") orelse @panic("missing guest"));
    const guest = entry();
    for (guests[0..index]) |old| require(old.?.counts != guest.counts);
    tryInstall(guest);
    guests[index] = guest;
}

fn tryInstall(guest: *const api.Guest) void {
    engine.install(guest) catch |err| @panic(@errorName(err));
}

fn commit(tag: u8) void {
    require(pending == 0);
    const value = engine.flush() catch |err| @panic(@errorName(err));
    var buf: [32]u8 = undefined;
    const result = std.mem.printSentinel(&buf, "{d}", .{value}, 0) catch unreachable;
    c.gtk_label_set_text(@ptrCast(label), result.ptr);
    pending = tag;
    c.gtk_widget_queue_draw(window);
}

fn stats(i: usize) api.Counts {
    return if (guests[i]) |g| g.counts.* else .{};
}

fn painted(_: c.gpointer, _: c.gpointer) callconv(.c) void {
    if (pending == 0) return;
    require(window == original.window and button == original.button and label == original.label);
    require(original.store == @as(*anyopaque, &engine.store));
    require(std.meta.eql(original.left, engine.store.field("left")));
    require(std.meta.eql(original.right, engine.store.field("right")));
    for ([_]*c.GtkWidget{ window, button, label }) |widget| require(c.gtk_widget_get_mapped(widget) != 0);
    const a = stats(0);
    const b = stats(1);
    const back = stats(2);
    var buf: [512]u8 = undefined;
    const report = std.mem.print(&buf, "{c} {d} {d} {d} {s} {d} {d} {d} {d} {d} {d} {d} {d} {d} {d}\n", .{
        pending,               engine.generation,             original.left.get(), original.right.get(), c.gtk_label_get_text(@ptrCast(label)),
        engine.store.core.ran, engine.store.core.stats.edges, accepted,            dropped,              a.presses,
        a.evaluations,         b.presses,                     b.evaluations,       back.presses,         back.evaluations,
    }) catch unreachable;
    pending = 0;
    require(c.write(1, report.ptr, report.len) == report.len);
}

fn clicked(_: c.gpointer, _: c.gpointer) callconv(.c) void {
    require(engine.deliver(engine.generation));
    commit('k');
}

fn idle(_: c.gpointer) callconv(.c) c.gboolean {
    const ran = engine.deliver(delayed_ticket);
    if (ran) accepted += 1 else dropped += 1;
    commit(if (ran) 'd' else 'x');
    return 0;
}

fn schedule(ticket: u32) void {
    delayed_ticket = ticket;
    require(c.g_idle_add(&idle, null) != 0);
}

fn command(fd: c_int, _: c.GIOCondition, _: c.gpointer) callconv(.c) c.gboolean {
    var op: u8 = 0;
    if (c.read(fd, &op, 1) != 1 or op == 'q') {
        c.gtk_window_destroy(@ptrCast(window));
        return 0;
    }
    switch (op) {
        'l', 'r', 'L', 'R' => {
            const slot = if (op == 'l' or op == 'L') original.left else original.right;
            slot.set(slot.get() + 1);
            if (op == 'L' or op == 'R') {
                // Leave the woken old computation in the store queue and a
                // delayed press in GLib. Install before either can execute.
                require(engine.cell.?.queued);
                schedule(engine.generation);
                load();
            } else commit(op);
        },
        'd' => schedule(engine.generation),
        'z' => schedule(first_ticket),
        else => @panic("bad command"),
    }
    return 1;
}

fn activate(app: ?*c.GtkApplication, _: c.gpointer) callconv(.c) void {
    window = c.gtk_application_window_new(app).?;
    c.gtk_window_set_title(@ptrCast(window), "Live host");
    const root: *c.GtkBox = @ptrCast(c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 12));
    button = c.gtk_button_new_with_label("Apply").?;
    label = c.gtk_label_new(null).?;
    c.gtk_box_append(root, button);
    c.gtk_box_append(root, label);
    c.gtk_window_set_child(@ptrCast(window), @ptrCast(root));
    original = .{ .window = window, .button = button, .label = label, .store = &engine.store, .left = engine.store.field("left"), .right = engine.store.field("right") };
    connect(button, "clicked", &clicked);
    load();
    first_ticket = engine.generation;
    c.gtk_window_present(@ptrCast(window));
    _ = c.gtk_widget_grab_focus(button);
    connect(c.gtk_widget_get_frame_clock(window), "after-paint", &painted);
    require(c.g_unix_fd_add(0, c.G_IO_IN, &command, null) != 0);
    commit('i');
}

pub fn main() !void {
    engine.init(std.heap.page_allocator);
    defer engine.deinit();
    const app = c.gtk_application_new("dev.zkit.LiveHost", c.G_APPLICATION_NON_UNIQUE);
    defer c.g_object_unref(app);
    connect(app, "activate", &activate);
    if (c.g_application_run(@ptrCast(app), 0, null) != 0) return error.GtkFailed;
}
