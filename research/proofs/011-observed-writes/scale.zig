//! Count actual subscribers traversed. Include all mounted cell and edge
//! allocations. A separate stress case intentionally creates a hot source.
const std = @import("std");
const r = @import("runtime");
const ui = @import("generated");
const raw = @import("original");

fn exercise(io: std.Io, n: usize, shared: bool) !void {
    var count = std.testing.FailingAllocator.init(std.heap.smp_allocator, .{});
    const a = count.allocator();
    var s = try r.Store.init(a, n);
    defer s.deinit();
    var cells: std.ArrayList(*r.Cell) = .empty;
    defer {
        for (cells.items) |v| s.unmount(v);
        cells.deinit(a);
    }
    try cells.ensureTotalCapacity(a, n * 4 + 1);
    for (0..n) |i| {
        inline for (.{ ui.badge, ui.alert, ui.summary, ui.points }) |view| {
            cells.appendAssumeCapacity(try s.mount(view, if (shared) 0 else i));
        }
    }
    cells.appendAssumeCapacity(try s.mount(ui.inspector, 0));
    try s.flush();
    const live = count.allocated_bytes - count.freed_bytes;
    const before = count.allocations;
    const iters: usize = if (shared) 20 else 2048;
    const expected: usize = if (shared) 2 * n else 2;
    var timings: [7]u64 = undefined;
    var random = std.Random.DefaultPrng.init(4138);
    const rng = random.random();
    var last: usize = 0;
    for (&timings) |*time| {
        s.stats = .{};
        const start = std.Io.Timestamp.now(io, .awake);
        for (0..iters) |_| {
            last = if (shared) 0 else rng.uintLessThan(usize, n);
            ui.toggle(&s, last);
            try s.flush();
        }
        time.* = @intCast(start.durationTo(std.Io.Timestamp.now(io, .awake)).nanoseconds);
        if (s.stats.calls != expected * iters or s.stats.patches != expected * iters or s.stats.edges != expected * iters or s.stats.lookups != 3 * iters or s.stats.writes != iters) return error.UnexpectedWork;
        if (cells.items[last * 4 + 1].value.? != raw.alert(&s.data, last)) return error.WrongValue;
    }
    // Outside the timed loop, independently check every final cell.
    for (0..n) |i| {
        inline for (.{ raw.badge, raw.alert, raw.summary, raw.points }, 0..) |view, j| {
            if (view(&s.data, if (shared) 0 else i) != cells.items[i * 4 + j].value.?) return error.Stale;
        }
    }
    std.mem.sort(u64, &timings, {}, std.sort.asc(u64));
    std.debug.print("{s} {d} {d} {d} {d} {d} {d} {d} {d}\n", .{
        if (shared) "fanout" else "random", n,                     cells.items.len,       live,
        s.stats.lookups / iters,            s.stats.edges / iters, s.stats.calls / iters, count.allocations - before,
        timings[3] / iters,
    });
}
pub fn main(init: std.process.Init) !void {
    std.debug.print("work rows cells live_bytes key_lookups edges calls total_extra_allocs ns/edit\n", .{});
    for ([_]usize{ 32, 2048, 10000 }) |n| try exercise(init.io, n, false);
    for ([_]usize{ 32, 2048, 10000 }) |n| try exercise(init.io, n, true);
}
