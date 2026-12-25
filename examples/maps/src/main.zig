//! Z-Kit Maps: an offline neighbourhood map of downtown Portland for GTK 4.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const mapdata = @import("mapdata.zig");
const state = @import("state.zig");
const Bridge = @import("bridge.zig").Bridge;
const Clock = @import("clock.zig").Clock;
const Session = @import("persist.zig").Session;
const Shell = @import("shell.zig").Shell;
const trip_file = @import("trip_file.zig");

fn onCloseRequest(_: ?*c.GtkWindow, data: ?*anyopaque) callconv(.c) c.gboolean {
    c.g_main_loop_quit(@ptrCast(data));
    return 1; // main() tears the window down in order
}

pub fn main() !void {
    var debug: std.heap.DebugAllocator(.{}) = .init;
    defer if (debug.deinit() == .leak) std.process.exit(1);
    const gpa = debug.allocator();

    c.g_set_prgname("z-kit-maps");
    if (c.gtk_init_check() == 0) {
        std.log.err("could not open a display", .{});
        return error.NoDisplay;
    }

    var map = try mapdata.Map.load(gpa, mapdata.Map.embedded);
    defer map.deinit();
    var rt = g.Runtime.init(gpa);
    defer rt.deinit();
    var bridge: Bridge = undefined;
    bridge.attach(&rt);
    defer bridge.detach();

    var app: state.App = undefined;
    try app.init(&rt, &map);
    var app_open = true;
    defer if (app_open) app.deinit();
    var session = Session.init(&app);
    const camera = try session.restore();
    // The saved trip, if there is one, is what you were planning last time.
    if (trip_file.defaultPath()) |path| {
        defer c.g_free(path);
        if (trip_file.load(path)) |saved| try app.trips.open(saved) else |err| switch (err) {
            error.NoFile => {},
            else => std.log.warn("the saved trip was not opened: {t}", .{err}),
        }
    }
    var clock: Clock = undefined;
    try clock.start(&app);

    const shell = try Shell.create(gpa, &app, camera);
    try session.watch();

    const loop = c.g_main_loop_new(null, 0);
    defer c.g_main_loop_unref(loop);
    _ = c.g_signal_connect_data(shell.window, "close-request", @ptrCast(&onCloseRequest), loop, null, 0);
    // Keys go to the map first, so + and the arrows work straight away. Named before the
    // window shows, so no text box is focused, and its text selected, even for a moment.
    c.gtk_window_set_focus(@ptrCast(shell.window), shell.main.area);
    c.gtk_window_present(@ptrCast(shell.window));
    _ = c.gtk_widget_grab_focus(shell.main.area);
    c.g_main_loop_run(loop);

    // Teardown order: save, stop every effect, then widgets, then the state they pointed at.
    session.deinit();
    clock.deinit();
    shell.closeViews();
    app.deinit();
    app_open = false;
    shell.destroy();
    try rt.executor.runUntilIdle();
    if (c.g_getenv("ZKIT_MAPS_STATS") != null) {
        std.debug.print("reactive stats at exit: owners={d} effects={d} guards={d} nodes={d} tasks={d}; executor dispatches={d}, {d} ms in effects\n", .{
            rt.stats.owners, rt.stats.effects, rt.stats.guards, rt.stats.nodes, rt.stats.tasks, bridge.dispatches, @divTrunc(bridge.micros, 1000),
        });
    }
}

test {
    _ = @import("geo.zig");
    _ = @import("hours.zig");
    _ = @import("clock.zig");
    _ = @import("mapdata.zig");
    _ = @import("state.zig");
    _ = @import("pins.zig");
    _ = @import("shell.zig");
    _ = @import("trip.zig");
    _ = @import("trip_panel.zig");
    _ = g;
}
