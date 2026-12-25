//! Owns per-key subscriptions for equality selection. The first render seeds the current key.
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
            const min_sweep_size = 16;

            current: ?Key = null,
            keys: std.array_hash_map.Auto(Key, ArcTrigger) = .empty,
            allocator: std.mem.Allocator,
            next_sweep_at: usize = min_sweep_size,

            fn removeAt(s: *@This(), index: usize) void {
                const trigger = s.keys.values()[index];
                s.keys.swapRemoveAt(index);
                trigger.deinit();
            }

            fn liveTrigger(s: *@This(), key: Key) ?ArcTrigger {
                const index = s.keys.getIndex(key) orelse return null;
                const trigger = s.keys.values()[index];
                if (trigger.hasLiveSubscribers()) return trigger;
                s.removeAt(index);
                return null;
            }

            fn prune(s: *@This()) void {
                // Walk backwards so a swapped-in entry has already been checked.
                var index = s.keys.count();
                while (index > 0) {
                    index -= 1;
                    if (!s.keys.values()[index].hasLiveSubscribers()) s.removeAt(index);
                }
                // Charge each automatic sweep to the new registrations since the
                // last one. Stable live keys need no scan on selection changes.
                s.next_sweep_at = @max(min_sweep_size, s.keys.count() *| 2);
            }

            fn clear(s: *@This()) void {
                for (s.keys.values()) |trigger| trigger.deinit();
                s.keys.clearRetainingCapacity();
                s.next_sweep_at = min_sweep_size;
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
                            if (s.liveTrigger(old)) |trigger| try trigger.notify();
                        }
                        if (s.liveTrigger(next)) |trigger| try trigger.notify();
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
            const rt = self.owner.rt;
            if (!rt.isTracking()) {
                rt.stats.unobserved_reads += 1;
                _ = s.liveTrigger(key);
            } else if (s.keys.get(key)) |trigger| {
                try trigger.track();
            } else {
                if (s.keys.count() >= s.next_sweep_at) s.prune();
                try s.keys.ensureUnusedCapacity(s.allocator, 1);
                const trigger = try ArcTrigger.new(rt);
                errdefer trigger.deinit();
                try trigger.track();
                s.keys.putAssumeCapacityNoClobber(key, trigger);
            }
            return std.meta.eql(s.current.?, key);
        }

        pub fn remove(self: Self, key: Key) void {
            const s = self.item.get() orelse return;
            if (s.keys.getIndex(key)) |index| s.removeAt(index);
        }

        /// Releases triggers whose keys have no live subscribers. This scans
        /// registered keys without allocating or changing the current selection.
        pub fn prune(self: Self) void {
            if (self.item.get()) |s| s.prune();
        }

        pub fn clear(self: Self) void {
            if (self.item.get()) |s| s.clear();
        }

        pub fn deinit(self: Self) void {
            self.owner.deinit();
        }
    };
}
