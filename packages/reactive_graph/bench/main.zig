//! Measures verified reactive_graph workload latency through the public API.
const std = @import("std");
const builtin = @import("builtin");
const graph = @import("reactive_graph");

const warmups = 3;
const runs = 21;
const iterations = warmups + runs;
const key_count = 50_000;
const rows_per_view = 50;
const Signal = graph.RwSignal(u64);
const Memo = graph.Memo(u64);
const Selector = graph.Selector(u64);

pub fn main(init: std.process.Init) !void {
    var gpa: std.heap.DebugAllocator(.{ .safety = true }) = .init;
    var counting = std.testing.FailingAllocator.init(gpa.allocator(), .{});
    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(init.io, &buffer);
    const bench: Bench = .{ .io = init.io, .out = &stdout.interface, .counting = &counting };

    const result = runAll(bench);
    if (gpa.deinit() == .leak or counting.allocated_bytes != counting.freed_bytes)
        return error.BenchmarkAllocatorLeak;
    try result;
    try bench.out.writeAll("Cleanup passed: runtime live counts and GPA leaks are zero.\n");
    try bench.out.flush();
}

fn runAll(b: Bench) !void {
    const mode = switch (builtin.mode) {
        .debug => "Debug",
        .safe => "ReleaseSafe",
        .fast => "ReleaseFast",
        .small => "ReleaseSmall",
    };
    try b.out.print("reactive_graph benchmark | Zig {s} | {s} | {s}/{s} | target CPU {s}\n", .{
        builtin.zig_version_string, mode,                   @tagName(builtin.os.tag),
        @tagName(builtin.cpu.arch), builtin.cpu.model.name,
    });
    try b.out.writeAll("Allocator: DebugAllocator (safety=true)\nCPU model: ");
    if (!try writeCpuModel(b.io, b.out)) try b.out.writeAll("unavailable");
    try b.out.print("\nUnix timestamp (ns): {d} | {d} warmups + {d} samples per workload\n", .{
        std.Io.Clock.real.now(b.io).toNanoseconds(), warmups, runs,
    });
    try b.out.writeAll("\nLatency in µs (min / median / p95 / max). Allocation stats are maxima per sample.\n");
    try b.out.flush();

    try benchMemos(b, .chain, 100_000);
    try benchMemos(b, .fan_out, 1_000);
    try benchMemos(b, .fan_out, 100_000);
    try benchDiamond(b);
    try benchScroll(b);
    try benchFlip(b);
    try benchExecutor(b);
}

fn writeCpuModel(io: std.Io, out: *std.Io.Writer) !bool {
    if (builtin.os.tag != .linux) return false;
    const file = std.Io.Dir.openFileAbsolute(io, "/proc/cpuinfo", .{}) catch return false;
    defer file.close(io);
    var buffer: [4096]u8 = undefined;
    var reader = file.readerStreaming(io, &buffer);
    while (reader.interface.takeDelimiter('\n') catch return false) |line| {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        const field = std.mem.trim(u8, line[0..colon], " \t");
        if (std.mem.eql(u8, field, "model name") or std.mem.eql(u8, field, "Processor")) {
            const model = std.mem.trim(u8, line[colon + 1 ..], " \t\r");
            if (model.len == 0) continue;
            try out.writeAll(model);
            return true;
        }
    }
    return false;
}

const Mark = struct {
    time: std.Io.Timestamp,
    allocs: usize,
    bytes: usize,
    resizes: usize,
};

const Bench = struct {
    io: std.Io,
    out: *std.Io.Writer,
    counting: *std.testing.FailingAllocator,

    fn mark(b: Bench) Mark {
        return .{
            .allocs = b.counting.allocations,
            .bytes = b.counting.allocated_bytes,
            .resizes = b.counting.resize_index,
            .time = std.Io.Clock.awake.now(b.io),
        };
    }
};

const Samples = struct {
    times: [runs]u64 = undefined,
    allocs: usize = 0,
    bytes: usize = 0,
    resizes: usize = 0,
    peak_nodes: usize = 0,

    fn add(s: *Samples, i: usize, start: Mark, end: Mark, peak_nodes: usize) !void {
        const ns = start.time.durationTo(end.time).toNanoseconds();
        try check(ns > 0, "monotonic clock advances");
        if (i < warmups) return;
        s.times[i - warmups] = @intCast(ns);
        s.allocs = @max(s.allocs, end.allocs - start.allocs);
        s.bytes = @max(s.bytes, end.bytes - start.bytes);
        s.resizes = @max(s.resizes, end.resizes - start.resizes);
        s.peak_nodes = @max(s.peak_nodes, peak_nodes);
    }

    fn report(s: *Samples, b: Bench, label: []const u8, stats: graph.Stats) !void {
        std.mem.sort(u64, &s.times, {}, comptime std.sort.asc(u64));
        const p95 = (95 * runs + 99) / 100 - 1;
        try b.out.print("{s}: {d:.3} / {d:.3} / {d:.3} / {d:.3}\n", .{
            label,                micros(s.times[0]),        micros(s.times[runs / 2]),
            micros(s.times[p95]), micros(s.times[runs - 1]),
        });
        try b.out.print("  allocs={d} bytes={d} resize/remap={d} | nodes={d} observed peak={d} effects={d} rt tasks={d}\n", .{
            s.allocs, s.bytes, s.resizes, stats.nodes, s.peak_nodes, stats.effects, stats.tasks,
        });
        try b.out.flush();
    }
};

fn micros(ns: u64) f64 {
    return @as(f64, @floatFromInt(ns)) / std.time.ns_per_us;
}

// Keep all validation active in ReleaseFast.
fn check(ok: bool, message: []const u8) !void {
    if (!ok) {
        std.debug.print("Benchmark check failed: {s}\n", .{message});
        return error.BenchmarkCheckFailed;
    }
}

fn closeScope(rt: *graph.Runtime, owner: graph.Owner) void {
    owner.deinit();
    rt.executor.runUntilIdle() catch @panic("benchmark shutdown task failed");
    const s = rt.stats;
    if (s.owners != 0 or s.nodes != 0 or s.guards != 0 or s.effects != 0 or s.tasks != 0)
        @panic("benchmark runtime still has live owners, nodes, guards, effects, or tasks");
}

const Input = union(enum) {
    signal: Signal,
    memo: Memo,
};

const Cell = struct {
    input: Input,
    offset: u64,
    computes: *usize,

    fn compute(cell: Cell) !u64 {
        cell.computes.* += 1;
        const prev = switch (cell.input) {
            .signal => |signal| try signal.get(),
            .memo => |memo| try memo.get(),
        };
        return prev + cell.offset;
    }
};

fn benchMemos(b: Bench, comptime shape: enum { chain, fan_out }, comptime len: usize) !void {
    const a = b.counting.allocator();
    const memos = try a.alloc(Memo, len);
    defer a.free(memos);
    var computes: usize = 0;
    var rt = graph.Runtime.init(a);
    defer rt.deinit();
    const owner = try graph.Owner.new(&rt);
    defer closeScope(&rt, owner);
    const root = try Signal.new(owner, 0);
    for (memos, 0..) |*memo, i| {
        const input: Input = if (shape == .chain and i != 0) .{ .memo = memos[i - 1] } else .{ .signal = root };
        const offset = if (shape == .chain) 1 else i + 1;
        memo.* = try Memo.new(owner, Cell{ .input = input, .offset = offset, .computes = &computes }, Cell.compute);
        try check(try memo.get() == i + 1, "initial memo value");
    }
    try check(rt.stats.nodes == len + 1, "established memo node count");

    var samples: Samples = .{};
    for (0..iterations) |i| {
        computes = 0;
        const value = i + 1;
        const start = b.mark();
        try root.set(value);
        if (shape == .chain) {
            try check(try memos[len - 1].get() == value + len, "chain leaf value");
        } else {
            for (memos, 1..) |memo, offset| {
                try check(try memo.get() == value + offset, "fan-out dependent value");
            }
        }
        const end = b.mark();
        try check(computes == len, "each affected memo computed once");
        try samples.add(i, start, end, rt.stats.nodes);
    }
    const label = switch (shape) {
        .chain => "Chain (100,000 memos)",
        .fan_out => if (len == 1_000) "Fan-out (1,000 memos)" else "Fan-out (100,000 memos)",
    };
    try samples.report(b, label, rt.stats);
}

const Diamond = struct {
    root: Signal,
    branches: [1000]Memo = undefined,
    joins: usize = 0,
    total: u64 = 0,

    fn join(d: *Diamond) !void {
        const value = try d.root.get();
        var sum: u64 = 0;
        for (d.branches, 1..) |memo, offset| {
            const actual = try memo.get();
            try check(actual == value + offset + offset % 2, "diamond branch matches the current edit");
            sum += actual;
        }
        d.joins += 1;
        d.total = sum;
    }
};

fn benchDiamond(b: Bench) !void {
    var computes: usize = 0;
    var diamond: Diamond = undefined;
    var rt = graph.Runtime.init(b.counting.allocator());
    defer rt.deinit();
    const owner = try graph.Owner.new(&rt);
    defer closeScope(&rt, owner);
    const root = try Signal.new(owner, 0);
    diamond = .{ .root = root };
    const direct: Input = .{ .signal = root };
    const detour = try Memo.new(owner, Cell{ .input = direct, .offset = 1, .computes = &computes }, Cell.compute);
    for (&diamond.branches, 1..) |*branch, offset| {
        const input: Input = if (offset % 2 == 1) .{ .memo = detour } else direct;
        branch.* = try Memo.new(owner, Cell{ .input = input, .offset = offset, .computes = &computes }, Cell.compute);
    }
    _ = try graph.ImmediateEffect.new(owner, &diamond, Diamond.join);
    const width = diamond.branches.len;
    const base = width * (width + 1) / 2 + width / 2;
    try check(diamond.joins == 1 and diamond.total == base, "initial diamond join");

    var samples: Samples = .{};
    for (0..iterations) |i| {
        computes = 0;
        const value = i + 1;
        const start = b.mark();
        try root.set(value);
        const end = b.mark();
        try check(diamond.joins == i + 2 and diamond.total == base + value * width, "one correct diamond join per edit");
        try check(computes == width + 1, "every diamond branch and detour computed once");
        try samples.add(i, start, end, rt.stats.nodes);
    }
    try samples.report(b, "Diamond (1,000 branches)", rt.stats);
}

fn readChoice(choice: Signal) !u64 {
    return choice.get();
}

const Row = struct {
    selector: Selector,
    key: u64,
    first: ?Signal = null,
    selected: bool = false,
    draws: usize = 0,

    fn draw(row: *Row) !void {
        const first = if (row.first) |signal| try signal.get() else 0;
        row.selected = try row.selector.selected(first + row.key);
        row.draws += 1;
    }
};

fn benchScroll(b: Bench) !void {
    var rows: [rows_per_view]Row = undefined;
    var rt = graph.Runtime.init(b.counting.allocator());
    defer rt.deinit();
    const owner = try graph.Owner.new(&rt);
    defer closeScope(&rt, owner);
    const first = try Signal.new(owner, key_count - rows_per_view);
    const choice = try Signal.new(owner, key_count - rows_per_view);
    const selector = try Selector.new(owner, choice, readChoice);
    const baseline = rt.stats.nodes;
    const view = try owner.child();
    for (&rows, 0..) |*row, offset| {
        row.* = .{ .selector = selector, .key = offset, .first = first };
        _ = try graph.RenderEffect.new(view, row, Row.draw);
        try check(row.draws == 1 and row.selected == (offset == 0), "initial scroll row");
    }

    const pages = key_count / rows_per_view;
    var samples: Samples = .{};
    for (0..iterations) |i| {
        var peak = rt.stats.nodes;
        const start = b.mark();
        for (0..pages) |page| {
            const key = page * rows_per_view;
            try choice.set(key);
            try first.set(key);
            try rt.executor.runUntilIdle();
            for (&rows, 0..) |*row, offset| {
                try check(row.draws == 2 + i * pages + page and row.selected == (offset == 0), "one correct draw per visible row per page");
            }
            try check(rt.stats.nodes <= baseline + 4 * rows_per_view, "scroll trigger nodes stay bounded");
            peak = @max(peak, rt.stats.nodes);
        }
        const end = b.mark();
        try samples.add(i, start, end, peak);
    }
    try samples.report(b, "Selector scroll (50,000 keys, 50 visible)", rt.stats);
    view.deinit();
    selector.prune();
    try rt.executor.runUntilIdle();
    try check(rt.stats.nodes == baseline, "pruning releases all viewport triggers");
}

fn benchFlip(b: Bench) !void {
    const a = b.counting.allocator();
    const rows = try a.alloc(Row, key_count);
    defer a.free(rows);
    var rt = graph.Runtime.init(a);
    defer rt.deinit();
    const owner = try graph.Owner.new(&rt);
    defer closeScope(&rt, owner);
    const choice = try Signal.new(owner, 0);
    const selector = try Selector.new(owner, choice, readChoice);
    const baseline = rt.stats.nodes;
    for (rows, 0..) |*row, key| {
        row.* = .{ .selector = selector, .key = key };
        _ = try graph.RenderEffect.new(owner, row, Row.draw);
        try check(row.draws == 1 and row.selected == (key == 0), "initial registered selector row");
    }
    try check(rt.stats.nodes == baseline + 2 * key_count, "every key has a live trigger and observer");

    var samples: Samples = .{};
    for (0..iterations) |i| {
        const selected: u64 = if (i % 2 == 0) key_count - 1 else 0;
        const start = b.mark();
        try choice.set(selected);
        try rt.executor.runUntilIdle();
        const end = b.mark();
        for (rows, 0..) |*row, key| {
            const draws = if (key == 0 or key == key_count - 1) i + 2 else 1;
            try check(row.draws == draws and row.selected == (key == selected), "only the old and new keys drew on a selection flip");
        }
        try check(rt.stats.nodes == baseline + 2 * key_count, "registered selector nodes stay live");
        try samples.add(i, start, end, rt.stats.nodes);
    }
    try samples.report(b, "Selector flip (50,000 subscribed keys)", rt.stats);
}

fn unexpectedTask(_: *graph.Task) !void {
    return error.CancelledTaskRan;
}

fn benchExecutor(b: Bench) !void {
    const len = 100_000;
    const a = b.counting.allocator();
    const tasks = try a.alloc(graph.Task, len);
    defer a.free(tasks);
    for (tasks) |*task| task.* = .{ .run = unexpectedTask };
    var executor: graph.Executor = .{};

    var samples: Samples = .{};
    for (0..iterations) |i| {
        const start = b.mark();
        for (tasks) |*task| executor.enqueue(task);
        try check(executor.pending == len and executor.head == &tasks[0] and executor.tail == &tasks[len - 1], "all executor tasks queued");
        // Remove odd indices first, unlinking interior tasks as well as the tail.
        for (0..len / 2) |offset| executor.cancel(&tasks[len - 1 - 2 * offset]);
        try check(executor.pending == len / 2 and executor.tail == &tasks[len - 2], "all odd executor tasks cancelled");
        for (0..len / 2) |offset| executor.cancel(&tasks[len - 2 - 2 * offset]);
        const end = b.mark();
        try executor.runUntilIdle();
        try check(executor.pending == 0 and !executor.hasWork() and executor.tail == null, "executor empty after cancellations");
        for (tasks) |*task| {
            try check(!task.queued and task.prev == null and task.next == null, "executor task fully unlinked");
        }
        try samples.add(i, start, end, 0);
    }
    try samples.report(b, "Executor (100,000 enqueues and reverse cancels)", .{});
}
