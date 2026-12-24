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
pub const SourceSet = struct {
    edges: std.ArrayList(Edge) = .empty,

    fn contains(self: SourceSet, source: Observer) bool {
        for (self.edges.items) |e| if (e.source.block == source.block) return true;
        return false;
    }

    fn clearExcept(self: *SourceSet, keep: SourceSet, sub: *Node) void {
        for (self.edges.items) |e| {
            if (e.source.upgrade()) |source| {
                defer source.deinit();
                if (!keep.contains(source)) source.get().subscribers.remove(sub);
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
        n.sources.clearExcept(.{}, n);
        n.next.clearExcept(.{}, n);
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
        if (sub.next.contains(source)) return;
        const a = n.rt.allocator;
        try sub.next.edges.ensureUnusedCapacity(a, 1);
        if (!sub.sources.contains(source)) {
            try n.subscribers.edges.ensureUnusedCapacity(a, 1);
            n.subscribers.edges.appendAssumeCapacity(observer.downgrade());
        }
        sub.next.edges.appendAssumeCapacity(.{ .source = source.downgrade(), .version = n.version });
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
        n.sources.clearExcept(n.next, n);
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
        n.state = .clean;
        const changed = n.compute.?(n) catch |err| {
            n.next.clearExcept(n.sources, n);
            n.state = .dirty;
            return err;
        };
        n.commitSources();
        if (changed) n.version += 1;
    }
};
