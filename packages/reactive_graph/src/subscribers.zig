//! SubscriberSet owns weak subscriber lifetimes in registration order.
const std = @import("std");
const graph = @import("graph.zig");
const Weak = @import("arc.zig").Weak;

pub const SubscriberSet = struct {
    edges: std.ArrayList(Weak(graph.Node)) = .empty,

    /// Reserve one slot before either side of a subscription is published.
    pub fn reserve(self: *SubscriberSet, allocator: std.mem.Allocator) !void {
        try self.edges.ensureUnusedCapacity(allocator, 1);
    }

    /// Borrows the observer and stores a new weak reference in the reserved slot.
    pub fn append(self: *SubscriberSet, observer: graph.Observer) void {
        self.edges.appendAssumeCapacity(observer.downgrade());
    }

    /// A node being torn down can no longer be upgraded. Match by identity.
    pub fn remove(self: *SubscriberSet, sub: *const graph.Node) void {
        for (self.edges.items, 0..) |w, i| {
            if (&w.block.value == sub) {
                self.edges.orderedRemove(i).deinit();
                return;
            }
        }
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
            const edges = &self.set.edges;
            while (self.index < edges.items.len) {
                if (edges.items[self.index].upgrade()) |handle| {
                    self.index += 1;
                    return handle;
                }
                edges.orderedRemove(self.index).deinit();
            }
            return null;
        }
    };

    /// Includes expired subscriptions until the cursor prunes them.
    pub fn count(self: *const SubscriberSet) usize {
        return self.edges.items.len;
    }

    pub fn deinit(self: *SubscriberSet, allocator: std.mem.Allocator) void {
        for (self.edges.items) |w| w.deinit();
        self.edges.deinit(allocator);
    }
};
