const std = @import("std");
const t = std.testing;
const h = @import("research/proofs/016-handles/store.zig");
const d = @import("research/proofs/016-handles/domain.zig");
const Board = h.Store(d.Root, d.Task);

fn hasKey(s: *Board, key: u32) u16 {
    return @intFromBool(s.has(key));
}

fn foundItem(s: *Board, key: u32) u16 {
    return @intFromBool(s.item(key) != null);
}

test "has and item agree after a watched key arrives" {
    var board: Board = undefined;
    board.init(t.allocator, .{});
    defer board.deinit();
    const badge = try board.mount(hasKey, 7);
    defer board.unmount(badge);
    const control = try board.mount(foundItem, 7);
    defer board.unmount(control);
    try board.flush();
    try t.expectEqual(0, badge.value.?);
    try t.expectEqual(0, control.value.?);
    _ = try board.append(7, .{ .id = 7 });
    try board.flush();
    try t.expectEqual(1, control.value.?);
    try t.expectEqual(1, badge.value.?);
}

fn nextId(s: *Board, _: u32) u16 {
    return @intCast(s.field("next_id").get());
}

test "each reader sees the final value once for a batch of writes" {
    var board: Board = undefined;
    board.init(t.allocator, .{});
    defer board.deinit();
    var cells: [64]*h.Cell = undefined;
    var n: usize = 0;
    defer for (cells[0..n]) |cell| board.unmount(cell);
    for (&cells) |*cell| {
        cell.* = try board.mount(nextId, 0);
        n += 1;
    }
    try board.flush();
    board.core.stats = .{};
    for (2..130) |i| board.field("next_id").set(@intCast(i));
    try board.flush();
    for (cells) |cell| try t.expectEqual(129, cell.value.?);
    std.debug.print("edges={} runs={} cell={} link={} slot={} entry={} row={}\n", .{
        board.core.stats.edges,                                  board.core.stats.calls, @sizeOf(h.Cell),
        @sizeOf(@TypeOf(cells[0].links.?.*)),                    @sizeOf(Board.Slot),    @sizeOf(Board.Entry),
        @sizeOf(h.Each(Board, .{ nextId, nextId, nextId }).Row),
    });
    try t.expectEqual(64, board.core.stats.calls);
}
