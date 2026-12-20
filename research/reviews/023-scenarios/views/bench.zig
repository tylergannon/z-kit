// One mounted subtotal over a stable task pool. No widgets or graph.
const std = @import("std");
const d = @import("domain");
const app = @import("app");
const plain = @import("plain");
const Mode = enum { plain_scan, observed_scan, observed_pair };

const Changes = struct {
    reads: usize = 0,
    slots: [2]usize = undefined, // movePoint writes two distinct slots here.
    count: usize = 0,

    fn record(raw: *anyopaque, access: d.Context.Access, slot: usize, _: d.Field) void {
        const self: *Changes = @ptrCast(@alignCast(raw));
        switch (access) {
            .read => self.reads += 1,
            .write => {
                if (self.count >= self.slots.len) @panic("extra write");
                self.slots[self.count] = slot;
                self.count += 1;
            },
        }
    }
};

fn reference(rows: []const d.Task) u64 {
    var total: u64 = 0;
    for (rows) |*row| total += plain.badge(row);
    return total;
}

noinline fn transfer(comptime mode: Mode, ctx: *d.Context, changes: *Changes, cache: []u32, before: u64, from: usize, to: usize) u64 {
    const rows = ctx.rows;
    if (mode == .plain_scan) {
        plain.movePoint(&rows[from], &rows[to]);
        return reference(rows);
    }
    changes.count = 0;
    app.movePoint(ctx, &rows[from], &rows[to]);
    if (changes.count != 2) @panic("missing write");
    var total: u64 = 0;
    if (mode == .observed_scan) {
        for (rows) |*row| total += app.badge(ctx, row);
    } else {
        total = before;
        for (changes.slots) |i| {
            total -= cache[i];
            cache[i] = app.badge(ctx, &rows[i]);
            total += cache[i];
        }
    }
    return total;
}

fn initialize(rows: []d.Task, cache: []u32) void {
    for (rows, cache, 0..) |*row, *value, i| {
        row.* = .{ .done = i % 4 != 3, .points = 8 };
        value.* = plain.badge(row);
    }
}

test "completed subtotal follows two changed slots even when one task is hidden" {
    inline for ([_]Mode{ .plain_scan, .observed_scan, .observed_pair }) |mode| {
        var rows: [100]d.Task = undefined;
        var cache: [100]u32 = undefined;
        initialize(&rows, &cache);
        var expected = rows;
        var changes: Changes = .{};
        var ctx: d.Context = .{ .rows = &rows, .notify = Changes.record, .user = &changes };
        var total = reference(&rows);
        for (0..50) |i| {
            plain.movePoint(&expected[i], &expected[99 - i]);
            total = transfer(mode, &ctx, &changes, &cache, total, i, 99 - i);
            try std.testing.expectEqual(reference(&expected), total);
        }
        try std.testing.expectEqualSlices(d.Task, &expected, &rows);
    }
}

fn measure(io: std.Io, comptime mode: Mode, n: usize) !void {
    const a = std.heap.smp_allocator;
    const rows = try a.alloc(d.Task, n);
    defer a.free(rows);
    const cache = try a.alloc(u32, n);
    defer a.free(cache);
    initialize(rows, cache);
    const initial = reference(rows);
    const pairs = try a.alloc(usize, if (mode == .observed_pair) 65536 else @max(16, 8000000 / n));
    defer a.free(pairs);
    var rng = std.Random.DefaultPrng.init(42);
    var expected: u64 = initial * pairs.len * 2;
    var expected_reads: usize = 0;
    for (pairs) |*i| {
        i.* = 2 * rng.random().uintLessThan(usize, n / 2);
        // Even donor is done. Half of recipients are unfinished.
        const hidden = !rows[i.* + 1].done;
        if (hidden) expected -= 1;
        expected_reads += 2 * @as(usize, switch (mode) {
            .plain_scan => 0,
            .observed_scan => 2 + n + n / 4 * 3,
            .observed_pair => if (hidden) 5 else 6,
        });
    }
    var samples: [9]u64 = undefined;
    for (&samples) |*sample| {
        var changes: Changes = .{};
        var ctx: d.Context = .{ .rows = rows, .notify = Changes.record, .user = &changes };
        var total = initial;
        var checksum: u64 = 0;
        const start = std.Io.Timestamp.now(io, .awake);
        for (pairs) |i| {
            total = transfer(mode, &ctx, &changes, cache, total, i, i + 1);
            checksum += total;
            total = transfer(mode, &ctx, &changes, cache, total, i + 1, i);
            checksum += total;
        }
        const elapsed = start.durationTo(std.Io.Timestamp.now(io, .awake));
        if (checksum != expected or total != initial or changes.reads != expected_reads) return error.WrongResult;
        sample.* = @intCast(elapsed.nanoseconds);
    }
    if (reference(rows) != initial) return error.Stale;
    std.mem.sort(u64, &samples, {}, std.sort.asc(u64));
    const ns = @as(f64, @floatFromInt(samples[4])) / @as(f64, @floatFromInt(2 * pairs.len));
    std.debug.print("{s} {d} rows {d} edits/sample {d:.1} ns/edit\n", .{ @tagName(mode), n, pairs.len * 2, ns });
}

pub fn main(init: std.process.Init) !void {
    for ([_]usize{ 1000, 100000, 1000000 }) |n| {
        inline for ([_]Mode{ .plain_scan, .observed_scan, .observed_pair }) |mode| try measure(init.io, mode, n);
    }
}
