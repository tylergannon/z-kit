//! Compare editing one title with a fill-down that retains each previous
//! title in its note. Exercise the unmodified 023 host in both cases.
const std = @import("std");
const d = @import("domain");
const host = @import("host");
const titles = [_][]const u8{ "Waiting for review", "Approved for release" };

const Counts = struct {
    reads: usize = 0,
    changes: usize = 0,

    fn read(ptr: *anyopaque, _: d.Key) void {
        const self: *Counts = @ptrCast(@alignCast(ptr));
        self.reads += 1;
    }

    fn changed(ptr: *anyopaque, _: d.Key) void {
        const self: *Counts = @ptrCast(@alignCast(ptr));
        self.changes += 1;
    }
};

fn trial(a: std.mem.Allocator, io: std.Io, n: usize, bulk: bool, samples: []u64) !void {
    var store = try host.Store.init(a, n);
    defer store.deinit();
    var counts: Counts = .{};
    store.observer = .{ .user = &counts, .onRead = Counts.read, .onChange = Counts.changed };
    try store.run(0, .{ .replaceAll = titles[0] });
    try store.run(0, .{ .replaceAll = titles[1] });

    // Alternate so both columns change on every fill, including warmup.
    const events: usize = if (bulk) 1 else 1025;
    for (0..samples.len + 2) |i| {
        counts = .{};
        const start = std.Io.Timestamp.now(io, .awake);
        for (0..events) |j| {
            const title = titles[(i + j) % 2];
            try store.run(n / 2, if (bulk) .{ .replaceAll = title } else .{ .edit = title });
        }
        const elapsed = start.durationTo(std.Io.Timestamp.now(io, .awake));
        if (i >= 2) samples[i - 2] = @intCast(@divTrunc(elapsed.nanoseconds, events));
        if (counts.changes != (if (bulk) 2 * n else events) or counts.reads != (if (bulk) n else 0))
            return error.WrongNotificationCount;
        for (store.rows, 0..) |row, k| {
            const current = if (bulk or k == n / 2) i % 2 else 1;
            const old = if (bulk) 1 - current else 0;
            if (!std.mem.eql(u8, row.title, titles[current]) or !std.mem.eql(u8, row.note, titles[old]))
                return error.WrongData;
        }
    }
}

test "check single edit and fill, including prior values and observation counts" {
    var samples: [3]u64 = undefined;
    try trial(std.testing.allocator, std.testing.io, 4, false, &samples);
    try trial(std.testing.allocator, std.testing.io, 4, true, &samples);
}

pub fn main(init: std.process.Init) !void {
    for ([_]usize{ 1000, 10000, 25000, 50000, 100000, 250000 }) |n| {
        for ([_]bool{ false, true }) |bulk| {
            var samples: [15]u64 = undefined;
            try trial(std.heap.smp_allocator, init.io, n, bulk, &samples);
            std.mem.sort(u64, &samples, {}, std.sort.asc(u64));
            std.debug.print("{d} {s} min/median/max ns {d} {d} {d}\n", .{ n, if (bulk) "fill" else "one", samples[0], samples[7], samples[14] });
        }
    }
}
