//! Runs the reactive executor, and delivers finished worker jobs, from the GLib main loop.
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
const Document = @import("z_kit").native.Document;

/// Most effects and deliveries run in one turn of the main loop before it gets to draw.
const max_tasks_per_turn = 2048;

pub const Bridge = struct {
    rt: *g.Runtime,
    worker: *g.Worker,
    source: *c.GSource,
    documents: [32]?Registration = @splat(null),
    dispatches: u64 = 0,
    /// Time spent running effects, for the stats line.
    micros: i64 = 0,

    /// Ahead of GDK's frame clock (GDK_PRIORITY_REDRAW is G_PRIORITY_HIGH_IDLE + 20).
    const eager = c.G_PRIORITY_HIGH_IDLE + 10;
    /// Just behind the frame clock.
    const yielding = c.G_PRIORITY_HIGH_IDLE + 21;

    const Source = extern struct { base: c.GSource, bridge: *Bridge };
    const Registration = struct { doc: *Document, owner: g.Owner };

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

    /// Stable slots allow a host callback to retire a sibling during a flush.
    /// The embedded view's Owner cleanup removes the registration.
    pub fn addDocument(self: *Bridge, doc: *Document, owner: g.Owner) !void {
        var free: ?usize = null;
        for (self.documents, 0..) |slot, i| {
            if (slot) |entry| {
                if (entry.doc == doc) return error.AlreadyRegistered;
            } else if (free == null) free = i;
        }
        self.documents[free orelse return error.TooManyDocuments] = .{ .doc = doc, .owner = owner };
    }

    pub fn removeDocument(self: *Bridge, doc: *Document) void {
        for (&self.documents) |*slot| {
            const entry = slot.* orelse continue;
            if (entry.doc == doc) {
                slot.* = null;
                return;
            }
        }
    }

    /// Both GLib turns and input handlers can drain the shared executor.
    /// Keep flushing healthy siblings even if a host rejects a batch.
    pub fn commitDocuments(self: *Bridge) !void {
        var failure: ?anyerror = null;
        for (&self.documents) |*slot| {
            const entry = slot.* orelse continue;
            if (!entry.owner.isActive() or entry.doc.failure != null) continue;
            entry.doc.commitPending() catch |err| {
                if (failure == null) failure = err;
            };
        }
        if (failure) |err| return err;
    }

    /// Run while shell storage and parent widgets are still alive, including
    /// when a later step of window construction fails.
    pub fn closeDocuments(self: *Bridge) void {
        for (&self.documents) |*slot| {
            const entry = slot.* orelse continue;
            entry.owner.deinit();
        }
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
        self.commitDocuments() catch |err| std.log.err("Maps document commit failed: {t}", .{err});
        self.micros += c.g_get_monotonic_time() - began;
        // A job can finish while the turn runs, so the worker counts as a backlog too.
        const wanted: c.gint = if (self.hasWork()) yielding else eager;
        if (c.g_source_get_priority(source) != wanted) c.g_source_set_priority(source, wanted);
        return 1;
    }
};

test "one rejected batch does not block another document or a replacement" {
    const t = std.testing;
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    var bridge: Bridge = .{ .rt = &rt, .worker = undefined, .source = undefined };
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    var rejected = Document.init(t.allocator);
    defer rejected.deinit();
    var healthy = Document.init(t.allocator);
    defer healthy.deinit();
    try rejected.bind(.{ .context = null, .apply = struct {
        fn reject(_: ?*anyopaque, _: u32, _: [*]const @import("z_kit").native.sdk.Op, _: usize) callconv(.c) c_int {
            return 1;
        }
    }.reject });
    try bridge.addDocument(&rejected, owner);
    try bridge.addDocument(&healthy, owner);
    try t.expectError(error.AlreadyRegistered, bridge.addDocument(&healthy, owner));
    try rejected.mount(try rejected.createElement(.column));
    const root = try healthy.createElement(.column);
    try healthy.mount(root);
    try t.expectError(error.HostRejectedBatch, bridge.commitDocuments());
    try t.expect(healthy.has_committed);
    bridge.removeDocument(&healthy);
    try healthy.setAttribute(root, .hidden, true);
    try bridge.commitDocuments();
    try t.expect(healthy.batch.ops.items.len != 0);
    try bridge.addDocument(&healthy, owner);
    try bridge.commitDocuments();
    try t.expectEqual(0, healthy.batch.ops.items.len);
}
