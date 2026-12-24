//! A tracked UI computation supplies a single owned input to the pool.
//! An active load runs to completion. At most one replacement input waits.
const std = @import("std");
const g = @import("root.zig");
const w = @import("worker.zig");
const actions = @import("actions.zig");
const callback = @import("callback.zig");

pub const Suspense = struct {
    tasks: g.RwSignal(usize),

    pub fn provide(owner: g.Owner) !Suspense {
        const self = Suspense{ .tasks = try .new(owner, 0) };
        errdefer self.tasks.deinit();
        try owner.provideContext(self);
        return self;
    }

    pub fn count(self: Suspense) !usize {
        return self.tasks.get();
    }

    pub fn pending(self: Suspense) !bool {
        return try self.count() != 0;
    }

    fn adjust(self: Suspense, up: bool) void {
        if (self.tasks.isDisposed()) return;
        var guard = self.tasks.write() catch |err| {
            self.tasks.ref.rt.recordImmediateFailure(err);
            return;
        };
        defer guard.deinit();
        if (up) guard.value.* += 1 else guard.value.* -= 1;
    }

    fn same(a: Suspense, b: Suspense) bool {
        return std.meta.eql(a.tasks, b.tasks);
    }
};

const Runner = struct {
    task: g.Task,
    rt: *g.Runtime,
    fn wake(self: **Runner) void {
        self.*.rt.executor.enqueue(&self.*.task);
    }
};
pub const Barrier = g.Arc(*Runner);

/// Wait only for loads started synchronously during action. The final
/// release queues done on the UI executor unless the transition was closed.
pub fn transition(owner: g.Owner, ctx: anytype, comptime action: anytype, comptime done: anytype) anyerror!void {
    const State = struct {
        const Self = @This();
        runner: Runner,
        ctx: @TypeOf(ctx),
        closed: bool = false,
        item: g.ArenaItem(*Self) = undefined,

        fn run(task: *g.Task) anyerror!void {
            const r: *Runner = @fieldParentPtr("task", task);
            const s: *Self = @alignCast(@fieldParentPtr("runner", r));
            defer r.rt.allocator.destroy(s);
            if (s.closed) return;
            s.item.dispose();
            try callback.call(done, .{s.ctx});
        }

        fn close(ptr: **Self) void {
            ptr.*.closed = true;
        }
    };
    const rt = owner.rt;
    const state = try rt.allocator.create(State);
    state.* = .{ .runner = .{ .rt = rt, .task = .{ .run = State.run } }, .ctx = ctx };
    state.item = g.ArenaItem(*State).newWithDrop(owner, state, State.close) catch |err| {
        rt.allocator.destroy(state);
        return err;
    };
    const b = Barrier.newWithDrop(rt.allocator, &state.runner, Runner.wake) catch |err| {
        state.item.dispose();
        rt.allocator.destroy(state);
        return err;
    };
    defer b.deinit();
    const prev = rt.transition;
    rt.transition = b;
    defer rt.transition = prev;
    errdefer state.item.dispose();
    try callback.call(action, .{ctx});
}

pub fn AsyncDerived(comptime T: type) type {
    return struct {
        const Self = @This();
        const Result = ?g.Outcome(T);
        const Shared = struct {
            rt: *g.Runtime,
            value: g.RwSignal(Result),
            loading: g.RwSignal(bool),
            job: ?*g.Job = null,
            version: u64 = 0,
            readers: std.ArrayList(Suspense) = .empty,
            holds: std.ArrayList(Suspense) = .empty,
            barrier: ?Barrier = null,

            fn close(s: *Shared) void {
                if (s.job) |job| job.cancel();
                const rt = s.rt;
                rt.batch_depth += 1;
                s.release(false);
                s.readers.deinit(rt.allocator);
                s.holds.deinit(rt.allocator);
                rt.batch_depth -= 1;
                rt.flushImmediate();
            }

            fn release(s: *Shared, retain_readers: bool) void {
                for (s.holds.items) |pane| pane.adjust(false);
                // An unpublished completion cannot wake value readers to
                // re-register. The holds already include both the original
                // panes and any that joined mid-load. Reuse that list so
                // cancellation and failed handoffs never need to allocate.
                if (retain_readers) std.mem.swap(std.ArrayList(Suspense), &s.readers, &s.holds);
                s.holds.clearRetainingCapacity();
                s.releaseTransition();
            }

            fn releaseTransition(s: *Shared) void {
                if (s.barrier) |b| b.deinit();
                s.barrier = null;
            }

            fn hold(s: *Shared, pane: Suspense) void {
                if (pane.tasks.isDisposed()) return;
                for (s.holds.items) |p| if (p.same(pane)) return;
                s.holds.appendAssumeCapacity(pane);
                pane.adjust(true);
            }

            fn observe(s: *Shared, pane: Suspense) !void {
                var i: usize = 0;
                while (i < s.readers.items.len) {
                    const p = s.readers.items[i];
                    if (p.tasks.isDisposed()) {
                        _ = s.readers.swapRemove(i);
                    } else {
                        if (p.same(pane)) return;
                        i += 1;
                    }
                }
                const is_loading = try s.loading.getUntracked();
                if (is_loading) try s.holds.ensureUnusedCapacity(s.rt.allocator, 1);
                try s.readers.append(s.rt.allocator, pane);
                if (is_loading) s.hold(pane);
            }

            fn settle(s: *Shared, retain_readers: bool) void {
                s.release(retain_readers);
                s.loading.set(false) catch |err| s.rt.recordImmediateFailure(err);
            }
        };

        scope: g.Owner,
        item: g.ArenaItem(Shared),

        pub fn new(owner: g.Owner, worker: *g.Worker, ctx: anytype, comptime source: anytype, comptime load: anytype) !Self {
            if (owner.rt != worker.rt) return error.WrongRuntime;
            const I = callback.Payload(source);
            const Loader = struct {
                const L = @This();
                const Item = g.ArenaItem(L);
                const Sink = struct { loader: Item, version: u64 };
                worker: *g.Worker,
                context: @TypeOf(ctx),
                shared: g.ArenaItem(Shared),
                queued: ?I = null,

                fn close(l: *L) void {
                    w.drop(?I)(&l.queued);
                }

                fn changed(item: Item) anyerror!void {
                    const context = (item.get() orelse return error.Disposed).context;
                    var input: ?I = try callback.call(source, .{context});
                    defer w.drop(?I)(&input);
                    const l = item.get() orelse return;
                    const s = l.shared.get() orelse return;
                    if (s.job != null) {
                        w.drop(?I)(&l.queued);
                        l.queued = input;
                        input = null;
                        return;
                    }
                    const rt = s.rt;
                    rt.batch_depth += 1;
                    const result = start(item, s, &input);
                    rt.batch_depth -= 1;
                    rt.flushImmediate();
                    try result;
                    try rt.checkImmediate();
                }

                // Reserve the entire publication before the worker takes
                // input. Submission failure leaves the caller owning it.
                fn start(item: Item, s: *Shared, input: *?I) !void {
                    const l = item.get() orelse return error.Disposed;
                    try s.holds.ensureUnusedCapacity(s.rt.allocator, s.readers.items.len);
                    const version = try std.math.add(u64, s.version, 1);
                    const sink = Sink{ .loader = item, .version = version };
                    s.job = try l.worker.submit(I, T, input.*.?, sink, load, finish);
                    input.* = null;
                    s.version = version;
                    if (s.barrier == null) {
                        if (s.rt.transition) |b| s.barrier = b.clone();
                    }
                    while (s.readers.pop()) |p| s.hold(p);
                    if (!try s.loading.getUntracked()) try s.loading.set(true);
                }

                fn finish(sink: Sink, result: anyerror!T) anyerror!void {
                    var out: Result = .from(result);
                    defer w.drop(Result)(&out);
                    const l = sink.loader.get() orelse return;
                    const s = l.shared.get() orelse return;
                    const rt = s.rt;
                    rt.batch_depth += 1;
                    var failure: ?anyerror = null;
                    s.job = null;
                    if (s.version == sink.version and !(out.? == .err and out.?.err == error.Canceled)) {
                        actions.publish(T, s.value, &out) catch |err| {
                            failure = err;
                        };
                    }
                    // The transition counted this job only. Suspense, in
                    // contrast, stays pending across the queued handoff.
                    s.releaseTransition();
                    // The previous result stays readable throughout a handoff.
                    // Even on OOM, release every pending hold and queued input.
                    if (l.queued != null and !l.worker.closed) {
                        start(sink.loader, s, &l.queued) catch |err| {
                            if (failure == null) failure = err;
                        };
                    }
                    if (s.job == null) {
                        w.drop(?I)(&l.queued);
                        l.queued = null;
                        // A manual set changed the version and already
                        // released the holds. Keep its fresh registrations.
                        s.settle(s.version == sink.version and out != null);
                    }
                    rt.batch_depth -= 1;
                    rt.flushImmediate();
                    const effects = rt.checkImmediate();
                    if (failure) |err| return err;
                    try effects;
                }
            };

            const scope = try owner.child();
            errdefer scope.deinit();
            const shared = try g.ArenaItem(Shared).newWithDrop(scope, .{
                .rt = owner.rt,
                .value = try .newWithDrop(scope, null, w.drop(Result)),
                .loading = try .new(scope, false),
            }, Shared.close);
            const loader = try g.ArenaItem(Loader).newWithDrop(scope, .{
                .worker = worker,
                .context = ctx,
                .shared = shared,
            }, Loader.close);
            _ = try g.RenderEffect.new(scope, loader, Loader.changed);
            return .{ .scope = scope, .item = shared };
        }

        pub fn deinit(self: Self) void {
            self.scope.deinit();
        }

        pub fn read(self: Self) !g.ReadGuard(Result) {
            const s = self.item.get() orelse return error.Disposed;
            var guard = try s.value.read();
            errdefer guard.deinit();
            if (g.Owner.current(s.rt)) |scope| {
                if (scope.useContext(Suspense)) |pane| try s.observe(pane);
            }
            return guard;
        }

        pub fn loading(self: Self) !bool {
            const s = self.item.get() orelse return error.Disposed;
            return s.loading.get();
        }

        /// Always consumes the payload. Ignore the active job's eventual
        /// output. Future input changes still schedule a fresh load.
        pub fn set(self: Self, value: T) !void {
            var output: Result = .{ .ok = value };
            defer w.drop(Result)(&output);
            const s = self.item.get() orelse return error.Disposed;
            const rt = s.rt;
            rt.batch_depth += 1;
            {
                defer {
                    rt.batch_depth -= 1;
                    rt.flushImmediate();
                }
                try actions.publish(T, s.value, &output);
                s.version += 1;
                s.settle(false);
            }
            try rt.checkImmediate();
        }
    };
}
