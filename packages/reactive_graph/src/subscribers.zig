//! SubscriberSet owns weak subscriber lifetimes in registration order.
const std = @import("std");
const graph = @import("graph.zig");
const Edge = @import("arc.zig").Weak(graph.Node);

pub const SubscriberSet = struct {
    edges: std.ArrayList(Edge) = .empty,
    // The gap owns no weak references. The prefix and suffix hold all edges in
    // registration order, even if a cursor stops before reaching the end.
    gap_start: usize = 0,
    gap_len: usize = 0,

    /// Reserve one slot before either side of a subscription is published.
    pub fn reserve(self: *SubscriberSet, allocator: std.mem.Allocator) !void {
        if (self.edges.items.len == self.edges.capacity) self.compact();
        try self.edges.ensureUnusedCapacity(allocator, 1);
    }

    /// Borrows the observer and stores a new weak reference in the reserved slot.
    pub fn append(self: *SubscriberSet, observer: graph.Observer) void {
        self.edges.appendAssumeCapacity(observer.downgrade());
    }

    /// A node being torn down can no longer be upgraded. Match by identity.
    pub fn remove(self: *SubscriberSet, sub: *const graph.Node) void {
        for (0..self.count()) |index| {
            const w = self.edgeAt(index);
            if (&w.block.value == sub) {
                self.removeAt(index);
                return;
            }
        }
    }

    fn edgeAt(self: *const SubscriberSet, index: usize) Edge {
        const physical = if (index < self.gap_start) index else index + self.gap_len;
        return self.edges.items[physical];
    }

    fn moveGap(self: *SubscriberSet, index: usize) void {
        if (self.gap_len != 0) {
            const items = self.edges.items;
            const gap_end = self.gap_start + self.gap_len;
            if (index < self.gap_start) {
                const moved = items[index..self.gap_start];
                std.mem.copyBackwards(Edge, items[index + self.gap_len .. gap_end], moved);
            } else if (index > self.gap_start) {
                const moved = items[gap_end .. index + self.gap_len];
                std.mem.copyForwards(Edge, items[self.gap_start..index], moved);
            }
        }
        self.gap_start = index;
    }

    fn removeAt(self: *SubscriberSet, index: usize) void {
        self.moveGap(index);
        const removed = self.edges.items[index + self.gap_len];
        self.gap_len += 1;
        removed.deinit();
    }

    fn compact(self: *SubscriberSet) void {
        if (self.gap_len == 0) return;
        const len = self.count();
        self.moveGap(len);
        self.edges.items.len = len;
        self.gap_len = 0;
    }

    /// Do not mutate the set while walking it. The cursor prunes expired edges.
    pub fn cursor(self: *SubscriberSet) Cursor {
        return .{ .set = self };
    }

    pub const Cursor = struct {
        set: *SubscriberSet,
        index: usize = 0,

        /// Transfers one strong reference to the caller for each live subscriber.
        pub fn next(self: *Cursor) ?graph.Observer {
            while (self.index < self.set.count()) {
                if (self.set.edgeAt(self.index).upgrade()) |handle| {
                    self.index += 1;
                    return handle;
                }
                // After the first removal the gap advances with the walk.
                self.set.removeAt(self.index);
            }
            self.set.compact();
            return null;
        }
    };

    /// Includes expired subscriptions until the cursor prunes them.
    pub fn count(self: *const SubscriberSet) usize {
        return self.edges.items.len - self.gap_len;
    }

    pub fn deinit(self: *SubscriberSet, allocator: std.mem.Allocator) void {
        for (self.edges.items[0..self.gap_start]) |w| w.deinit();
        for (self.edges.items[self.gap_start + self.gap_len ..]) |w| w.deinit();
        self.edges.deinit(allocator);
    }
};
