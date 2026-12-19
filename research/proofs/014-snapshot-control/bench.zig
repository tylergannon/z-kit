//! One handler touching one row, timed with the control and with 013's lowered
//! build on the same sequence. The idle column is a comparison that finds
//! nothing, which is the price every event pays under the control.
const std = @import("std");
const d = @import("domain");
const r = @import("runtime");
const raw = @import("raw");
const ui = @import("lowered");
const Session = @import("control").Session;

const views = .{ ui.done, ui.archived, ui.points, ui.urgent };
const raws = .{ raw.done, raw.archived, raw.points, raw.urgent };
const Cells = std.ArrayList(*r.Cell);

fn mount(a: std.mem.Allocator, s: *r.Store, cells: *Cells, n: usize) !void {
    try cells.ensureTotalCapacity(a, n * views.len);
    for (0..n) |i| {
        inline for (views) |view| cells.appendAssumeCapacity(try s.mount(view, i));
    }
    try s.flush();
}

fn unmount(a: std.mem.Allocator, s: *r.Store, cells: *Cells) void {
    for (cells.items) |cell| s.unmount(cell);
    cells.deinit(a);
}

fn check(s: *r.Store, cells: *const Cells, n: usize) !void {
    for (0..n) |i| {
        inline for (raws, 0..) |view, j| {
            if (view(&s.data, i) != cells.items[i * views.len + j].value.?) return error.Stale;
        }
    }
}

noinline fn idle(c: *Session) void {
    c.commit();
}

fn elapsed(io: std.Io, start: std.Io.Timestamp) u64 {
    return @intCast(start.durationTo(std.Io.Timestamp.now(io, .awake)).nanoseconds);
}

fn measure(io: std.Io, n: usize) !void {
    const a = std.heap.smp_allocator;
    const iters: usize = @max(32, @min(4096, 4_000_000 / n));
    var c = try Session.init(a, n);
    defer c.deinit();
    var q = try r.Store.init(a, n);
    defer q.deinit();
    var mine: Cells = .empty;
    defer unmount(a, &c.store, &mine);
    try mount(a, &c.store, &mine, n);
    var theirs: Cells = .empty;
    defer unmount(a, &q, &theirs);
    try mount(a, &q, &theirs, n);

    var event: [7]u64 = undefined;
    var quiet: [7]u64 = undefined;
    var lowered: [7]u64 = undefined;
    for (0..7) |round| {
        var one = std.Random.DefaultPrng.init(round + 1);
        var start = std.Io.Timestamp.now(io, .awake);
        for (0..iters) |_| {
            c.call(raw.live, .{one.random().uintLessThan(usize, n)});
            try c.store.flush();
        }
        event[round] = elapsed(io, start);

        start = std.Io.Timestamp.now(io, .awake);
        for (0..iters) |_| idle(&c);
        quiet[round] = elapsed(io, start);

        var two = std.Random.DefaultPrng.init(round + 1);
        start = std.Io.Timestamp.now(io, .awake);
        for (0..iters) |_| {
            ui.live(&q, two.random().uintLessThan(usize, n));
            try q.flush();
        }
        lowered[round] = elapsed(io, start);
    }
    try check(&c.store, &mine, n);
    try check(&q, &theirs, n);
    for (c.store.data.tasks, q.data.tasks) |x, y| {
        if (!std.meta.eql(x, y)) return error.Diverged;
    }
    inline for (.{ &event, &quiet, &lowered }) |times| std.mem.sort(u64, times, {}, std.sort.asc(u64));
    std.debug.print("{d} {d} {d} {d} {d} {d}\n", .{
        n, @sizeOf(d.Task), n * @sizeOf(d.Task), event[3] / iters, quiet[3] / iters, lowered[3] / iters,
    });
}

pub fn main(init: std.process.Init) !void {
    std.debug.print("rows row_bytes list_bytes control_ns_per_event idle_compare_ns q013_ns_per_event\n", .{});
    for ([_]usize{ 10, 1000, 10000, 100000 }) |n| try measure(init.io, n);
}
