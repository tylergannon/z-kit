//! Time actual command dispatch through consumption by the retained text host.
//! No drawing. Count publication work separately from the application's lookup.
const std = @import("std");
const d = @import("domain");
const mode = @import("engine.zig").Mode;
const Harness = @import("harness.zig").Harness;
const Work = enum { flag, rename, selection, filtered };
const Result = struct { time: u64, calls: usize, visited: usize, allocs: usize, retained: usize, compared: usize, copied: usize };

fn run(io: std.Io, comptime method: mode, comptime hint: bool, n: usize, work: Work) !Result {
    var counter = std.testing.FailingAllocator.init(std.heap.smp_allocator, .{});
    var h = Harness(method, hint).init(counter.allocator());
    defer h.deinit();
    // Setup and the initial mount are outside the measured interval.
    for (0..n) |i| {
        try h.editor.apply(.{ .insert = .{ .title = "first draft", .owner = if (work == .filtered and i >= 8) "Assigned" else null } });
    }
    if (work == .filtered) try h.editor.apply(.{ .set_filter = .unassigned });
    try h.editor.apply(.{ .select = 1 });
    try h.apply(.{ .set_inspector_open = true });
    const target = if (work == .filtered) @as(usize, 8) else n;
    const iterations = if (n <= 64) @as(usize, 1024) else if (n <= 512) @as(usize, 128) else 48;
    var timings: [7]u64 = undefined;
    var result: Result = undefined;
    for (&timings) |*sample| {
        var calls: usize = 0;
        var visited: usize = 0;
        var patches: usize = 0;
        var compared: usize = 0;
        var copied: usize = 0;
        const before = counter.allocations;
        const start = std.Io.Timestamp.now(io, .awake);
        for (0..iterations) |i| {
            const odd = i % 2 == 1;
            const cmd: d.Command = switch (work) {
                .flag, .filtered => .{ .set_urgent = .{ .id = target, .urgent = !odd } },
                .rename => .{ .rename = .{ .id = target, .title = if (odd) "first draft" else "final draft" } },
                .selection => .{ .select = if (odd) 1 else target },
            };
            try h.apply(cmd);
            const s = h.host.stats;
            calls += s.calls();
            visited += s.visited;
            patches += s.mounted + s.removed + s.replaced;
            compared += s.input.compared_bytes;
            copied += s.input.copied_bytes;
        }
        const end = std.Io.Timestamp.now(io, .awake);
        sample.* = @intCast(start.durationTo(end).nanoseconds);
        if (patches != iterations * @as(usize, if (work == .selection) 2 else 1)) return error.WrongPatchCount;
        if (h.count() != if (work == .filtered) @as(usize, 8) else n) return error.WrongVisibility;
        if (h.text(target, "attention") != null or !std.mem.eql(u8, "first draft", h.text(target, "title").?)) return error.WrongLastValue;
        result = .{ .time = 0, .visited = visited / iterations, .calls = calls / iterations, .allocs = (counter.allocations - before) * 1000 / iterations, .retained = counter.allocated_bytes - counter.freed_bytes, .compared = compared / iterations, .copied = copied / iterations };
    }
    std.mem.sort(u64, &timings, {}, std.sort.asc(u64));
    result.time = timings[timings.len / 2] / iterations;
    return result;
}

pub fn main(init: std.process.Init) !void {
    std.debug.print("work rows strategy hints ns/event visited calls allocs/1000 live_bytes compared copied\n", .{});
    inline for ([_]Work{ .flag, .filtered, .rename, .selection }) |work| {
        for ([_]usize{ 32, 512, 2048 }) |n| {
            inline for (.{ mode.plain, mode.whole, mode.dynamic }) |m| {
                inline for (.{ false, true }) |h| {
                    if (h and (m == .whole or work == .rename or work == .selection)) continue;
                    const stats = try run(init.io, m, h, n, work);
                    std.debug.print("{s} {d} {s} {} {d} {d} {d} {d} {d} {d} {d}\n", .{ @tagName(work), n, @tagName(m), h, stats.time, stats.visited, stats.calls, stats.allocs, stats.retained, stats.compared, stats.copied });
                }
            }
        }
    }
}
