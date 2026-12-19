// Characterization tests. Passing means the reported behavior reproduced.
const std = @import("std");
const t = std.testing;
const h = @import("store.zig");
const d = @import("domain.zig");
const S = h.Store(d.Root, d.Task);

fn exists(s: *S, key: u32) u16 {
    return @intFromBool(s.has(key));
}
fn lookup(s: *S, key: u32) u16 {
    return @intFromBool(s.item(key) != null);
}
fn inspect(task: *d.Task) u32 {
    return task.id;
}
var saved: h.Handle(d.Task) = undefined;
fn inspector(_: *S, _: u32) u16 {
    return if (saved.valid()) saved.child("points").get() else h.missing;
}
test "membership and removal" {
    var s: S = undefined;
    s.init(t.allocator, .{});
    defer s.deinit();
    const a = try s.mount(exists, 1);
    defer s.unmount(a);
    const b = try s.mount(lookup, 1);
    defer s.unmount(b);
    try s.flush();
    saved = try s.append(1, .{ .id = 1, .points = 17 });
    const c = try s.mount(inspector, 0);
    defer s.unmount(c);
    try s.flush();
    std.debug.print("has view={d}, item view={d}\n", .{ a.value.?, b.value.? });
    try t.expectEqual(0, a.value.?);
    try t.expectEqual(1, b.value.?);
    s.remove(0);
    try s.flush();
    std.debug.print("saved view={d}, direct={d}, runs={d}\n", .{ c.value.?, inspector(&s, 0), c.runs });
    try t.expectEqual(17, c.value.?);
    try t.expectEqual(h.missing, inspector(&s, 0));
}

test "removed handle reads the next occupant" {
    var s: S = undefined;
    s.init(t.allocator, .{});
    defer s.deinit();
    const a = try s.append(1, .{ .id = 1 });
    s.remove(0);
    try s.flush();
    _ = try s.append(2, .{ .id = 2 });
    const read = a.get().id;
    const callback = try a.borrow(inspect, .{});
    std.debug.print("valid={}, get={d}, borrow={d}, stale={d}\n", .{ a.valid(), read, callback, s.core.stats.stale });
    try t.expect(!a.valid() and read == 2 and callback == 2);
}

fn replace(p: *u16, s: *S) void {
    s.remove(0);
    s.flush() catch unreachable;
    _ = s.append(2, .{ .id = 2, .points = 20 }) catch unreachable;
    p.* = 99;
}
test "callback outlives its item without keeping a pointer after return" {
    var s: S = undefined;
    s.init(t.allocator, .{});
    defer s.deinit();
    const a = try s.append(1, .{ .id = 1, .points = 10 });
    a.child("points").borrow(replace, .{&s});
    std.debug.print("new points={d}, stale={d}\n", .{ s.item(2).?.get().points, s.core.stats.stale });
    try t.expectEqual(99, s.item(2).?.get().points);
}

test "id can disagree with key" {
    var s: S = undefined;
    s.init(t.allocator, .{});
    defer s.deinit();
    const a = try s.append(1, .{ .id = 1 });
    _ = try s.append(2, .{ .id = 2 });
    a.child("id").set(2);
    try s.flush();
    std.debug.print("keys 1,2 now hold ids {d},{d}\n", .{ s.item(1).?.get().id, s.item(2).?.get().id });
    try t.expectEqual(2, s.item(1).?.get().id);
}
test "retry after first row allocation fails" {
    var s: S = undefined;
    s.init(t.allocator, .{});
    defer s.deinit();
    var each: h.Each(S, .{lookup}) = .{ .s = &s };
    defer each.deinit();
    _ = try s.append(1, .{ .id = 1 });
    var fail = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    s.core.a = fail.allocator();
    try t.expectError(error.OutOfMemory, each.reconcile());
    s.core.a = t.allocator;
    try each.reconcile();
    try s.flush();
    std.debug.print("items={d}, rows after successful retry={d}\n", .{ s.len(), each.rows.items.len });
    try t.expectEqual(0, each.rows.items.len);
}

fn tick(s: *S, _: u32) u16 {
    return @truncate(s.field("next_id").get());
}
test "unrelated edit with missing keys" {
    for ([_]usize{ 1, 1000, 10000 }) |n| {
        var s: S = undefined;
        s.init(t.allocator, .{});
        defer s.deinit();
        const cells = try t.allocator.alloc(*h.Cell, n);
        defer t.allocator.free(cells);
        for (cells, 0..) |*c, i| c.* = try s.mount(lookup, @intCast(i));
        const c = try s.mount(tick, 0);
        defer s.unmount(c);
        try s.flush();
        s.core.stats = .{};
        s.field("next_id").set(2);
        try s.flush();
        std.debug.print("waiting={d} calls={d} edges={d} swept_this_run={}\n", .{ s.waiting.items.len, s.core.stats.calls, s.core.stats.edges, s.swept_at == s.core.ran });
        try t.expect(s.waiting.items.len == n and s.swept_at == s.core.ran and s.core.stats.calls == 1);
        for (cells) |cell| s.unmount(cell);
        try s.flush();
        try t.expectEqual(n, s.waiting.items.len);
    }
}
test "one batch many writes one shared field" {
    for ([_]usize{ 10, 100, 1000 }) |n| {
        var s: S = undefined;
        s.init(t.allocator, .{});
        defer s.deinit();
        const cells = try t.allocator.alloc(*h.Cell, n);
        defer t.allocator.free(cells);
        for (cells) |*c| c.* = try s.mount(tick, 0);
        try s.flush();
        s.core.stats = .{};
        for (0..n) |i| s.field("next_id").set(@intCast(i + 2));
        try s.flush();
        std.debug.print("writes={d} calls={d} edges={d}\n", .{ n, s.core.stats.calls, s.core.stats.edges });
        try t.expectEqual(n * n, s.core.stats.edges);
        for (cells) |cell| s.unmount(cell);
    }
}
