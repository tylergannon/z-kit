//! Job.main and work run on pool threads. Submission, delivery, cancellation
//! and destruction run exclusively on the UI thread.
//! A worker sees one job's input, output and cancel flag, never the graph.
const std = @import("std");
const g = @import("root.zig");
const Io = std.Io;

/// Types own their memory through `deinit(*T)`. Anything else is plain data.
pub fn drop(comptime T: type) fn (*T) void {
    return struct {
        fn call(v: *T) void {
            switch (@typeInfo(T)) {
                .optional => |o| if (v.*) |*x| drop(o.child)(x),
                .pointer => @compileError("wrap " ++ @typeName(T) ++ " in a struct with deinit(*T); a bare pointer has no owner"),
                .@"struct", .@"union", .@"enum" => if (@hasDecl(T, "deinit")) v.deinit(),
                else => {},
            }
        }
    }.call;
}

/// The UI keeps an input while the worker reads it, so each needs its own.
pub fn dupe(comptime T: type, v: *const T) !T {
    switch (@typeInfo(T)) {
        .optional => |opt| return if (v.*) |*x| try dupe(opt.child, x) else null,
        .@"struct", .@"union", .@"enum" => if (@hasDecl(T, "deinit")) return v.clone(),
        else => {},
    }
    return v.*;
}

pub const Control = struct {
    flag: *const std.atomic.Value(bool),
    io: Io,
    gpa: std.mem.Allocator,

    pub fn canceled(self: Control) bool {
        return self.flag.load(.monotonic);
    }
    pub fn check(self: Control) error{Canceled}!void {
        if (self.canceled()) return error.Canceled;
    }
};

pub const Job = struct {
    task: g.Task = .{ .run = deliver },
    worker: *Worker,
    node: std.DoublyLinkedList.Node = .{},
    state: enum { waiting, running, done } = .waiting, // UI thread only
    start_error: ?anyerror = null,
    flag: std.atomic.Value(bool) = .init(false),
    next: ?*Job = null, // owned by whichever side holds the job
    run: *const fn (*Job, Control) void,
    finish: *const fn (*Job, bool) anyerror!void, // consumes the job

    /// Never waits. The result, if any, comes back later and is dropped by its sink.
    pub fn cancel(job: *Job) void {
        job.flag.store(true, .monotonic);
        if (job.state == .waiting) { // no thread has it: finish on the next turn
            job.worker.unqueue(job);
            job.state = .done;
            job.worker.rt.executor.enqueue(&job.task);
        }
    }

    fn main(job: *Job) void {
        const w = job.worker;
        job.run(job, .{ .flag = &job.flag, .io = w.io, .gpa = w.gpa });
        // The job belongs to the UI from the exchange on. Do not touch it again.
        var head = w.finished.load(.acquire);
        while (true) {
            job.next = head;
            head = w.finished.cmpxchgWeak(head, job, .acq_rel, .acquire) orelse break;
        }
        if (head == null) w.wake(w.host);
    }

    fn deliver(task: *g.Task) anyerror!void {
        const job: *Job = @fieldParentPtr("task", task);
        job.worker.live.remove(&job.node);
        job.worker.count -= 1;
        try job.finish(job, false);
    }
};

/// Copyable UI-thread handle. Copies expire together on suppression,
/// delivery start or owner cleanup. The runtime must outlive all calls.
pub const CancelToken = struct {
    const Slot = g.ArenaItem(?*Job);
    slot: Slot,

    fn release(ptr: *?*Job) void {
        if (ptr.*) |job| job.cancel();
    }

    /// Idempotent. A live owner still receives error.Canceled.
    pub fn cancel(self: CancelToken) void {
        const ptr = self.slot.get() orelse return;
        release(ptr);
    }

    /// Cancel this submission and skip its callback, even if the result
    /// is waiting for delivery. Idempotent. Once delivery starts this
    /// has no effect. The worker still owns the input and any output.
    pub fn cancelAndSuppress(self: CancelToken) void {
        // Removing the registration invalidates delivery before release
        // requests cancellation, just as it does during owner cleanup.
        self.slot.dispose();
    }
};

/// Keep at a stable address. `wake` is called from worker threads.
pub const Worker = struct {
    rt: *g.Runtime,
    io: Io,
    gpa: std.mem.Allocator, // must be thread safe
    limit: usize,
    host: *anyopaque,
    wake: *const fn (*anyopaque) void,
    group: Io.Group = .init,
    finished: std.atomic.Value(?*Job) = .init(null),
    live: std.DoublyLinkedList = .{},
    count: usize = 0,
    running: usize = 0,
    head: ?*Job = null,
    tail: ?*Job = null,
    closed: bool = false,
    failed_starts: usize = 0,

    /// Like submit, with borrowed callback context tied to owner. Owner
    /// cleanup cancels the job, suppresses done and drops any late output.
    /// Delivery retires the token before calling user code. No history is kept.
    pub fn submitScoped(
        self: *Worker,
        owner: g.Owner,
        comptime I: type,
        comptime O: type,
        input: I,
        ctx: anytype,
        comptime work: fn (Control, *const I) anyerror!O,
        comptime done: fn (@TypeOf(ctx), anyerror!O) anyerror!void,
    ) !CancelToken {
        if (owner.rt != self.rt) return error.WrongRuntime;
        const Delivery = struct {
            owner: g.Owner,
            slot: CancelToken.Slot,
            ctx: @TypeOf(ctx),

            fn finish(d: @This(), result: anyerror!O) anyerror!void {
                if (d.slot.get()) |ptr| {
                    ptr.* = null;
                    d.slot.dispose();
                    // A cleanup callback may itself dispatch the executor
                    // before the owner's arena items have been released.
                    if (d.owner.isActive()) return done(d.ctx, result);
                }
                var output = result catch return;
                drop(O)(&output);
            }
        };
        const slot = try CancelToken.Slot.newWithDrop(owner, null, CancelToken.release);
        errdefer slot.dispose();
        const delivery = Delivery{ .owner = owner, .slot = slot, .ctx = ctx };
        const job = try self.submit(I, O, input, delivery, work, Delivery.finish);
        slot.get().?.* = job;
        return .{ .slot = slot };
    }

    /// `done` runs on the UI thread exactly once and owns the outcome.
    /// On error the caller still owns input and ctx. The returned job
    /// may be canceled on the UI thread until done starts. Do not keep
    /// a raw Job pointer past delivery. Prefer Action for longer lifetimes.
    pub fn submit(
        self: *Worker,
        comptime I: type,
        comptime O: type,
        input: I,
        ctx: anytype,
        comptime work: fn (Control, *const I) anyerror!O,
        comptime done: fn (@TypeOf(ctx), anyerror!O) anyerror!void,
    ) !*Job {
        if (self.closed) return error.Closed;
        if (self.limit == 0) return error.InvalidLimit;
        const Typed = struct {
            job: Job,
            input: I,
            output: anyerror!O = error.Canceled,
            ctx: @TypeOf(ctx),

            fn run(job: *Job, ctl: Control) void {
                const s: *@This() = @fieldParentPtr("job", job);
                if (!ctl.canceled()) s.output = work(ctl, &s.input);
            }
            fn finish(job: *Job, abandon: bool) anyerror!void {
                const s: *@This() = @fieldParentPtr("job", job);
                const gpa = job.worker.gpa;
                defer gpa.destroy(s);
                defer drop(I)(&s.input);
                if (job.start_error) |err| s.output = err;
                if (abandon or job.flag.load(.monotonic)) {
                    if (s.output) |*o| drop(O)(o) else |_| {}
                    s.output = error.Canceled;
                }
                return done(s.ctx, s.output);
            }
        };
        const s = try self.gpa.create(Typed);
        s.* = .{ .job = .{ .worker = self, .run = Typed.run, .finish = Typed.finish }, .input = input, .ctx = ctx };
        self.live.append(&s.job.node);
        self.count += 1;
        if (self.tail) |t| t.next = &s.job else self.head = &s.job;
        self.tail = &s.job;
        self.fill();
        return &s.job;
    }

    fn unqueue(self: *Worker, job: *Job) void {
        var prev: ?*Job = null;
        var at = self.head;
        while (at) |j| : (at = j.next) {
            if (j == job) {
                if (prev) |p| p.next = j.next else self.head = j.next;
                if (self.tail == j) self.tail = prev;
                j.next = null;
                return;
            }
            prev = j;
        }
        unreachable;
    }

    fn fill(self: *Worker) void {
        while (self.running < self.limit) {
            const job = self.head orelse return;
            self.unqueue(job);
            job.state = .running;
            self.running += 1;
            self.group.concurrent(self.io, Job.main, .{job}) catch |err| {
                // Never fall back to running user work on the host thread.
                self.running -= 1;
                self.failed_starts += 1;
                job.state = .done;
                job.start_error = err;
                self.rt.executor.enqueue(&job.task);
            };
        }
    }

    pub fn hasWork(self: *Worker) bool {
        return self.finished.load(.acquire) != null;
    }

    /// Call at the start of a host turn, before `Executor.drain`.
    pub fn pump(self: *Worker) void {
        var list = self.finished.swap(null, .acquire);
        var fifo: ?*Job = null;
        while (list) |job| {
            list = job.next;
            job.next = fifo;
            fifo = job;
        }
        while (fifo) |job| {
            fifo = job.next;
            job.next = null;
            job.state = .done;
            self.running -= 1;
            self.rt.executor.enqueue(&job.task);
        }
        if (!self.closed) self.fill();
    }

    /// The one place that joins. Call after the window is gone, before Runtime.deinit.
    /// `host` must outlive this call.
    pub fn deinit(self: *Worker) void {
        if (self.closed) return;
        self.closed = true;
        var it = self.live.first;
        while (it) |n| : (it = n.next) @as(*Job, @fieldParentPtr("node", n)).flag.store(true, .monotonic);
        self.group.cancel(self.io);
        self.pump();
        self.head = null;
        self.tail = null;
        it = self.live.first;
        while (it) |n| : (it = n.next) @as(*Job, @fieldParentPtr("node", n)).state = .done;
        while (self.live.popFirst()) |n| {
            const job: *Job = @fieldParentPtr("node", n);
            self.rt.executor.cancel(&job.task);
            self.count -= 1;
            job.finish(job, true) catch |err| self.rt.recordImmediateFailure(err);
        }
        std.debug.assert(self.count == 0 and self.running == 0);
    }
};
