//! Cost of one event against list length, with three mounted views per item.
//! Each timed event is the handler, the comparison, the row placement and the
//! flush. Paired kinds alternate an insert and a removal so the length holds.
const std = @import("std");
const d = @import("domain");
const k = @import("keyed");
const ui = @import("handlers");
const views = @import("views");

const item_views = .{ views.done, views.urgent, views.points };
const Each = k.Each(item_views);
const Kind = enum { idle, edit, append, middle, front, swap, reverse };

fn event(c: *k.Session, e: *Each, kind: Kind, step: usize, rng: std.Random) !void {
    const gpa = c.store.a;
    const n = c.store.data.tasks.items.len;
    switch (kind) {
        .idle => try c.commit(),
        .edit => try c.call(ui.bump, .{rng.uintLessThan(usize, n)}),
        .append => if (step % 2 == 0) try c.call(ui.add, .{ gpa, 1 }) else try c.call(ui.remove, .{n - 1}),
        .middle => if (step % 2 == 0) try c.call(ui.insertAt, .{ gpa, n / 2, 1 }) else try c.call(ui.remove, .{n / 2}),
        .front => if (step % 2 == 0) try c.call(ui.addFront, .{ gpa, 1 }) else try c.call(ui.remove, .{0}),
        .swap => try c.call(ui.raise, .{1 + rng.uintLessThan(usize, n - 1)}),
        .reverse => try c.call(ui.reverse, .{}),
    }
    try e.reconcile();
    try c.store.flush();
}

fn check(c: *k.Session, e: *Each) !void {
    const tasks = c.store.data.tasks.items;
    if (tasks.len != e.rows.items.len) return error.Stale;
    for (tasks, e.rows.items) |task, row| {
        const want = [_]u16{ @intFromBool(task.flags.done), @intFromBool(task.flags.urgent), task.points };
        if (task.id != row.id) return error.Stale;
        for (row.cells, want) |cell, value| {
            if (cell.value.? != value) return error.Stale;
        }
    }
}

fn measure(io: std.Io, n: usize) !void {
    const a = std.heap.smp_allocator;
    var c = k.Session.init(a);
    defer c.deinit();
    var e: Each = .{ .c = &c };
    defer e.deinit();
    for (0..n) |i| try ui.add(&c.store.data, a, @intCast(i % 7));
    try c.commit();
    try e.reconcile();
    try c.store.flush();

    inline for (@typeInfo(Kind).@"enum".field_names, 0..) |name, code| {
        const kind: Kind = @fromBackingInt(code);
        const heavy = kind == .reverse or kind == .front;
        const iters: usize = 2 * @max(4, @min(1024, (if (heavy) @as(usize, 100_000) else 1_000_000) / n));
        var times: [7]u64 = undefined;
        var prng = std.Random.DefaultPrng.init(15);
        c.store.stats = .{};
        for (&times) |*time| {
            const start = std.Io.Timestamp.now(io, .awake);
            for (0..iters) |step| try event(&c, &e, kind, step, prng.random());
            time.* = @intCast(start.durationTo(std.Io.Timestamp.now(io, .awake)).nanoseconds);
        }
        try check(&c, &e);
        std.mem.sort(u64, &times, {}, std.sort.asc(u64));
        std.debug.print("{d} {s} {d} {d}\n", .{ n, name, times[3] / iters, (c.store.stats.calls * 100) / (iters * times.len) });
    }
    // The periodic cleaning of all three tables, on its own.
    var cleans: [7]u64 = undefined;
    for (&cleans) |*time| {
        const start = std.Io.Timestamp.now(io, .awake);
        k.clean(&c.where);
        k.clean(&c.store.signals);
        k.clean(&e.by_id);
        time.* = @intCast(start.durationTo(std.Io.Timestamp.now(io, .awake)).nanoseconds);
    }
    std.mem.sort(u64, &cleans, {}, std.sort.asc(u64));
    std.debug.print("{d} clean_tables {d} 0\n", .{ n, cleans[3] });
}

pub fn main(init: std.process.Init) !void {
    std.debug.print("items event ns_per_event view_runs_per_100_events\n", .{});
    for ([_]usize{ 1000, 10000, 100000 }) |n| try measure(init.io, n);
}
