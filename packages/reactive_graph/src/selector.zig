//! Equality selector. A synchronous first render seeds the current key.
//! Only the previous and new key can have changed membership.
const std = @import("std");
const Owner = @import("owner.zig").Owner;
const ArenaItem = @import("owner.zig").ArenaItem;
const ArcTrigger = @import("signal.zig").ArcTrigger;
const RenderEffect = @import("effect.zig").RenderEffect;

pub fn Selector(comptime Key: type) type {
    return struct {
        const Self = @This();
        const State = struct {
            current: ?Key = null,
            keys: std.AutoHashMapUnmanaged(Key, ArcTrigger) = .empty,
            allocator: std.mem.Allocator,

            fn clear(s: *@This()) void {
                var it = s.keys.valueIterator();
                while (it.next()) |trigger| trigger.deinit();
                s.keys.clearRetainingCapacity();
            }

            fn drop(s: *@This()) void {
                s.clear();
                s.keys.deinit(s.allocator);
            }
        };
        owner: Owner,
        item: ArenaItem(State),

        pub fn new(owner: Owner, context: anytype, comptime source: anytype) !Self {
            const scope = try owner.child();
            errdefer scope.deinit();
            const item = try ArenaItem(State).newWithDrop(scope, .{ .allocator = owner.rt.allocator }, State.drop);
            const Update = struct {
                context: @TypeOf(context),
                item: ArenaItem(State),

                fn run(u: @This()) anyerror!void {
                    const next = try @import("callback.zig").call(source, .{u.context});
                    const s = u.item.get() orelse return error.Disposed;
                    const prev = s.current;
                    if (prev) |old| if (std.meta.eql(old, next)) return;
                    s.current = next;
                    // Queue both changes before any immediate callback can
                    // mutate the registry or close the selector.
                    const rt = u.item.rt;
                    rt.batch_depth += 1;
                    {
                        defer rt.batch_depth -= 1;
                        if (prev) |old| {
                            if (s.keys.get(old)) |trigger| try trigger.notify();
                        }
                        if (s.keys.get(next)) |trigger| try trigger.notify();
                    }
                    rt.flushImmediate();
                    try rt.checkImmediate();
                }
            };
            _ = try RenderEffect.new(scope, Update{ .context = context, .item = item }, Update.run);
            return .{ .owner = scope, .item = item };
        }

        pub fn selected(self: Self, key: Key) !bool {
            const s = self.item.get() orelse return error.Disposed;
            if (s.keys.get(key)) |trigger| {
                try trigger.track();
            } else {
                try s.keys.ensureUnusedCapacity(s.allocator, 1);
                const trigger = try ArcTrigger.new(self.owner.rt);
                errdefer trigger.deinit();
                try trigger.track();
                s.keys.putAssumeCapacity(key, trigger);
            }
            return std.meta.eql(s.current.?, key);
        }

        pub fn remove(self: Self, key: Key) void {
            const s = self.item.get() orelse return;
            if (s.keys.fetchRemove(key)) |entry| entry.value.deinit();
        }

        pub fn clear(self: Self) void {
            if (self.item.get()) |s| s.clear();
        }

        pub fn deinit(self: Self) void {
            self.owner.deinit();
        }
    };
}
