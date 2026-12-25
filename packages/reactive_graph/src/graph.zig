//! Node owns the source transaction from tracking through refresh, commit or rollback.
//! Both directions are weak. The second source list stages reads until commit.
const std = @import("std");
const Runtime = @import("runtime.zig").Runtime;
const Owner = @import("owner.zig").Owner;
const Arc = @import("arc.zig").Arc;
const Weak = @import("arc.zig").Weak;
const Task = @import("executor.zig").Task;
const push = @import("push.zig");
const Sender = @import("channel.zig").Sender;

pub const SubscriberSet = @import("subscribers.zig").SubscriberSet;
const reserveEdges = @import("subscribers.zig").reserveEdges;
pub const Observer = Arc(Node);
const Edge = struct { source: Weak(Node), version: u64 };

// One pair of membership bits per active computation, including reentrant
// effects. A nested observer may read any of its caller's sources. Beyond
// 32 levels keep using the ordered lists directly, with no depth limit.
const Marks = struct {
    old: u64 = 0,
    next: u64 = 0,

    fn current(rt: *Runtime) Marks {
        const depth = rt.tracking_depth;
        if (depth == 0 or depth > 32) return .{};
        const old = @as(u64, 1) << @intCast(2 * (depth - 1));
        return .{ .old = old, .next = old << 1 };
    }
};

pub const SourceSet = struct {
    reads: std.ArrayList(Edge) = .empty,

    pub fn count(self: SourceSet) usize {
        return self.reads.items.len;
    }

    // For short lists a scan costs less than two extra walks over weak edges.
    const mark_threshold = 8;

    fn contains(self: SourceSet, source: Observer, bit: u64) bool {
        if (bit != 0 and self.count() >= mark_threshold) return source.get().source_marks & bit != 0;
        for (self.reads.items) |e| if (e.source.block == source.block) return true;
        return false;
    }

    fn mark(self: SourceSet, bits: u64, comptime set: bool) void {
        if (bits == 0 or self.count() < mark_threshold) return;
        for (self.reads.items) |e| {
            const source = e.source.upgrade() orelse continue;
            defer source.deinit();
            if (set) source.get().source_marks |= bits else source.get().source_marks &= ~bits;
        }
    }

    fn clearExcept(self: *SourceSet, keep: SourceSet, sub: *Node, discard_bit: u64, keep_bit: u64) void {
        for (self.reads.items) |e| {
            if (e.source.upgrade()) |source| {
                defer source.deinit();
                if (!keep.contains(source, keep_bit)) source.get().subscribers.remove(sub);
                source.get().source_marks &= ~discard_bit;
            }
            e.source.deinit();
        }
        self.reads.clearRetainingCapacity();
    }
};

/// One suspended level of a pull, kept in the node so an established chain
/// costs no stack and no allocation at any depth. Separate from
/// `push.Traversal`, because a computation run by the pull may write a signal
/// and start a push through nodes whose pull is still suspended.
///
/// One frame per node is enough. A frame is open only while its node is
/// `checking` or `running`, and `refresh` rejects both as a cycle, so a pull
/// nested inside a computation never reaches a frame that is in use.
const Pull = struct {
    /// The input being settled, as an index into `sources`. That list only
    /// changes when the node itself computes, so the index and the recorded
    /// version stay valid while inputs run arbitrary code.
    index: usize = 0,
    /// The runtime's push when the frame opened. A later one means some
    /// computation wrote a signal during this check.
    opened: u64 = 0,
    /// Completed passes. Those after the first settle only inputs that moved.
    passes: usize = 0,
    /// Checks of freshly committed reads, independent of passes over old
    /// inputs that a change of branch can drop entirely.
    retries: usize = 0,
    /// The node waiting on this one. Null where the pull began. Every other
    /// frame's node is held by a strong reference, released on ascent. The
    /// caller holds the node where the pull began.
    parent: ?Observer = null,
};

pub const Node = struct {
    rt: *Runtime,
    payload: *anyopaque,
    value: *anyopaque = undefined,
    destroy: *const fn (*Node) void,
    drop_value: ?*const fn (*anyopaque) void = null,
    compute: ?*const fn (*Node) anyerror!bool = null,
    scope: ?Owner = null,
    sender: ?Sender = null,
    immediate: ?Observer = null, // borrowed for as long as the item is live
    task: Task = .{ .run = runImmediate },
    sources: SourceSet = .{},
    next: SourceSet = .{},
    subscribers: SubscriberSet = .{},
    version: u64 = 0,
    last_push: u64 = 0,
    traversal: push.Traversal = .{},
    pull: Pull = .{},
    /// The runtime's push when a pull last brought this node up to date.
    settled_push: u64 = 0,
    source_marks: u64 = 0,
    // A running memo enters recheck when a nested computation invalidates
    // an input it has already read. Its own writes only request a later pull.
    state: enum { dirty, check, clean, recheck, recheck_first_run } = .dirty,
    running: bool = false,
    checking: bool = false,
    stopped: bool = false,
    readers: usize = 0,
    writing: bool = false,

    pub fn create(rt: *Runtime, payload: anytype, comptime drop: fn (@TypeOf(payload)) void) !Observer {
        const P = @TypeOf(payload);
        const ptr = try rt.allocator.create(P);
        errdefer rt.allocator.destroy(ptr);
        ptr.* = payload;
        const node = try Observer.newPooled(&rt.nodes, rt.allocator, .{
            .rt = rt,
            .payload = ptr,
            .destroy = struct {
                fn destroy(n: *Node) void {
                    const p: *P = @ptrCast(@alignCast(n.payload));
                    drop(p.*);
                    n.rt.allocator.destroy(p);
                }
            }.destroy,
        }, Node.deinit);
        rt.stats.nodes += 1;
        return node;
    }

    fn runImmediate(task: *Task) anyerror!void {
        const n: *Node = @fieldParentPtr("task", task);
        if (n.scope.?.paused()) return;
        const handle = n.immediate.?.clone();
        defer handle.deinit();
        try refresh(handle);
    }

    pub fn stop(n: *Node) void {
        if (n.stopped) return;
        n.stopped = true;
        if (n.immediate != null) n.rt.immediate.cancel(&n.task);
        if (n.sender) |sender| sender.deinit();
        n.sender = null;
        if (n.scope) |scope| scope.deinit();
    }

    fn deinit(n: *Node) void {
        n.stop();
        const a = n.rt.allocator;
        n.sources.clearExcept(.{}, n, 0, 0);
        n.next.clearExcept(.{}, n, 0, 0);
        n.sources.reads.deinit(a);
        n.next.reads.deinit(a);
        n.subscribers.deinit(a);
        if (n.drop_value) |drop| drop(n.value);
        n.destroy(n);
        n.rt.stats.nodes -= 1;
    }

    pub fn track(source: Observer) !void {
        const n = source.get();
        const observer = n.rt.observer orelse {
            n.rt.stats.unobserved_reads += 1;
            return;
        };
        const sub = observer.get();
        const marks = Marks.current(n.rt);
        if (sub.next.contains(source, marks.next)) return;
        const a = n.rt.allocator;
        // Reserve both directions before publishing either weak reference.
        try reserveEdges(Edge, &sub.next.reads, a, sub.next.count() + 1);
        // The lists trade places on commit. Growing both here means a later
        // run that repeats these reads allocates nothing.
        try reserveEdges(Edge, &sub.sources.reads, a, sub.next.count() + 1);
        if (!sub.sources.contains(source, marks.old)) {
            try n.subscribers.reserve(a);
            n.subscribers.append(observer);
        }
        sub.next.reads.appendAssumeCapacity(.{ .source = source.downgrade(), .version = n.version });
        const len = sub.next.count();
        if (len == SourceSet.mark_threshold) {
            sub.next.mark(marks.next, true);
        } else if (len > SourceSet.mark_threshold) {
            n.source_marks |= marks.next;
        }
    }

    pub fn notify(n: *Node) void {
        n.version += 1;
        n.rt.push_id += 1;
        push.propagate(n, n.rt.push_id);
        n.rt.flushImmediate();
    }

    /// A running observer only reacts to sources already read on this turn.
    pub fn hasPendingRead(n: *const Node, source: *const Node) bool {
        for (n.next.reads.items) |e| {
            if (&e.source.block.value == source) return true;
        }
        return false;
    }

    pub fn commitSources(n: *Node) void {
        const marks = Marks.current(n.rt);
        n.sources.clearExcept(n.next, n, marks.old, marks.next);
        std.mem.swap(SourceSet, &n.sources, &n.next);
    }

    /// Brings a node up to date, computing only what a changed input reaches.
    ///
    /// Iterative: the walk down through `.check` nodes and the cascade of
    /// recomputations back up. Each input settles before its reader runs, so
    /// a computation that repeats its reads finds them clean and returns at
    /// once. Depth is bounded by memory already held in the nodes.
    ///
    /// Recursive: a computation whose own `get()` reaches a memo that has not
    /// settled. That memo must run inside the call, using native stack for
    /// one compute/get/refresh nesting. This happens when the memo
    /// - is `.dirty`, because it never ran or its last run failed. Build a
    ///   very deep chain from its inputs outward to keep first pulls shallow.
    /// - was not among the previous reads, as after a change of branch.
    /// - was read after the input that changed. The first change ends the
    ///   check, since a later input may belong to a branch no longer taken.
    ///   A chain where every memo reads one shared signal before the memo
    ///   below it thus nests to its full depth when that signal changes.
    ///   Reading the deep input first keeps such a chain iterative.
    pub fn refresh(handle: Observer) anyerror!void {
        if (!try handle.get().needsPull()) return;
        // A nested pull can write through a read its caller already staged.
        // Only memos record last_push here. Effects get a queued wake instead.
        const rt = handle.get().rt;
        const started = rt.push_id;
        const first_run = handle.get().version == 0;
        const retry_limit = rt.stats.nodes;
        defer if (rt.observer) |observer| {
            const reader = observer.get();
            if (reader.last_push > started and reader.state != .recheck_first_run) {
                // A caught failure can keep the same writer uninitialized
                // on every attempt. Only a committed first value is progress.
                reader.state = if (first_run and handle.get().version != 0) .recheck_first_run else .recheck;
            }
        };
        handle.get().openPull(null);
        var current = handle;
        errdefer abandonPull(current);
        while (true) {
            const n = current.get();
            if (n.nextInput()) |source| {
                const s = source.get();
                const stale = s.needsPull() catch |err| {
                    source.deinit();
                    return err;
                };
                if (stale) {
                    s.openPull(current);
                    current = source;
                } else {
                    n.settleInput(s);
                    source.deinit();
                }
                continue;
            }
            n.checking = false;
            if (n.state == .check) {
                n.state = .clean;
            } else {
                try recompute(current);
                if (n.state == .recheck or n.state == .recheck_first_run) {
                    // The caller may still be checking, or running without
                    // having tracked this return yet. Settle the committed
                    // reads here, before either caller can cache the result.
                    // A branch can keep selecting a different first-time
                    // writer for the same signal. Allow one retry per live
                    // node at pull entry, even if the branch creates more.
                    // For repeat writers use the tighter pushed-input bound.
                    // With changing reads even a finite sequence can exceed
                    // these limits. Leave the memo due for its next pull.
                    const limit = if (n.state == .recheck_first_run) retry_limit else @min(retry_limit, n.surveyInputs().pushed);
                    n.state = .check;
                    if (n.pull.retries < limit) {
                        n.pull.retries += 1;
                        n.pull.passes = 1;
                        n.pull.index = 0;
                        n.checking = true;
                        continue;
                    }
                }
            }
            n.settled_push = n.rt.push_id;
            const parent = n.pull.parent;
            n.pull = .{};
            const reader = parent orelse return;
            reader.get().settleInput(n);
            // May free the node and run cleanups, with its reader still
            // marked as checking.
            current.deinit();
            current = reader;
        }
    }

    /// Whether a pull has work to do here. Rejects nodes no pull may enter.
    fn needsPull(n: *const Node) !bool {
        if (n.stopped) return error.Disposed;
        if (n.running or n.checking) return error.ReactiveCycle;
        return n.compute != null and n.state != .clean;
    }

    fn openPull(n: *Node, parent: ?Observer) void {
        n.checking = true;
        n.pull = .{ .opened = n.rt.push_id, .parent = parent };
    }

    /// The next input to settle, as a strong reference, or null once the
    /// check has its answer in `state`.
    ///
    /// A later input's computation may write to an earlier input or to its
    /// sources. The push finds this node already `.check` and leaves no mark
    /// on it. So once anything has been written, every pass ends with a
    /// survey, and another pass settles the inputs that moved, in the same
    /// order. Inputs that come out equal still spare this node a run. A pass
    /// without a new push needs its survey too: a computation may pull an
    /// input that its own write had left due, and change its version.
    ///
    /// Passes are bounded by the inputs pushed since the frame opened, plus
    /// one. An input that expired may have been pushed first, so it counts.
    /// Unless inputs invalidate each other in a cycle, every pass
    /// settles for good all moved inputs whose own invalidators are settled,
    /// which is at least one. Exceeding the bound therefore proves a cycle,
    /// and only then does the node run without a changed input.
    fn nextInput(n: *Node) ?Observer {
        while (n.state == .check) {
            if (n.pull.index == n.sources.count()) {
                if (n.rt.push_id == n.pull.opened) return null;
                n.pull.passes += 1;
                const inputs = n.surveyInputs();
                if (!inputs.moved) return null;
                if (n.pull.passes > inputs.pushed) {
                    // Run once to break feedback without reopening the cycle.
                    n.pull.retries = std.math.maxInt(usize);
                    n.state = .dirty;
                    return null;
                }
                n.pull.index = 0;
                continue;
            }
            const e = n.sources.reads.items[n.pull.index];
            if (e.source.upgrade()) |source| {
                if (n.pull.passes == 0 or source.get().movedSince(e.version)) return source;
                source.deinit();
            }
            n.pull.index += 1;
        }
        return null;
    }

    fn surveyInputs(n: *const Node) struct { pushed: usize, moved: bool } {
        var pushed: usize = 0;
        var moved = false;
        for (n.sources.reads.items) |e| {
            const source = e.source.upgrade() orelse {
                pushed += 1;
                continue;
            };
            defer source.deinit();
            const s = source.get();
            if (s.last_push > n.pull.opened) pushed += 1;
            if (s.movedSince(e.version)) moved = true;
        }
        return .{ .pushed = pushed, .moved = moved };
    }

    /// Whether an input a check already passed has, or may have, a new value.
    /// A computation that writes to its own sources is pushed before it
    /// settles, so being left `.check` by that alone does not count. Pulling
    /// it again would only repeat the write.
    fn movedSince(source: *const Node, version: u64) bool {
        if (source.version != version) return true;
        return source.compute != null and source.state != .clean and source.last_push > source.settled_push;
    }

    /// Accounts for the input at the frame's index once it is up to date. The
    /// first changed input ends the check, leaving later ones unvisited as
    /// the new run may no longer read them.
    fn settleInput(n: *Node, source: *const Node) void {
        if (source.version != n.sources.reads.items[n.pull.index].version) n.state = .dirty;
        n.pull.index += 1;
    }

    /// Closes every frame of a failed pull, innermost first. Waiting nodes
    /// stay `.check` with their sources intact, so a later pull can retry.
    fn abandonPull(innermost: Observer) void {
        var current = innermost;
        while (true) {
            const n = current.get();
            const parent = n.pull.parent;
            n.checking = false;
            n.pull = .{};
            const reader = parent orelse return;
            current.deinit();
            current = reader;
        }
    }

    /// Runs one computation in a fresh scope, then commits its reads or rolls
    /// them back. All runtime state it changes is restored on every exit.
    fn recompute(handle: Observer) anyerror!void {
        const n = handle.get();
        if (n.readers > 0) return error.Borrowed;
        n.running = true;
        defer n.running = false;
        const rt = n.rt;
        const previous = rt.observer;
        const previous_owner = rt.current_owner;
        defer {
            rt.observer = previous;
            rt.current_owner = previous_owner;
        }
        const scope = n.scope.?;
        scope.cleanup();
        if (n.stopped or scope.isDisposed()) return error.Disposed;
        rt.current_owner = scope;
        rt.observer = handle;
        rt.tracking_depth += 1;
        defer rt.tracking_depth -= 1;
        const marks = Marks.current(rt);
        n.sources.mark(marks.old, true);
        // clearExcept releases the discarded list's marks. On either commit
        // or rollback, sources now holds the surviving list.
        defer n.sources.mark(marks.old | marks.next, false);
        n.state = .clean;
        const changed = n.compute.?(n) catch |err| {
            n.next.clearExcept(n.sources, n, marks.next, marks.old);
            n.state = .dirty;
            return err;
        };
        n.commitSources();
        if (changed) n.version += 1;
    }
};
