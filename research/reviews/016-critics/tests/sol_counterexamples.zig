// Independent repros. These tests assert the observed behavior, including defects.
const std = @import("std");
const handles = @import("store.zig");
const t = std.testing;

const Item = struct { points: u16 };
const Board = handles.Store(struct { selected: u16 = 0 }, Item);

fn present(board: *Board, key: u32) u16 {
    return @intFromBool(board.has(key));
}

test "has leaves a presence view stale after insertion" {
    var board: Board = undefined;
    board.init(t.allocator, .{});
    defer board.deinit();
    const cell = try board.mount(present, 1);
    defer board.unmount(cell);
    try board.flush();
    _ = try board.append(1, .{ .points = 5 });
    try board.flush();
    try t.expect(board.has(1));
    try t.expectEqual(@as(?u16, 0), cell.value);
    try t.expectEqual(1, cell.runs);
}

const Captured = struct {
    item: handles.Handle(Item),

    fn read(ctx: *anyopaque, _: u32) u16 {
        const self: *Captured = @ptrCast(@alignCast(ctx));
        return if (self.item.valid()) self.item.child("points").get() else handles.missing;
    }
};

test "retiring an item leaves a view reading its captured handle stale" {
    var board: Board = undefined;
    board.init(t.allocator, .{});
    defer board.deinit();
    var captured: Captured = .{ .item = try board.append(1, .{ .points = 17 }) };
    const cell = try board.core.mount(Captured.read, &captured, 0);
    defer board.unmount(cell);
    try board.flush();

    board.remove(0);
    try board.flush();
    try t.expect(!captured.item.valid());
    try t.expectEqual(@as(?u16, 17), cell.value);
    try t.expectEqual(1, cell.runs);
}

test "a stale get returns the next item's value" {
    var board: Board = undefined;
    board.init(t.allocator, .{});
    defer board.deinit();

    const old = try board.append(1, .{ .points = 17 });
    board.remove(0);
    try board.flush();
    _ = try board.append(2, .{ .points = 99 });
    try t.expect(!old.valid());
    try t.expectEqual(99, old.child("points").get());
    try t.expectEqual(1, board.core.stats.stale);
}

fn absent(board: *Board, key: u32) u16 {
    return if (board.item(key)) |item| item.child("points").get() else handles.missing;
}

fn selected(board: *Board, _: u32) u16 {
    return board.field("selected").get();
}

test "unrelated leaf edits trigger a sweep of every watched missing key" {
    const count = 4096;
    var board: Board = undefined;
    board.init(t.allocator, .{});
    defer board.deinit();
    var cells: [count]*handles.Cell = undefined;
    var mounted: usize = 0;
    defer for (cells[0..mounted]) |cell| board.unmount(cell);
    for (&cells, 1..) |*cell, key| {
        cell.* = try board.mount(absent, @intCast(key));
        mounted += 1;
    }
    const cell = try board.mount(selected, 0);
    defer board.unmount(cell);
    try board.flush();
    try t.expectEqual(count, board.waiting.items.len);
    try t.expect(!board.unswept);

    for (1..4) |value| {
        const before = board.swept_at;
        board.field("selected").set(@intCast(value));
        try board.flush();
        try t.expectEqual(before + 1, board.swept_at);
        try t.expectEqual(count, board.waiting.items.len);
    }
    try t.expectEqual(@as(?u16, 3), cell.value);
    try t.expectEqual(1, cells[0].runs);
}

const TextItem = struct { title: []const u8, points: u16 };
const TextBoard = handles.Store(struct {}, TextItem);

fn textPoints(board: *TextBoard, key: u32) u16 {
    return board.item(key).?.child("points").get();
}

fn editTitleAndPoints(item: *TextItem) void {
    item.title = "new";
    item.points = 20;
}

test "borrow leaves a later numeric edit unannounced when copying text fails" {
    var fail = std.testing.FailingAllocator.init(t.allocator, .{});
    var board: TextBoard = undefined;
    board.init(fail.allocator(), .{});
    defer board.deinit();
    const item = try board.append(1, .{ .title = "old", .points = 10 });
    const cell = try board.mount(textPoints, 1);
    defer board.unmount(cell);
    try board.flush();

    fail.fail_index = fail.alloc_index;
    try t.expectError(error.OutOfMemory, item.borrow(editTitleAndPoints, .{}));
    try board.flush();
    try t.expectEqualStrings("old", item.child("title").get());
    try t.expectEqual(20, item.child("points").get());
    try t.expectEqual(@as(?u16, 10), cell.value);
}

test "a failed second cell mount leaves the first cell stranded and retry skips the row" {
    const Rows = handles.Each(Board, .{ absent, absent });
    var fail = std.testing.FailingAllocator.init(t.allocator, .{});
    var board: Board = undefined;
    board.init(fail.allocator(), .{});
    defer board.deinit();
    var rows: Rows = .{ .s = &board };
    defer rows.deinit();

    _ = try board.append(1, .{ .points = 17 });
    try rows.rows.ensureUnusedCapacity(board.core.a, 1);
    try rows.by_key.ensureUnusedCapacity(board.core.a, 1);
    fail.fail_index = fail.alloc_index + 1;
    try t.expectError(error.OutOfMemory, rows.reconcile());
    fail.fail_index = std.math.maxInt(usize);
    // Release the stranded cell on exit so the repro can check teardown.
    defer if (rows.rows.items.len == 0) {
        if (board.core.first) |cell| board.unmount(cell);
    };
    try rows.reconcile();
    try t.expectEqual(1, board.len());
    try t.expectEqual(0, rows.rows.items.len);
    try t.expectEqual(1, board.core.living);
}

const Pair = handles.Store(struct { left: u16 = 1, right: u16 = 2 }, Item);

fn viewThatSwaps(pair: *Pair, _: u32) u16 {
    const left = pair.field("left");
    const observed = left.get();
    if (observed == 1) left.swap(pair.field("right"));
    return observed;
}

test "a swap during a view runs but the view loses its own wakeup" {
    var pair: Pair = undefined;
    pair.init(t.allocator, .{});
    defer pair.deinit();
    const cell = try pair.mount(viewThatSwaps, 0);
    defer pair.unmount(cell);
    try pair.flush();
    try pair.flush();
    try t.expectEqual(2, pair.field("left").get());
    try t.expectEqual(@as(?u16, 1), cell.value);
}

test "text swap across two stores transfers the allocation across owners" {
    var a_bytes: [4096]u8 = undefined;
    var b_bytes: [4096]u8 = undefined;
    var a = std.heap.FixedBufferAllocator.init(&a_bytes);
    var b = std.heap.FixedBufferAllocator.init(&b_bytes);
    var first: TextBoard = undefined;
    var second: TextBoard = undefined;
    first.init(a.allocator(), .{});
    defer first.deinit();
    second.init(b.allocator(), .{});
    defer second.deinit();
    const left = (try first.append(1, .{ .title = "alpha", .points = 0 })).child("title");
    const right = (try second.append(1, .{ .title = "beta", .points = 0 })).child("title");

    const original_left = left.get();
    const original_right = right.get();
    left.swap(right);
    defer left.swap(right);
    try t.expect(left.get().ptr == original_right.ptr);
    try t.expect(right.get().ptr == original_left.ptr);
}
