const std = @import("std");
const store = @import("store.zig");

const Root = struct { count: u16 = 0 };
const Item = struct { val: u16 = 0, title: store.Text = "" };

test "stale handle get() reads a different item's data after slot reuse" {
    var s: store.Store(Root, Item) = undefined;
    s.init(std.testing.allocator, .{});
    defer s.deinit();

    const h_old = try s.append(1, .{ .val = 111, .title = "first" });
    s.remove(0);
    try s.flush(); // sweeps slot 1 onto s.free

    // Insert a completely different item (key 2); it reuses the freed slot.
    _ = try s.append(2, .{ .val = 222, .title = "second" });

    // h_old is stale, yet get() silently returns item 2's value and title!
    try std.testing.expect(!h_old.valid());
    const leaked = h_old.get();
    try std.testing.expectEqual(@as(u16, 222), leaked.val);
    try std.testing.expectEqualStrings("second", leaked.title);
    try std.testing.expectEqual(@as(usize, 1), s.core.stats.stale);
}

test "stale handle borrow() passes a different item's data to foreign code" {
    var s: store.Store(Root, Item) = undefined;
    s.init(std.testing.allocator, .{});
    defer s.deinit();

    const h_old = try s.append(1, .{ .val = 111, .title = "first" });
    s.remove(0);
    try s.flush();
    _ = try s.append(2, .{ .val = 999, .title = "secret" });

    const reader = struct {
        fn readVal(it: *Item) u16 {
            return it.val;
        }
    }.readVal;

    const got = try h_old.borrow(reader, .{});
    try std.testing.expectEqual(@as(u16, 999), got);
}

test "clear() + flush() never frees pooled Slot memory" {
    var s: store.Store(Root, Item) = undefined;
    s.init(std.testing.allocator, .{});
    defer s.deinit();

    for (0..1000) |i| {
        _ = try s.append(@intCast(i), .{ .val = 1 });
    }
    s.clear();
    try s.flush();

    // Count slots still held in s.made
    var count: usize = 0;
    var cur = s.made;
    while (cur) |slot| : (cur = slot.made) count += 1;
    try std.testing.expectEqual(@as(usize, 1000), count);
    try std.testing.expectEqual(@as(usize, 0), s.order.items.len);
}
