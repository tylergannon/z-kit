//! Critic's timings. Run: zig build-exe -OReleaseFast crit_bench.zig && ./crit_bench
const std = @import("std");
const h = @import("store.zig");
const Card = struct { id: u32, n: u16 = 0, done: bool = false, title: []const u8 = "" };
const S = h.Store(struct { x: u32 = 0 }, Card);
fn nView(s: *S, key: u32) u16 {
    const c = s.item(key) orelse return h.missing;
    return c.child("n").get();
}
fn dView(s: *S, key: u32) u16 {
    const c = s.item(key) orelse return h.missing;
    return @intFromBool(c.child("done").get());
}
fn now() u64 {
    var ts: std.posix.timespec = undefined;
    _ = std.posix.system.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * 1_000_000_000 + @as(u64, @intCast(ts.nsec));
}
pub fn main() !void {
    const a = std.heap.smp_allocator;
    for ([_]usize{ 1_000, 10_000, 100_000 }) |n| {
        var best_mount: u64 = std.math.maxInt(u64);
        var best_all: u64 = std.math.maxInt(u64);
        var best_plain: u64 = std.math.maxInt(u64);
        for (0..7) |_| {
            var s: S = undefined;
            s.init(a, .{});
            const E = h.Each(S, .{ nView, dView, nView });
            var e: E = .{ .s = &s };
            var t = now();
            for (0..n) |i| _ = try s.append(@intCast(i), .{ .id = @intCast(i) });
            try e.reconcile();
            try s.flush();
            best_mount = @min(best_mount, now() - t);
            t = now();
            for (0..n) |i| s.at(i).child("done").set(true); // "select all"
            try s.flush();
            best_all = @min(best_all, now() - t);
            const plain = try a.alloc(Card, n);
            defer a.free(plain);
            for (plain, 0..) |*p, i| p.* = .{ .id = @intCast(i) };
            t = now();
            for (plain) |*p| p.done = true;
            std.mem.doNotOptimizeAway(plain.ptr);
            best_plain = @min(best_plain, now() - t);
            e.deinit();
            s.deinit();
        }
        std.debug.print("{d:>7} items: load+mount {d:>9.1} us ({d} ns/item) | mark all done {d:>9.1} us ({d} ns/item) | plain loop {d:.1} us\n", .{ n, @as(f64, @floatFromInt(best_mount)) / 1000, best_mount / n, @as(f64, @floatFromInt(best_all)) / 1000, best_all / n, @as(f64, @floatFromInt(best_plain)) / 1000 });
    }
}
