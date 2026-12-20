// Same executable source, indices, timing boundaries and oracle for all paths.
const std = @import("std");
const p = @import("plain");
const app = @import("app");
const Io = std.Io;

fn elapsed(io: Io, start: Io.Timestamp) u64 {
    return @intCast(start.durationTo(Io.Timestamp.now(io, .awake)).nanoseconds);
}

const samples = 21;
const edits = 32768;
const warm = 3;

fn measure(io: Io, n: usize) !void {
    const a = std.heap.smp_allocator;
    const rows = try a.alloc(p.Task, n);
    defer a.free(rows);
    for (rows, 0..) |*row, i| row.* = .{ .done = i % 2 == 0, .flags = .{ .urgent = i % 5 == 0 } };
    var prng = std.Random.DefaultPrng.init(0x2500);
    const random = prng.random();
    const indices = try a.alloc(u32, edits * (samples + warm));
    defer a.free(indices);
    for (indices) |*i| i.* = random.uintLessThan(u32, @intCast(n));

    var meter = std.testing.FailingAllocator.init(a, .{});
    const start = Io.Timestamp.now(io, .awake);
    var plan = try app.Plan.init(meter.allocator(), rows);
    const startup = elapsed(io, start);
    defer plan.deinit();
    const bytes = meter.allocated_bytes - meter.freed_bytes;
    const allocs = meter.allocations;
    if (plan.total != p.countUrgent(rows)) return error.Init;
    var times: [samples]u64 = undefined;
    var checksum: usize = 0;
    for (0..samples + warm) |j| {
        const t = Io.Timestamp.now(io, .awake);
        for (indices[j * edits ..][0..edits]) |i| {
            app.toggle(&plan, &rows[i]);
            const work = plan.flush();
            if (work.rows != 1 or work.published != @as(usize, @intFromBool(rows[i].flags.urgent))) return error.Scatter;
            checksum +%= plan.total;
        }
        const ns = elapsed(io, t);
        if (j >= warm) times[j - warm] = ns;
        if (plan.total != p.countUrgent(rows)) return error.Stale;
    }
    std.mem.sort(u64, &times, {}, std.sort.asc(u64));
    std.debug.print("scatter {d} init_ns {d} bytes {d} median_ns_per_edit {d:.2} p10 {d:.2} p90 {d:.2} checksum {d}\n", .{
        n, startup, bytes, perEdit(times[samples / 2]), perEdit(times[2]), perEdit(times[18]), checksum,
    });
    // Same small working set in each pool. Read indices from memory as
    // in scatter, keeping the actual row unknown to the optimizer.
    const hot = try a.alloc(u32, edits);
    defer a.free(hot);
    @memset(hot, indices[0]);
    for (0..samples + warm) |j| {
        const t = Io.Timestamp.now(io, .awake);
        for (hot) |i| {
            app.toggle(&plan, &rows[i]);
            const work = plan.flush();
            if (work.rows != 1 or work.published != @as(usize, @intFromBool(rows[i].flags.urgent))) return error.Hot;
            checksum +%= plan.total;
        }
        const ns = elapsed(io, t);
        if (j >= warm) times[j - warm] = ns;
        if (plan.total != p.countUrgent(rows)) return error.Stale;
    }
    std.mem.sort(u64, &times, {}, std.sort.asc(u64));
    std.debug.print("hot {d} median_ns_per_edit {d:.2} checksum {d}\n", .{ n, perEdit(times[samples / 2]), checksum });
    if (n == 500000) {
        const shuffled = try a.alloc(u32, n);
        defer a.free(shuffled);
        for (shuffled, 0..) |*x, i| x.* = @intCast(i);
        random.shuffle(u32, shuffled);
        const shadow = try a.dupe(p.Task, rows);
        defer a.free(shadow);
        for ([_]usize{ 1, 100, 1000, 10000, 100000, 500000 }) |k| {
            var scan: [samples]u64 = undefined;
            for (0..samples + warm) |j| {
                const batch = shuffled[0..k];
                const previous = plan.total;
                const t = Io.Timestamp.now(io, .awake);
                for (batch) |i| app.toggle(&plan, &rows[i]);
                const work = plan.flush();
                const ns = elapsed(io, t);
                const s = Io.Timestamp.now(io, .awake);
                for (batch) |i| p.toggle(&shadow[i]);
                const expected = p.countUrgent(shadow);
                const scan_ns = elapsed(io, s);
                if (plan.total != expected or work.published != @as(usize, @intFromBool(previous != expected)) or work.rows != k) return error.Batch;
                if (j >= warm) {
                    times[j - warm] = ns;
                    scan[j - warm] = scan_ns;
                }
            }
            std.mem.sort(u64, &times, {}, std.sort.asc(u64));
            std.mem.sort(u64, &scan, {}, std.sort.asc(u64));
            std.debug.print("batch {d} median_ns {d} plain_scan_ns {d}\n", .{ k, times[samples / 2], scan[samples / 2] });
        }
    }
    if (meter.allocations != allocs) return error.AllocationOnEdit;
}

fn perEdit(ns: u64) f64 {
    return @as(f64, @floatFromInt(ns)) / edits;
}

pub fn main(init: std.process.Init) !void {
    for ([_]usize{ 1000, 500000, 1000000 }) |n| try measure(init.io, n);
}
