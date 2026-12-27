//! Intrusive, coalescing queue. FIFO within each order, including the default.
//! Enqueuing and cancellation cannot fail.
//! Task storage must remain stable until popped or cancelled. Wake hooks only
//! signal the host. Dispatch on a subsequent event-loop turn.

pub const Task = struct {
    pub const unordered = @import("std").math.maxInt(u32);
    run: *const fn (*Task) anyerror!void,
    prev: ?*Task = null,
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
            task.prev = self.tail;
            task.next = null;
            if (self.tail) |last| last.next = task else self.head = task;
            self.tail = task;
        } else {
            // Ordered tasks occupy the prefix [head .. ordered_tail], sorted
            // non-decreasing by order. Walking back from ordered_tail appends
            // same-or-deeper sibling runs in constant time even with ordinary
            // tasks waiting behind.
            var after = self.ordered_tail;
            while (after) |node| {
                if (node.order <= task.order) break;
                after = node.prev;
            }
            const before = if (after) |p| p.next else self.head;
            task.prev = after;
            task.next = before;
            if (after) |p| p.next = task else self.head = task;
            if (before) |n| n.prev = task else self.tail = task;
            if (after == self.ordered_tail) self.ordered_tail = task;
        }
        if (empty and !self.running) self.wakeHost();
    }

    fn wakeHost(self: *Executor) void {
        if (self.on_wake) |wake| wake(self.context);
    }

    /// Unlink a task in constant time. A queued task must belong to self.
    pub fn cancel(self: *Executor, task: *Task) void {
        if (!task.queued) return;
        if (self.ordered_tail == task) self.ordered_tail = task.prev;
        if (task.prev) |prev| prev.next = task.next else self.head = task.next;
        if (task.next) |next| next.prev = task.prev else self.tail = task.prev;
        task.prev = null;
        task.next = null;
        task.queued = false;
        self.pending -= 1;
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

test "cancelling ordered_tail preserves prev/next links and subsequent ordered insertions" {
    const t = @import("std").testing;
    const Job = struct {
        fn run(_: *Task) !void {}
    };
    var queue: Executor = .{};
    var plain: Task = .{ .run = Job.run };
    var o0: Task = .{ .run = Job.run, .order = 0 };
    var o1: Task = .{ .run = Job.run, .order = 1 };
    var o2: Task = .{ .run = Job.run, .order = 2 };
    queue.enqueue(&plain);
    queue.enqueue(&o0);
    queue.enqueue(&o2);
    try t.expect(queue.ordered_tail == &o2);
    queue.cancel(&o2);
    try t.expect(queue.ordered_tail == &o0);
    queue.enqueue(&o1);
    try t.expect(queue.ordered_tail == &o1);
    queue.cancel(&o1);
    queue.cancel(&o0);
    try t.expect(queue.ordered_tail == null);
    try t.expect(queue.head == &plain and queue.tail == &plain and plain.prev == null and plain.next == null);
    queue.cancel(&plain);
    try t.expect(queue.head == null and queue.tail == null and queue.pending == 0);
}
