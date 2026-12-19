//! Critic's tests. Run: zig test crit_break.zig
const std = @import("std");
const h = @import("store.zig");

const Card = struct { id: u32, n: u16 = 0, title: []const u8 = "", sub: []const u8 = "" };
const Root = struct { x: u32 = 0 };
const S = h.Store(Root, Card);

fn nView(s: *S, key: u32) u16 {
    const c = s.item(key) orelse return h.missing;
    return c.child("n").get();
}

// 1. A handle kept after its item is removed reads ANOTHER item's data.
test "stale handle reads a different item" {
    const a = std.testing.allocator;
    var s: S = undefined;
    s.init(a, .{});
    defer s.deinit();
    const old = try s.append(1, .{ .id = 1, .n = 11, .title = "alice" });
    s.remove(0);
    try s.flush(); // slot goes back on the free list
    _ = try s.append(2, .{ .id = 2, .n = 22, .title = "bob" });
    const got = old.get(); // handle was made for key 1
    std.debug.print("\n[1] stale handle for key 1 reads id={d} n={d} title={s} valid={} stale_count={d}\n", .{ got.id, got.n, got.title, old.valid(), s.core.stats.stale });
    try std.testing.expectEqual(@as(u32, 2), got.id);
}

// 2. Swapping two text fields with one whole-item set reads freed memory.
test "whole-item set that swaps two texts" {
    var dbg: std.heap.DebugAllocator(.{}) = .init;
    const a = dbg.allocator();
    var s: S = undefined;
    s.init(a, .{});
    const c = try s.append(1, .{ .id = 1, .title = "first-title", .sub = "second-sub!" });
    const v = c.get();
    try c.set(.{ .id = v.id, .n = v.n, .title = v.sub, .sub = v.title });
    const now = c.get();
    std.debug.print("[2] after swap-by-set: title={s} sub bytes={any}\n", .{ now.title, now.sub });
    try std.testing.expect(!std.mem.eql(u8, now.sub, "first-title"));
    s.deinit();
}

// 3. Memory per item with three views per item.
test "bytes per item" {
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s: S = undefined;
    s.init(a, .{});
    const E = h.Each(S, .{ nView, nView, nView });
    var e: E = .{ .s = &s };
    const n = 100_000;
    for (0..n) |i| {
        _ = try s.append(@intCast(i), .{ .id = @intCast(i) });
        try e.reconcile();
    }
    try s.flush();
    std.debug.print("[3] plain item {d} B, slot {d} B, cell {d} B; arena holds {d} B per item at {d} items with 3 views\n", .{ @sizeOf(Card), @sizeOf(S.Slot), @sizeOf(h.Cell), arena.queryCapacity() / n, n });
}

// 4. Reading a whole struct in a view makes one subscription per field.
const Wide = struct { id: u32, a: u16 = 0, b: u16 = 0, c: u16 = 0, d: u16 = 0, e: u16 = 0, f: u16 = 0, g: u16 = 0 };
const W = h.Store(Root, Wide);
fn wholeView(s: *W, key: u32) u16 {
    const it = s.item(key) orelse return h.missing;
    return it.get().a; // shows only `a`
}
test "whole-struct read over-subscribes" {
    const a = std.testing.allocator;
    var s: W = undefined;
    s.init(a, .{});
    defer s.deinit();
    const it = try s.append(1, .{ .id = 1 });
    const cell = try s.mount(wholeView, 1);
    defer s.unmount(cell);
    try s.flush();
    const before = cell.runs;
    it.child("g").set(9); // a field the view does not show
    try s.flush();
    std.debug.print("[4] view showing .a reran {d} time(s) after a write to .g\n", .{cell.runs - before});
    try std.testing.expectEqual(@as(usize, 1), cell.runs - before);
}
