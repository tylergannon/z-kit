//! Intrusive, coalescing FIFO. Enqueuing and cancellation cannot fail.
//! Task storage must remain stable until popped or cancelled. Wake hooks only
//! signal the host. Dispatch on a subsequent event-loop turn.

pub const Task = struct {
    run: *const fn (*Task) anyerror!void,
    next: ?*Task = null,
    queued: bool = false,
};

pub const Executor = struct {
    head: ?*Task = null,
    tail: ?*Task = null,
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
        const tail = self.tail;
        self.tail = task;
        if (tail) |last| {
            last.next = task;
        } else {
            self.head = task;
            if (!self.running) self.wakeHost();
        }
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
