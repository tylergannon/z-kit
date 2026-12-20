//! Cost of a handler and a reader with a counting observer. No widget or
//! dependency graph is included. Replay each sequence twice to restore state.
const std = @import("std");
const d = @import("domain");
const app = @import("app");

const Counter = struct {
    reads: usize = 0,
    writes: usize = 0,

    fn record(ptr: *anyopaque, access: d.Context.Access, _: usize, _: d.Field) void {
        const self: *Counter = @ptrCast(@alignCast(ptr));
        switch (access) {
            .read => self.reads += 1,
            .write => self.writes += 1,
        }
    }
};

noinline fn event(ctx: *d.Context, row: *d.Task) u32 {
    app.toggle(ctx, row);
    return app.badge(ctx, row);
}

fn measure(io: std.Io, strategy: []const u8, size: usize, random: bool) !void {
    const a = std.heap.smp_allocator;
    const rows = try a.alloc(d.Task, size);
    defer a.free(rows);
    @memset(rows, .{ .points = 1 });
    const indices = try a.alloc(usize, 131072);
    defer a.free(indices);
    var prng = std.Random.DefaultPrng.init(19);
    for (indices) |*index| index.* = if (random) prng.random().uintLessThan(usize, size) else size / 2;
    var counter: Counter = .{};
    var ctx: d.Context = .{ .rows = rows, .notify = Counter.record, .user = &counter };
    var samples: [9]u64 = undefined;
    for (&samples) |*sample| {
        counter = .{};
        var sum: u64 = 0;
        const start = std.Io.Timestamp.now(io, .awake);
        for (0..2) |_| {
            for (indices) |index| sum += event(&ctx, &rows[index]);
        }
        const elapsed = start.durationTo(std.Io.Timestamp.now(io, .awake));
        if (sum != indices.len or counter.writes != 2 * indices.len or counter.reads != 5 * indices.len)
            return error.WrongResult;
        sample.* = @intCast(elapsed.nanoseconds);
    }
    for (rows) |row| if (row.done) return error.Stale;
    std.mem.sort(u64, &samples, {}, std.sort.asc(u64));
    const ns = @as(f64, @floatFromInt(samples[samples.len / 2])) / @as(f64, @floatFromInt(2 * indices.len));
    std.debug.print("{s} {s} {d} rows {d:.2} ns/event\n", .{ strategy, if (random) "random" else "same", size, ns });
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    for ([_]usize{ 1000, 100000, 1000000 }) |n| {
        try measure(init.io, args[1], n, false);
        try measure(init.io, args[1], n, true);
    }
}
