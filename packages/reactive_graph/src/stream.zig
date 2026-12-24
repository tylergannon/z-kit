//! A single-consumer, UI-thread FIFO for non-coalescing samples. Effects
//! may coalesce wakes but drain every sample in order. No worker access.
const std = @import("std");
const g = @import("root.zig");
const drop = @import("worker.zig").drop;

pub fn Stream(comptime T: type) type {
    return struct {
        const Self = @This();
        const Queue = struct {
            allocator: std.mem.Allocator,
            buffer: std.ArrayList(T) = .empty,
            head: usize = 0,
            closed: bool = false,

            fn deinit(q: *Queue) void {
                for (q.buffer.items[q.head..]) |*v| drop(T)(v);
                q.buffer.deinit(q.allocator);
            }
        };

        item: g.ArenaItem(Queue),
        trigger: g.Trigger,

        pub fn new(owner: g.Owner) !Self {
            const trigger = try g.Trigger.new(owner);
            errdefer trigger.deinit();
            return .{
                .item = try .newWithDrop(owner, .{ .allocator = owner.rt.allocator }, Queue.deinit),
                .trigger = trigger,
            };
        }

        /// Consumes value even on failure. A failed observer does not
        /// remove a sample that was already accepted.
        pub fn send(self: Self, value: T) !void {
            var input: ?T = value;
            defer drop(?T)(&input);
            const q = self.item.get() orelse return error.Disposed;
            if (q.closed) return error.Closed;
            if (q.head > 0 and q.head >= q.buffer.items.len / 2) {
                const rest = q.buffer.items[q.head..];
                std.mem.copyForwards(T, q.buffer.items[0..rest.len], rest);
                q.buffer.items.len = rest.len;
                q.head = 0;
            }
            try q.buffer.append(q.allocator, value);
            input = null;
            try self.trigger.notify();
        }

        /// Tracked. A returned sample belongs to the caller.
        pub fn next(self: Self) !?T {
            const q = self.item.get() orelse return error.Disposed;
            try self.trigger.track();
            if (q.head == q.buffer.items.len) return null;
            defer q.head += 1;
            return q.buffer.items[q.head];
        }

        pub fn close(self: Self) !void {
            const q = self.item.get() orelse return error.Disposed;
            if (q.closed) return;
            q.closed = true;
            try self.trigger.notify();
        }

        pub fn closed(self: Self) !bool {
            const q = self.item.get() orelse return error.Disposed;
            try self.trigger.track();
            return q.closed;
        }
    };
}
