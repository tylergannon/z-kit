//! Owns GTK window lifetime when the Sheets shell opens or closes.
const std = @import("std");
const c = @import("c");
const Bridge = @import("gtk_support").Bridge;
const builtin = @import("builtin");
const App = @import("app.zig").App;

fn closeRequest(_: ?*c.GtkWindow, data: ?*anyopaque) callconv(.c) c.gboolean {
    c.g_main_loop_quit(@ptrCast(data));
    return 1;
}

pub fn main() !void {
    var debug: std.heap.DebugAllocator(.{}) = .init;
    const check_leaks = builtin.mode == .debug or builtin.mode == .safe;
    defer if (check_leaks and debug.deinit() == .leak) std.process.exit(1);
    const gpa = if (check_leaks) debug.allocator() else std.heap.smp_allocator;

    c.g_set_prgname("z-kit-sheets");
    if (c.gtk_init_check() == 0) return error.NoDisplay;
    var pool = std.Io.Threaded.init(gpa, .{ .concurrent_limit = .unlimited });
    defer pool.deinit();

    var bridge: Bridge = undefined;
    var app: App = undefined;
    try app.init(gpa, pool.io(), &bridge, Bridge.wakeFromPool, .{
        .max_cells = 2_000_000,
        .max_cell_bytes = 1 << 20,
        .max_content_bytes = 256 << 20,
        .max_history_bytes = 256 << 20,
        .max_import_bytes = 256 << 20,
    });
    defer {
        const stats = app.deinit();
        std.debug.print("Sheets exit: owners={d} effects={d} guards={d} nodes={d} tasks={d}\n", .{
            stats.owners, stats.effects, stats.guards, stats.nodes, stats.tasks,
        });
    }

    const display = c.gdk_display_get_default();
    const css = c.gtk_css_provider_new();
    defer c.g_object_unref(css);
    c.gtk_css_provider_load_from_string(css, @embedFile("ui/style.css"));
    c.gtk_style_context_add_provider_for_display(display, @ptrCast(css), c.GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
    defer c.gtk_style_context_remove_provider_for_display(display, @ptrCast(css));

    const loop = c.g_main_loop_new(null, 0);
    defer c.g_main_loop_unref(loop);
    const window: *c.GtkWindow = @ptrCast(c.gtk_window_new());
    defer c.gtk_window_destroy(window);
    c.gtk_window_set_title(window, "Z-Kit Sheets");
    c.gtk_window_set_default_size(window, 1000, 700);
    _ = c.g_signal_connect_data(window, "close-request", @ptrCast(&closeRequest), loop, null, 0);
    bridge.attach(&app.rt, &app.worker);
    defer bridge.detach();
    app.view.mount(window);
    c.gtk_window_present(window);
    c.g_main_loop_run(loop);
}

test {
    _ = @import("core_tests.zig");
    _ = @import("app.zig");
    _ = @import("ui/viewport.zig");
    _ = @import("ui/grid.zig");
    _ = @import("ui/editor.zig");
    _ = @import("ui/tests.zig");
}
