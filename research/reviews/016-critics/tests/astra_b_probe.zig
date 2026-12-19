// These assertions document reproduced failures. Run with probe.sh.
const std = @import("std");
const t = std.testing;
const h = @import("store");
const views = @import("views");
const Board = views.Board;
const log = std.debug.print;

fn exists(s: *Board, key: u32) u16 {
    return @intFromBool(s.has(key));
}
fn viaItem(s: *Board, key: u32) u16 {
    return @intFromBool(s.item(key) != null);
}
test "two ways to ask about presence" {
    var s: Board = undefined;
    s.init(t.allocator, .{});
    defer s.deinit();
    const a = try s.mount(exists, 1);
    defer s.unmount(a);
    const b = try s.mount(viaItem, 1);
    defer s.unmount(b);
    try s.flush();
    _ = try s.append(1, .{ .id = 1 });
    try s.flush();
    log("has={d} item={d}\n", .{ a.value.?, b.value.? });
    try t.expectEqual(0, a.value.?);
    try t.expectEqual(1, b.value.?);
}

fn savedView(ctx: *anyopaque, _: u32) u16 {
    const points: *h.Handle(u16) = @ptrCast(@alignCast(ctx));
    return if (points.valid()) points.get() else h.missing;
}
fn foreign(p: *u16) u16 {
    return p.*;
}
test "saved handle read after removal and reuse" {
    var s: Board = undefined;
    s.init(t.allocator, .{});
    defer s.deinit();
    var saved = (try s.append(1, .{ .id = 1, .points = 11 })).child("points");
    const cell = try s.core.mount(savedView, &saved, 0);
    try s.flush();
    s.remove(0);
    try s.flush();
    try t.expect(!saved.valid());
    try t.expectEqual(11, cell.value.?);
    log("removed: cached={d}, fresh={d}. ", .{ cell.value.?, savedView(&saved, 0) });
    s.unmount(cell);
    try s.flush();
    // A fresh mount and run lets the store reconsider released readers.
    const pulse = try s.mount(views.count, 0);
    defer s.unmount(pulse);
    try s.flush();
    _ = try s.append(2, .{ .id = 2, .points = 72 });
    const read = saved.get();
    const called = saved.borrow(foreign, .{});
    log("old get={d} borrow={d} stale={d}\n", .{ read, called, s.core.stats.stale });
    try t.expectEqual(72, read);
    try t.expectEqual(72, called);
}

fn replace(p: *u16, s: *Board) void {
    s.remove(0);
    s.flush() catch unreachable;
    _ = s.append(2, .{ .id = 2, .points = 72 }) catch unreachable;
    p.* = 99;
}
test "reentry during borrow" {
    var s: Board = undefined;
    s.init(t.allocator, .{});
    defer s.deinit();
    const saved = (try s.append(1, .{ .id = 1, .points = 11 })).child("points");
    saved.borrow(replace, .{&s});
    const result = s.item(2).?.get().points;
    log("new row={d} stale={d}\n", .{ result, s.core.stats.stale });
    try t.expectEqual(99, result);
}

test "row identity is mutable" {
    var s: Board = undefined;
    s.init(t.allocator, .{});
    defer s.deinit();
    const a = try s.append(1, .{ .id = 1 });
    _ = try s.append(2, .{ .id = 2 });
    a.child("id").set(2);
    try s.flush();
    log("keys {d},{d} ids {d},{d}\n", .{ s.keyAt(0), s.keyAt(1), s.at(0).get().id, s.at(1).get().id });
    try t.expectEqual(2, s.item(1).?.get().id);
}

test "retry after allocation failure" {
    var s: Board = undefined;
    var f = t.FailingAllocator.init(t.allocator, .{});
    s.init(f.allocator(), .{});
    defer s.deinit();
    var e: h.Each(Board, .{views.points}) = .{ .s = &s };
    defer e.deinit();
    _ = try s.append(1, .{ .id = 1 });
    f.fail_index = f.alloc_index;
    try t.expectError(error.OutOfMemory, e.reconcile());
    f.fail_index = std.math.maxInt(usize);
    try e.reconcile();
    try s.flush();
    log("items={d} rows={d}\n", .{ s.len(), e.rows.items.len });
    try t.expectEqual(0, e.rows.items.len);
}

test "unrelated edit and absent keys" {
    for ([_]u32{ 1, 1000, 10000 }) |n| {
        var s: Board = undefined;
        s.init(t.allocator, .{});
        defer s.deinit();
        const cells = try t.allocator.alloc(*h.Cell, n);
        defer t.allocator.free(cells);
        _ = try s.append(0, .{ .id = 0 });
        const edit = try s.mount(views.points, 0);
        defer s.unmount(edit);
        for (cells, 1..) |*cell, k| cell.* = try s.mount(views.points, @intCast(k));
        try s.flush();
        s.core.stats = .{};
        s.at(0).child("points").set(5);
        const before = s.waiting.items.len;
        try s.flush();
        log("waiting {d} -> {d}, swept at {d}, calls {d}, edges {d}", .{ before, s.waiting.items.len, s.swept_at, s.core.stats.calls, s.core.stats.edges });
        try t.expectEqual(s.core.ran, s.swept_at);
        for (cells) |cell| s.unmount(cell);
        try s.flush();
        log(", after unmount {d}\n", .{s.waiting.items.len});
    }
}
test "shared value and repeated edits before a flush" {
    for ([_]u16{ 10, 100, 1000 }) |n| {
        var s: Board = undefined;
        s.init(t.allocator, .{});
        defer s.deinit();
        const x = (try s.append(1, .{ .id = 1 })).child("points");
        const cells = try t.allocator.alloc(*h.Cell, n);
        defer t.allocator.free(cells);
        for (cells) |*cell| cell.* = try s.mount(views.points, 1);
        try s.flush();
        s.core.stats = .{};
        for (0..n) |i| x.set(@intCast(i + 1));
        try s.flush();
        log("{d}x{d}, calls {d}, edges {d}\n", .{ n, n, s.core.stats.calls, s.core.stats.edges });
        for (cells) |cell| s.unmount(cell);
    }
}

test "count exceeds u16" {
    var s: Board = undefined;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    s.init(arena.allocator(), .{});
    defer s.deinit();
    const count = try s.mount(views.count, 0);
    defer s.unmount(count);
    for (0..65536) |i| _ = try s.append(@intCast(i), .{ .id = @intCast(i) });
    try s.flush();
    log("len {d} count {d}\n", .{ s.len(), count.value.? });
}
