//! One badge counts urgent completed tasks. Rename a hidden task,
//! then complete tasks. Feed 023 observation keys into 016's Core.
const std = @import("std");
const d = @import("domain");
const core = @import("core");
const view = @import("view");
const plain = @import("plain");
const Mode = enum { scan, direct, copied };
const Heads = [std.meta.tags(d.Field).len]core.Head;

const Badge = struct {
    graph: core.Core,
    mode: Mode,
    rows: []d.Task,
    heads: []Heads,
    reads: usize = 0,

    fn read(ptr: *anyopaque, key: d.Key) void {
        const self: *Badge = @ptrCast(@alignCast(ptr));
        self.reads += 1;
        self.graph.track(&self.heads[key.slot][@backingInt(key.field)]);
    }

    fn change(ptr: *anyopaque, key: d.Key) void {
        const self: *Badge = @ptrCast(@alignCast(ptr));
        self.graph.wake(&self.heads[key.slot][@backingInt(key.field)]);
    }

    fn context(self: *Badge) d.Context {
        return .{ .rows = self.rows, .allocator = self.graph.a, .observer = .{
            .user = self,
            .onRead = read,
            .onChange = change,
        } };
    }

    fn count(ptr: *anyopaque, _: u32) u16 {
        const self: *Badge = @ptrCast(@alignCast(ptr));
        var ctx = self.context();
        var n: u16 = 0;
        for (0..self.rows.len) |i| {
            const match = switch (self.mode) {
                .direct => view.direct(&ctx, self.rows, i),
                .copied => view.copied(&ctx, self.rows, i),
                .scan => plain.direct(self.rows, i),
            };
            n += @intFromBool(match);
        }
        return n;
    }
};

fn trial(a: std.mem.Allocator, io: std.Io, n: usize, mode: Mode, samples: []u64, completions: []u64) !void {
    const rows = try a.alloc(d.Task, n);
    defer a.free(rows);
    for (rows, 0..) |*row, i| row.* = .{ .done = i % 2 == 0, .flags = .{ .urgent = i % 5 == 0 } };
    defer for (rows) |*row| row.deinit(a);
    const heads = try a.alloc(Heads, n);
    defer a.free(heads);
    @memset(heads, @splat(.{}));
    var badge: Badge = .{ .graph = .{ .a = a }, .mode = mode, .rows = rows, .heads = heads };
    defer badge.graph.deinit();
    const cell = try badge.graph.mount(Badge.count, &badge, 0);
    defer badge.graph.unmount(cell);
    try badge.graph.flush();
    if (cell.value.? != n / 10) return error.WrongTotal;
    for (0..samples.len + 2) |i| {
        badge.reads = 0;
        const runs = cell.runs;
        const title: []const u8 = if (i % 2 == 0) "Buy mil" else "Buy milk";
        const start = std.Io.Timestamp.now(io, .awake);
        var ctx = badge.context();
        view.rename(&ctx, &rows[1], title);
        try ctx.commit();
        try badge.graph.flush();
        const total = if (mode == .scan) Badge.count(&badge, 0) else cell.value.?;
        const elapsed = start.durationTo(std.Io.Timestamp.now(io, .awake));
        if (i >= 2) samples[i - 2] = @intCast(elapsed.nanoseconds);
        if (total != n / 10 or !std.mem.eql(u8, rows[1].title, title)) return error.WrongValue;
        if (cell.runs != runs + @as(usize, @intFromBool(mode == .copied)) or
            badge.reads != (if (mode == .copied) 6 * n else 0)) return error.WrongObservations;
    }
    // Complete a different unfinished row on each pass. Every fifth
    // one is urgent, other edits change dependencies but leave the count equal.
    var expected = n / 10;
    for (0..completions.len + 2) |i| {
        const index = 2 * i + 1;
        if (rows[index].flags.urgent) expected += 1;
        badge.reads = 0;
        const runs = cell.runs;
        const start = std.Io.Timestamp.now(io, .awake);
        var ctx = badge.context();
        view.finish(&ctx, &rows[index]);
        try ctx.commit();
        try badge.graph.flush();
        const total = if (mode == .scan) Badge.count(&badge, 0) else cell.value.?;
        const elapsed = start.durationTo(std.Io.Timestamp.now(io, .awake));
        if (i >= 2) completions[i - 2] = @intCast(elapsed.nanoseconds);
        if (total != expected or !rows[index].done) return error.Stale;
        const wanted_reads: usize = switch (mode) {
            .scan => 0,
            .direct => n + n / 2 + i + 1,
            .copied => 6 * n,
        };
        if (cell.runs != runs + @as(usize, @intFromBool(mode != .scan)) or
            badge.reads != wanted_reads) return error.WrongObservations;
    }
}

test "title leaves count alone, completing an urgent task increments it" {
    var samples: [3]u64 = undefined;
    var completions: [3]u64 = undefined;
    for (std.meta.tags(Mode)) |mode| try trial(std.testing.allocator, std.testing.io, 20, mode, &samples, &completions);
}

fn report(n: usize, mode: Mode, action: []const u8, samples: []u64) void {
    std.mem.sort(u64, samples, {}, std.sort.asc(u64));
    std.debug.print("{d} {s} {s} min/median/max ns {d} {d} {d}\n", .{ n, @tagName(mode), action, samples[0], samples[samples.len / 2], samples[samples.len - 1] });
}

pub fn main(init: std.process.Init) !void {
    for ([_]usize{ 1000, 10000, 50000, 100000, 250000, 500000 }) |n| {
        for (std.meta.tags(Mode)) |mode| {
            var samples: [15]u64 = undefined;
            var completions: [15]u64 = undefined;
            try trial(std.heap.smp_allocator, init.io, n, mode, &samples, &completions);
            report(n, mode, "rename", &samples);
            report(n, mode, "finish", &completions);
        }
    }
}
