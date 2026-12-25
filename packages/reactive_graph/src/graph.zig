//! Push potential changes, pull versions in read order. Both directions are
//! weak. The subscriber keeps a second source list for transactional retracking.
const std = @import("std");
const Runtime = @import("runtime.zig").Runtime;
const Owner = @import("owner.zig").Owner;
const Arc = @import("arc.zig").Arc;
const Weak = @import("arc.zig").Weak;
const Task = @import("executor.zig").Task;
const Sender = @import("channel.zig").Sender;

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
    edges: std.ArrayList(Edge) = .empty,

    // For short lists a scan costs less than two extra walks over weak edges.
    const mark_threshold = 8;

    fn contains(self: SourceSet, source: Observer, bit: u64) bool {
        if (bit != 0 and self.edges.items.len >= mark_threshold) return source.get().source_marks & bit != 0;
        for (self.edges.items) |e| if (e.source.block == source.block) return true;
        return false;
    }

    fn mark(self: SourceSet, bits: u64, comptime set: bool) void {
        if (bits == 0 or self.edges.items.len < mark_threshold) return;
        for (self.edges.items) |e| {
            const source = e.source.upgrade() orelse continue;
            defer source.deinit();
            if (set) source.get().source_marks |= bits else source.get().source_marks &= ~bits;
        }
    }

    fn clearExcept(self: *SourceSet, keep: SourceSet, sub: *Node, discard_bit: u64, keep_bit: u64) void {
        for (self.edges.items) |e| {
            if (e.source.upgrade()) |source| {
                defer source.deinit();
                if (!keep.contains(source, keep_bit)) source.get().subscribers.remove(sub);
                source.get().source_marks &= ~discard_bit;
            }
            e.source.deinit();
        }
        self.edges.clearRetainingCapacity();
    }
};

pub const SubscriberSet = struct {
    edges: std.ArrayList(Weak(Node)) = .empty,

    fn remove(self: *SubscriberSet, sub: *Node) void {
        for (self.edges.items, 0..) |w, i| {
            if (&w.block.value == sub) {
                self.edges.orderedRemove(i).deinit();
                return;
            }
        }
    }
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
    source_marks: u64 = 0,
    state: enum { dirty, check, clean } = .dirty,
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
        const node = try Observer.newWithDrop(rt.allocator, .{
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
        n.sources.edges.deinit(a);
        n.next.edges.deinit(a);
        for (n.subscribers.edges.items) |w| w.deinit();
        n.subscribers.edges.deinit(a);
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
        try sub.next.edges.ensureUnusedCapacity(a, 1);
        if (!sub.sources.contains(source, marks.old)) {
            try n.subscribers.edges.ensureUnusedCapacity(a, 1);
            n.subscribers.edges.appendAssumeCapacity(observer.downgrade());
        }
        sub.next.edges.appendAssumeCapacity(.{ .source = source.downgrade(), .version = n.version });
        const len = sub.next.edges.items.len;
        if (len == SourceSet.mark_threshold) {
            sub.next.mark(marks.next, true);
        } else if (len > SourceSet.mark_threshold) {
            n.source_marks |= marks.next;
        }
    }

    pub fn notify(n: *Node) void {
        n.version += 1;
        n.rt.push_id += 1;
        n.propagate(n.rt.push_id);
        n.rt.flushImmediate();
    }

    // This walk only marks nodes and queues tasks. No user computations
    // run until the entire fanout has been marked.
    fn propagate(n: *Node, push_id: u64) void {
        // Dirty nodes may have consumed their last wake during a failed pull
        // or while paused. Deduplicate within one push, never across writes.
        if (n.last_push == push_id) return;
        n.last_push = push_id;
        var i: usize = 0;
        while (i < n.subscribers.edges.items.len) {
            const w = n.subscribers.edges.items[i];
            const handle = w.upgrade() orelse {
                n.subscribers.edges.orderedRemove(i).deinit();
                continue;
            };
            defer handle.deinit();
            i += 1;
            const sub = handle.get();
            if (sub.stopped) continue;
            if (sub.running) {
                var read = false;
                for (sub.next.edges.items) |e| {
                    if (&e.source.block.value == n) read = true;
                }
                if (!read) continue;
            }
            if (sub.state == .clean) sub.state = .check;
            if (sub.sender) |sender| {
                sender.notify();
            } else if (sub.immediate != null) {
                sub.rt.immediate.enqueue(&sub.task);
            } else sub.propagate(push_id);
        }
    }

    pub fn commitSources(n: *Node) void {
        const marks = Marks.current(n.rt);
        n.sources.clearExcept(n.next, n, marks.old, marks.next);
        std.mem.swap(SourceSet, &n.sources, &n.next);
    }

    pub fn refresh(handle: Observer) anyerror!void {
        const n = handle.get();
        if (n.stopped) return error.Disposed;
        if (n.running or n.checking) return error.ReactiveCycle;
        if (n.compute == null or n.state == .clean) return;
        if (n.state == .check) {
            n.checking = true;
            defer n.checking = false;
            for (n.sources.edges.items) |e| {
                const source = e.source.upgrade() orelse continue;
                defer source.deinit();
                try refresh(source);
                if (source.get().version != e.version) {
                    n.state = .dirty;
                    break;
                }
            }
            if (n.state == .check) {
                n.state = .clean;
                return;
            }
        }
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
