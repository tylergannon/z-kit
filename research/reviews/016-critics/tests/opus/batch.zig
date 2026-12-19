const std = @import("std");
const h = @import("store");
const Item = struct { id: u32, n: u16 = 0 };
const S = h.Store(struct { x: u16 = 0 }, Item);
fn v0(s: *S, id: u32) u16 { const it = s.item(id) orelse return h.missing; return it.child("n").get(); }
fn v1(s: *S, id: u32) u16 { const it = s.item(id) orelse return h.missing; return it.child("n").get() +% 1; }
fn v2(s: *S, id: u32) u16 { const it = s.item(id) orelse return h.missing; return it.child("n").get() +% 2; }
const E = h.Each(S, .{ v0, v1, v2 });
pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const a = std.heap.smp_allocator;
    for ([_]usize{ 1_000, 100_000 }) |N| {
        var s: S = undefined;
        s.init(a, .{});
        var e: E = .{ .s = &s };
        var key: u32 = 1;
        for (0..N) |_| { _ = try s.append(key, .{ .id = key }); key += 1; }
        try e.reconcile(); try s.flush();
        for ([_]usize{ 1, 2, 10 }) |k| {
            var times: [7]u64 = undefined;
            for (&times) |*tm| {
                const start = std.Io.Timestamp.now(io, .awake);
                for (0..k) |_| { _ = try s.append(key, .{ .id = key }); key += 1; }
                try e.reconcile(); try s.flush();
                tm.* = @intCast(start.durationTo(std.Io.Timestamp.now(io, .awake)).nanoseconds);
            }
            std.mem.sort(u64, &times, {}, std.sort.asc(u64));
            std.debug.print("N={d}: append {d} in one event: median {d} ns\n", .{ N, k, times[3] });
        }
        // remove by key (the trash-can-on-a-row case): key near the end
        var times: [7]u64 = undefined;
        for (&times) |*tm| {
            const target = s.order.items[s.order.items.len - 1].key;
            const start = std.Io.Timestamp.now(io, .awake);
            _ = s.removeKey(target);
            try e.reconcile(); try s.flush();
            tm.* = @intCast(start.durationTo(std.Io.Timestamp.now(io, .awake)).nanoseconds);
        }
        std.mem.sort(u64, &times, {}, std.sort.asc(u64));
        std.debug.print("N={d}: removeKey of the last item: median {d} ns\n", .{ N, times[3] });
    }
}
