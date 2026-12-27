//! Owns GLib dispatch policy for hosts that drive the reactive worker pump.
//!
//! Worker threads never touch the graph. A finished job only wakes the main
//! context; `dispatch` then pumps the worker, which queues each result as an
//! executor task on this thread.
//!
//! One persistent, non-recursive GSource. The executor's wake callback only pokes
//! the main context; work happens later in `dispatch`, never inside the signal
//! write that scheduled it. Each dispatch runs one bounded turn (`drain`), then
//! returns to the loop, so effects that reschedule themselves cannot starve input
//! or paint. Priority normally sits between input events and the frame clock, so
//! effects triggered by a drag finish before the frame that paints them. If a turn
//! leaves work behind, the source steps just below the frame clock until the queue
//! is empty, so a backlog can never hold back a repaint.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");

/// Most effects and deliveries run in one turn of the main loop before it gets to draw.
const max_tasks_per_turn = 2048;

pub const Bridge = struct {
    pub const AfterTurn = struct {
        context: *anyopaque,
        run: *const fn (*anyopaque) anyerror!void,
    };

    rt: *g.Runtime,
    worker: *g.Worker,
    source: *c.GSource,
    /// Optional hook run at the end of each dispatch turn (e.g. flushing a UI Document).
    after_turn: ?AfterTurn = null,
    dispatches: u64 = 0,
    /// Time spent running effects, for the stats line.
    micros: i64 = 0,

    /// Ahead of GDK's frame clock (GDK_PRIORITY_REDRAW is G_PRIORITY_HIGH_IDLE + 20).
    const eager = c.G_PRIORITY_HIGH_IDLE + 10;
    /// Just behind the frame clock.
    const yielding = c.G_PRIORITY_HIGH_IDLE + 21;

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
    pub fn attach(self: *Bridge, rt: *g.Runtime, worker: *g.Worker) void {
        const source: *c.GSource = c.g_source_new(&funcs, @sizeOf(Source));
        const own: *Source = @ptrCast(@alignCast(source));
        own.bridge = self;
        self.* = .{ .rt = rt, .worker = worker, .source = source };
        c.g_source_set_name(source, "reactive executor");
        c.g_source_set_priority(source, eager);
        c.g_source_set_can_recurse(source, 0);
        _ = c.g_source_attach(source, null);
        rt.executor.setWake(self, wake);
    }

    /// Maps installs this bridge as its worker's wake context.
    pub fn fromWorker(worker: *g.Worker) *Bridge {
        std.debug.assert(worker.wake == &wakeFromPool);
        return @ptrCast(@alignCast(worker.host));
    }

    /// Registers a typed callback invoked after each executor turn.
    pub fn setAfterTurn(self: *Bridge, context: anytype, comptime run: fn (@TypeOf(context)) anyerror!void) void {
        self.after_turn = .{
            .context = context,
            .run = struct {
                fn call(ptr: *anyopaque) anyerror!void {
                    return run(@ptrCast(@alignCast(ptr)));
                }
            }.call,
        };
    }

    pub fn clearAfterTurn(self: *Bridge) void {
        self.after_turn = null;
    }

    pub fn runAfterTurn(self: *Bridge) !void {
        if (self.after_turn) |hook| try hook.run(hook.context);
    }

    pub fn detach(self: *Bridge) void {
        self.rt.executor.clearWake();
        c.g_source_destroy(self.source);
        c.g_source_unref(self.source);
    }

    fn wake(_: *Bridge) void {
        c.g_main_context_wakeup(null);
    }

    /// The worker's wake hook. Called from pool threads, so it only pokes the loop.
    pub fn wakeFromPool(_: *anyopaque) void {
        c.g_main_context_wakeup(null);
    }

    fn hasWork(self: *Bridge) bool {
        return self.worker.hasWork() or self.rt.executor.hasWork();
    }

    fn of(source: [*c]c.GSource) *Bridge {
        const own: *Source = @ptrCast(@alignCast(source));
        return own.bridge;
    }

    fn prepare(source: [*c]c.GSource, timeout: [*c]c.gint) callconv(.c) c.gboolean {
        if (timeout != null) timeout.* = -1;
        return @intFromBool(of(source).hasWork());
    }

    fn check(source: [*c]c.GSource) callconv(.c) c.gboolean {
        return @intFromBool(of(source).hasWork());
    }

    fn dispatch(source: [*c]c.GSource, _: c.GSourceFunc, _: c.gpointer) callconv(.c) c.gboolean {
        const self = of(source);
        self.dispatches += 1;
        const began = c.g_get_monotonic_time();
        // Results first, so what a job delivered is handled in this same turn.
        self.worker.pump();
        // A fixed ceiling per turn; whatever is left keeps the source ready at the yielding priority.
        self.rt.executor.runFor(max_tasks_per_turn) catch |err| std.log.err("reactive effect failed: {t}", .{err});
        self.runAfterTurn() catch |err| std.log.err("after-turn hook failed: {t}", .{err});
        self.micros += c.g_get_monotonic_time() - began;
        // A job can finish while the turn runs, so the worker counts as a backlog too.
        const wanted: c.gint = if (self.hasWork()) yielding else eager;
        if (c.g_source_get_priority(source) != wanted) c.g_source_set_priority(source, wanted);
        return 1;
    }
};

test "after-turn hook runs when set and is skipped when cleared" {
    const t = std.testing;
    const State = struct {
        calls: usize = 0,
        fail: bool = false,
        fn run(self: *@This()) !void {
            self.calls += 1;
            if (self.fail) return error.HookFailed;
        }
    };
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    var bridge: Bridge = .{ .rt = &rt, .worker = undefined, .source = undefined };
    try bridge.runAfterTurn();
    var state: State = .{};
    bridge.setAfterTurn(&state, State.run);
    try bridge.runAfterTurn();
    try t.expectEqual(1, state.calls);
    state.fail = true;
    try t.expectError(error.HookFailed, bridge.runAfterTurn());
    try t.expectEqual(2, state.calls);
    bridge.clearAfterTurn();
    try bridge.runAfterTurn();
    try t.expectEqual(2, state.calls);
}
