//! Cost of one event against list length. An event is the handler, the row
//! placement and the flush. The first table uses the same seven events and
//! three views per item as 015's bench. Paired kinds alternate an insert and
//! a removal so the length holds.
const std = @import("std");
const d = @import("domain");
const h = @import("store");
const ui = @import("handlers");
const views = @import("views");
const old = @import("old");
const board = @import("board");
const mixed = @import("handled");
const raw = @import("raw");
const plain = @import("plain");

const Lean = @import("screen").Screen(.{ views.done, views.urgent, views.points });
const Texty = @import("screen").Screen(.{ views.done, views.urgent, views.points, views.title });
const Kind = enum { idle, same, again, edit, append, middle, front, swap, reverse, title };
const texts = [_][]const u8{ "pick up the dry cleaning", "renew the car insurance!" };

fn event(comptime S: type, s: *S, kind: Kind, step: usize, rng: std.Random) !void {
    const m = &s.board;
    const n = m.order.items.len;
    switch (kind) {
        .idle => {},
        // A handler that writes the value already there.
        .same => ui.flag(m, 0),
        // The same item each time, as when someone types into one field.
        .again => ui.toggle(m, n / 2),
        // A different item each time, picked at random.
        .edit => ui.bump(m, rng.uintLessThan(usize, n)),
        .append => if (step % 2 == 0) try ui.add(m, 1) else ui.remove(m, n - 1),
        .middle => if (step % 2 == 0) try ui.insertAt(m, n / 2, 1) else ui.remove(m, n / 2),
        .front => if (step % 2 == 0) try ui.addFront(m, 1) else ui.remove(m, 0),
        .swap => ui.raise(m, 1 + rng.uintLessThan(usize, n - 1)),
        .reverse => ui.reverse(m),
        .title => {
            var buffer: [32]u8 = undefined;
            const text = std.fmt.bufPrint(&buffer, "errand {d} for this week", .{step}) catch unreachable;
            try ui.rename(m, rng.uintLessThan(usize, n), text);
        },
    }
    try s.show();
}

fn check(comptime S: type, s: *S) !void {
    const slots = s.board.order.items;
    if (slots.len != s.each.rows.items.len) return error.Stale;
    for (slots, s.each.rows.items) |slot, row| {
        const task = slot.slot.value;
        const want = [_]u16{ @intFromBool(task.flags.done), @intFromBool(task.flags.urgent), task.points, views.code(task.title) };
        if (slot.key != row.key) return error.Stale;
        for (row.cells, want[0..row.cells.len]) |cell, value| {
            if (cell.value.? != value) return error.Stale;
        }
    }
}

fn measure(comptime S: type, io: std.Io, n: usize, label: []const u8, kinds: []const Kind, titled: bool) !void {
    const a = std.heap.smp_allocator;
    var s: S = undefined;
    try s.init(a);
    defer s.deinit();
    for (0..n) |i| {
        try ui.add(&s.board, @intCast(i % 7));
        if (titled) try ui.rename(&s.board, i, texts[i % 2][0 .. 8 + i % 17]);
    }
    ui.flag(&s.board, 0);
    try s.show();

    for (kinds) |kind| {
        const heavy = kind == .reverse or kind == .front;
        const iters: usize = 2 * @max(4, @min(1024, (if (heavy) @as(usize, 100_000) else 1_000_000) / n));
        var times: [7]u64 = undefined;
        var prng = std.Random.DefaultPrng.init(15);
        s.board.core.stats = .{};
        for (&times) |*time| {
            const start = std.Io.Timestamp.now(io, .awake);
            for (0..iters) |step| try event(S, &s, kind, step, prng.random());
            time.* = @intCast(start.durationTo(std.Io.Timestamp.now(io, .awake)).nanoseconds);
        }
        try check(S, &s);
        std.mem.sort(u64, &times, {}, std.sort.asc(u64));
        std.debug.print("{s} {d} {s} {d} {d}\n", .{ label, n, @tagName(kind), times[3] / iters, (s.board.core.stats.calls * 100) / (iters * times.len) });
    }
}

/// The same events as ordinary Zig on a standard list, with no views at all:
/// what the author's own code costs before any framework is involved.
fn floor(io: std.Io, n: usize, kinds: []const Kind) !void {
    const a = std.heap.smp_allocator;
    var m: d.Model = .{};
    defer m.tasks.deinit(a);
    for (0..n) |i| try plain.add(&m, a, @intCast(i % 7));
    for (kinds) |kind| {
        const heavy = kind == .reverse or kind == .front;
        const iters: usize = 2 * @max(4, @min(1024, (if (heavy) @as(usize, 100_000) else 1_000_000) / n));
        var times: [7]u64 = undefined;
        var prng = std.Random.DefaultPrng.init(15);
        const rng = prng.random();
        for (&times) |*time| {
            const start = std.Io.Timestamp.now(io, .awake);
            for (0..iters) |step| switch (kind) {
                .idle, .same, .again, .title => {},
                .edit => plain.bump(&m, rng.uintLessThan(usize, n)),
                .append => if (step % 2 == 0) try plain.add(&m, a, 1) else plain.remove(&m, n - 1),
                .middle => if (step % 2 == 0) try plain.insertAt(&m, a, n / 2, 1) else plain.remove(&m, n / 2),
                .front => if (step % 2 == 0) try plain.addFront(&m, a, 1) else plain.remove(&m, 0),
                .swap => plain.raise(&m, 1 + rng.uintLessThan(usize, n - 1)),
                .reverse => plain.reverse(&m),
            };
            time.* = @intCast(start.durationTo(std.Io.Timestamp.now(io, .awake)).nanoseconds);
        }
        std.mem.doNotOptimizeAway(m.tasks.items.ptr);
        std.mem.sort(u64, &times, {}, std.sort.asc(u64));
        std.debug.print("plain {d} {s} {d} 0\n", .{ n, @tagName(kind), times[3] / iters });
    }
}

noinline fn toggleHandle(f: board.Flags) void {
    const done = f.child("done");
    done.set(!done.get());
}

noinline fn togglePointer(f: *old.Flags) void {
    f.done = !f.done;
}

/// One helper body on a live row and on a draft, beside a plain-pointer helper.
fn branch(io: std.Io) !void {
    var b: board.Board = undefined;
    b.init(std.heap.smp_allocator, .{});
    defer b.deinit();
    try board.fill(&b, &.{ .{}, .{} });
    var draft = old.Task{};
    const iters = 20_000_000;
    const live = b.at(1).child("flags");
    const local = h.plain(&draft.flags);
    var times: [3][7]u64 = undefined;
    for (0..7) |round| {
        var start = std.Io.Timestamp.now(io, .awake);
        for (0..iters) |_| toggleHandle(live);
        times[0][round] = @intCast(start.durationTo(std.Io.Timestamp.now(io, .awake)).nanoseconds);
        start = std.Io.Timestamp.now(io, .awake);
        for (0..iters) |_| toggleHandle(local);
        times[1][round] = @intCast(start.durationTo(std.Io.Timestamp.now(io, .awake)).nanoseconds);
        start = std.Io.Timestamp.now(io, .awake);
        for (0..iters) |_| togglePointer(&draft.flags);
        times[2][round] = @intCast(start.durationTo(std.Io.Timestamp.now(io, .awake)).nanoseconds);
    }
    std.mem.doNotOptimizeAway(draft);
    inline for (.{ "handle_to_live_row", "handle_to_draft", "plain_pointer" }, 0..) |name, k| {
        std.mem.sort(u64, &times[k], {}, std.sort.asc(u64));
        std.debug.print("helper {s} {d}.{d:0>2}\n", .{ name, times[k][3] / iters, (times[k][3] * 100 / iters) % 100 });
    }
    _ = mixed;
    _ = raw;
}

pub fn main(init: std.process.Init) !void {
    std.debug.print("table items event ns_per_event view_runs_per_100_events\n", .{});
    const seven = [_]Kind{ .idle, .same, .again, .edit, .append, .middle, .front, .swap, .reverse };
    for ([_]usize{ 1000, 10000, 100000 }) |n| try measure(Lean, init.io, n, "list", &seven, false);
    try measure(Lean, init.io, 1000000, "list", &.{ .idle, .same, .again, .edit, .append, .swap }, false);
    for ([_]usize{ 1000, 10000, 100000 }) |n| try measure(Texty, init.io, n, "text", &.{ .edit, .title }, true);
    for ([_]usize{ 1000, 10000, 100000 }) |n| try floor(init.io, n, &.{ .edit, .append, .middle, .front, .swap, .reverse });
    std.debug.print("helper kind ns_per_call\n", .{});
    try branch(init.io);
}
