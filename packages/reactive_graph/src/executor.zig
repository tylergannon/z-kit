//! Intrusive, coalescing queue. FIFO within each order, including the default.
//! Enqueuing and cancellation cannot fail.
//! Task storage must remain stable until popped or cancelled. Wake hooks only
//! signal the host. Dispatch on a subsequent event-loop turn.

pub const Task = struct {
    pub const unordered = @import("std").math.maxInt(u32);
    run: *const fn (*Task) anyerror!void,
    next: ?*Task = null,
    queued: bool = false,
    /// Lower orders run first. Set before enqueue and leave unchanged while queued.
    order: u32 = unordered,
};

pub const Executor = struct {
    head: ?*Task = null,
    tail: ?*Task = null,
    ordered_tail: ?*Task = null,
    pending: usize = 0,
    running: bool = false,
    on_wake: ?*const fn (*anyopaque) void = null,
    context: *anyopaque = undefined,

    pub fn setWake(self: *Executor, context: anytype, comptime wake: fn (@TypeOf(context)) void) void {
        self.context = context;
        self.on_wake = struct {
            fn call(ptr: *anyopaque) void {
                wake(@ptrCast(@alignCast(ptr)));
            }
        }.call;
    }

    pub fn clearWake(self: *Executor) void {
        self.on_wake = null;
    }

    pub fn hasWork(self: *const Executor) bool {
        return self.head != null;
    }

    pub fn enqueue(self: *Executor, task: *Task) void {
        if (task.queued) return;
        task.queued = true;
        self.pending += 1;
        const empty = self.head == null;
        if (task.order == Task.unordered) {
            if (self.tail) |last| last.next = task else self.head = task;
            self.tail = task;
        } else {
            // The ordered prefix usually grows by a run of siblings. Append
            // those in constant time even with ordinary tasks waiting behind.
            var link = &self.head;
            if (self.ordered_tail) |last| {
                if (last.order <= task.order) link = &last.next;
            }
            while (link.*) |next| {
                if (next.order > task.order) break;
                link = &next.next;
            }
            task.next = link.*;
            link.* = task;
            if (task.next == null) self.tail = task;
            if (task.next == null or task.next.?.order == Task.unordered) self.ordered_tail = task;
        }
        if (empty and !self.running) self.wakeHost();
    }

    fn wakeHost(self: *Executor) void {
        if (self.on_wake) |wake| wake(self.context);
    }

    pub fn cancel(self: *Executor, task: *Task) void {
        if (!task.queued) return;
        var prev: ?*Task = null;
        var cursor = self.head;
        while (cursor) |item| : (cursor = item.next) {
            if (item == task) {
                if (prev) |p| p.next = item.next else self.head = item.next;
                if (self.tail == task) self.tail = prev;
                if (self.ordered_tail == task) self.ordered_tail = prev;
                task.next = null;
                task.queued = false;
                self.pending -= 1;
                return;
            }
            prev = item;
        }
        unreachable;
    }

    /// Bound a turn to the initial queue length, including on self-wake.
    pub fn drain(self: *Executor) anyerror!void {
        return self.runFor(self.pending);
    }

    /// Dispatch at most max_tasks callbacks in a single host turn. As with
    /// drain, work added during the turn cannot increase its initial budget.
    pub fn runFor(self: *Executor, max_tasks: usize) anyerror!void {
        if (self.running) return error.ReentrantDrain;
        self.running = true;
        defer {
            self.running = false;
            // A host turn consumes one wake. Rearm once even if a callback
            // failed or a new task joined a queue that never became empty.
            if (self.hasWork()) self.wakeHost();
        }
        for (0..@min(max_tasks, self.pending)) |_| {
            const task = self.head orelse break;
            self.cancel(task);
            try task.run(task);
        }
    }

    pub fn runUntilIdle(self: *Executor) anyerror!void {
        while (self.hasWork()) try self.drain();
    }
};

test "ordered tasks coalesce, cancel and preserve FIFO at each depth" {
    const t = @import("std").testing;
    const Job = struct {
        fn run(_: *Task) !void {}
    };
    var queue: Executor = .{};
    var first: Task = .{ .run = Job.run };
    var second: Task = .{ .run = Job.run };
    var deep: Task = .{ .run = Job.run, .order = 2 };
    var left: Task = .{ .run = Job.run, .order = 1 };
    var right: Task = .{ .run = Job.run, .order = 1 };
    var outer: Task = .{ .run = Job.run, .order = 0 };
    queue.enqueue(&first);
    queue.enqueue(&deep);
    queue.enqueue(&left);
    queue.enqueue(&second);
    queue.enqueue(&outer);
    queue.enqueue(&right);
    queue.enqueue(&left);
    queue.cancel(&deep);
    queue.enqueue(&deep);
    try t.expectEqual(6, queue.pending);
    for ([_]*Task{ &outer, &left, &right, &deep, &first, &second }) |expected| {
        try t.expect(queue.head == expected);
        try queue.runFor(1);
        try t.expect(!expected.queued);
    }
    try t.expect(queue.ordered_tail == null and queue.tail == null and !queue.hasWork());
}
