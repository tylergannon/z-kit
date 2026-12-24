//! Runs the reactive executor from the GLib main loop.
//!
//! One persistent, non-recursive GSource. The executor's wake callback only pokes
//! the main context; work happens later in `dispatch`, never inside the signal
//! write that scheduled it. Each dispatch runs one bounded turn (`drain`), then
//! returns to the loop, so effects that reschedule themselves cannot starve input
//! or paint. Priority sits between input events and the frame clock, so effects
//! triggered by a drag finish before the frame that paints them.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");

pub const Bridge = struct {
    rt: *g.Runtime,
    source: *c.GSource,
    dispatches: u64 = 0,

    const Source = extern struct { base: c.GSource, bridge: *Bridge };

    var funcs: c.GSourceFuncs = .{
        .prepare = prepare,
        .check = check,
        .dispatch = dispatch,
        .finalize = null,
        .closure_callback = null,
        .closure_marshal = null,
    };

    /// `self` must stay at this address until `detach`.
    pub fn attach(self: *Bridge, rt: *g.Runtime) void {
        const source: *c.GSource = c.g_source_new(&funcs, @sizeOf(Source));
        const own: *Source = @ptrCast(@alignCast(source));
        own.bridge = self;
        self.* = .{ .rt = rt, .source = source };
        c.g_source_set_name(source, "reactive executor");
        c.g_source_set_priority(source, c.G_PRIORITY_HIGH_IDLE + 10);
        c.g_source_set_can_recurse(source, 0);
        _ = c.g_source_attach(source, null);
        rt.executor.setWake(self, wake);
    }

    pub fn detach(self: *Bridge) void {
        self.rt.executor.clearWake();
        c.g_source_destroy(self.source);
        c.g_source_unref(self.source);
    }

    fn wake(_: *Bridge) void {
        c.g_main_context_wakeup(null);
    }

    fn of(source: [*c]c.GSource) *Bridge {
        const own: *Source = @ptrCast(@alignCast(source));
        return own.bridge;
    }

    fn prepare(source: [*c]c.GSource, timeout: [*c]c.gint) callconv(.c) c.gboolean {
        if (timeout != null) timeout.* = -1;
        return @intFromBool(of(source).rt.executor.hasWork());
    }

    fn check(source: [*c]c.GSource) callconv(.c) c.gboolean {
        return @intFromBool(of(source).rt.executor.hasWork());
    }

    fn dispatch(source: [*c]c.GSource, _: c.GSourceFunc, _: c.gpointer) callconv(.c) c.gboolean {
        const self = of(source);
        self.dispatches += 1;
        self.rt.executor.drain() catch |err| std.log.err("reactive effect failed: {t}", .{err});
        return 1;
    }
};
