//! Local comparison only. Same two pure bindings, storage and mutations.
const std = @import("std");
const m = @import("model.zig");

pub fn main(init: std.process.Init) !void {
    for ([_]bool{ false, true }) |visible_only| {
        std.debug.print("\n{s}\nrows policy     evals  patches  dep_capacity_bytes  median_ns/update\n", .{
            if (visible_only) "visible only" else "one visible in eight",
        });
        for ([_]usize{ 16, 4096 }) |rows| {
            for ([_]m.Policy{ .always, .revisions, .values }) |policy| {
                try compare(init, policy, rows, visible_only);
            }
        }
    }
    std.debug.print("\nwork      views policy     evals  patches  median_ns/update\n", .{});
    for ([_]bool{ false, true }) |format| {
        for ([_]usize{ 2, 64 }) |views| {
            for ([_]m.Policy{ .always, .revisions, .values }) |policy| {
                try visibleRows(init, policy, views, format);
            }
        }
    }
}

fn compare(init: std.process.Init, policy: m.Policy, rows: usize, visible_only: bool) !void {
    var model = m.Model.init(init.gpa);
    defer model.deinit();
    model.policy = policy;
    for (0..rows) |i| _ = try model.insert(i, .{});
    const first = model.idAt(0).?;
    const last = model.idAt(rows - 1).?;
    model.selectId(first);
    var a: m.Sink = .{};
    var b: m.Sink = .{};
    const id = try model.mount(m.byId, &a);
    const pos = try model.mount(m.byPos, &b);
    try model.set(first, "done", true);
    try model.flush(); // warm both dependency lists
    var bytes: usize = 0;
    for (model.views.items) |v| bytes += (v.deps.capacity + v.scratch.capacity) * @sizeOf(m.Dep);

    const updates = 80_000;
    var samples: [9]u64 = undefined;
    var evaluations: u32 = 0;
    var patches: u32 = 0;
    for (&samples) |*sample| {
        const evals = model.evals(id) + model.evals(pos);
        const calls = a.calls + b.calls;
        const start = std.Io.Timestamp.now(init.io, .awake);
        for (0..updates) |i| {
            // One visible flag edit, three edits to another field on that
            // task, and four edits on a hidden task per eight updates.
            if (visible_only) {
                try model.set(first, "done", i % 2 != 0);
            } else switch (i % 8) {
                0 => try model.set(first, "done", i % 16 != 0),
                1...3 => try model.set(first, "points", @truncate(i)),
                else => try model.set(last, "points", @truncate(i)),
            }
            try model.flush();
        }
        sample.* = @intCast(start.durationTo(std.Io.Timestamp.now(init.io, .awake)).nanoseconds);
        evaluations = model.evals(id) + model.evals(pos) - evals;
        patches = a.calls + b.calls - calls;
        const expected: u32 = if (visible_only) 2 * updates else switch (policy) {
            .always => 2 * updates,
            .revisions => updates,
            .values => updates / 4,
        };
        const outputs: u32 = if (visible_only) 2 * updates else updates / 4;
        if (patches != outputs or evaluations != expected) return error.TraceMismatch;
    }
    std.mem.sort(u64, &samples, {}, std.sort.asc(u64));
    std.debug.print("{d:4} {s:9} {d:6}  {d:7}  {d:18}  {d:16}\n", .{
        rows, @tagName(policy), evaluations, patches, bytes, samples[samples.len / 2] / updates,
    });
}

// A second workload varies the number of distinct observed positions.
// Only the static patch label may outlive this function.
noinline fn formatted(pos: usize, text: m.Text) void {
    var buffer: [96]u8 = undefined;
    const row = std.fmt.bufPrint(&buffer, "Task {d:04} | completion status = {s}", .{ pos, text }) catch unreachable;
    std.mem.doNotOptimizeAway(row);
}

fn binding(comptime pos: usize, comptime format: bool) m.Binding {
    return struct {
        fn render(r: *m.Reader) std.mem.Allocator.Error!m.Text {
            const key = (try r.idAt(pos)).?;
            const text: m.Text = if ((try r.field(key, "done")).?) "done" else "open";
            if (format) formatted(pos, text);
            return text;
        }
    }.render;
}

fn totals(model: *const m.Model, sinks: []const m.Sink) [2]u32 {
    var counts = [2]u32{ 0, 0 };
    for (sinks, 0..) |s, i| {
        counts[0] += model.evals(@intCast(i));
        counts[1] += s.calls;
    }
    return counts;
}

fn visibleRows(init: std.process.Init, policy: m.Policy, count: usize, format: bool) !void {
    var model = m.Model.init(init.gpa);
    defer model.deinit();
    model.policy = policy;
    var sinks: [64]m.Sink = @splat(.{});
    for (0..sinks.len) |i| _ = try model.insert(i, .{});
    inline for (0..sinks.len) |i| {
        if (i < count) _ = try model.mount(if (format) binding(i, true) else binding(i, false), &sinks[i]);
    }
    try model.move(0, 1);
    try model.flush();
    const updates = 8_000;
    var samples: [9]u64 = undefined;
    var evals: u32 = 0;
    var calls: u32 = 0;
    for (&samples) |*sample| {
        const before = totals(&model, sinks[0..count]);
        const start = std.Io.Timestamp.now(init.io, .awake);
        for (0..updates) |i| {
            if (i % 8 == 7) {
                try model.move(0, 1);
            } else {
                const id = model.idAt(0).?;
                try model.set(id, "done", !model.get(id).?.done);
            }
            try model.flush();
        }
        sample.* = @intCast(start.durationTo(std.Io.Timestamp.now(init.io, .awake)).nanoseconds);
        const after = totals(&model, sinks[0..count]);
        evals = after[0] - before[0];
        calls = after[1] - before[1];
        // Seven toggles always patch once. Every other swap patches twice.
        const expected = switch (policy) {
            .always => updates * count,
            .revisions => (updates / 8) * (7 + count),
            .values => (updates / 8) * 9,
        };
        if (calls != updates or evals != expected) return error.TraceMismatch;
    }
    std.mem.sort(u64, &samples, {}, std.sort.asc(u64));
    std.debug.print("{s:9} {d:5} {s:9} {d:6}  {d:7}  {d:16}\n", .{
        if (format) "formatted" else "flag", count, @tagName(policy), evals, calls, samples[samples.len / 2] / updates,
    });
}
