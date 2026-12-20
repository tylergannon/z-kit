//! Isolate numeric scheduling after a commit. Cell IDs are in topological
//! order. Edges are static and the fixture creates only acyclic formulas.
const std = @import("std");
const t = std.testing;
const Op = enum { input, add, sub, mul, positive };
const Node = struct {
    op: Op = .input,
    left: u32 = 0,
    right: u32 = 0,
    value: i64 = 0,
    first: ?u32 = null,
    queued: bool = false,
    runs: usize = 0,
};
const Edge = struct { dst: u32, next: ?u32 };
fn before(_: void, a: u32, b: u32) std.math.Order {
    return std.math.order(a, b);
}
const Mode = enum { heap, bits, dense };
const Graph = struct {
    bits: []u64,
    use_bits: bool = false,
    low: usize = std.math.maxInt(usize),
    high: usize = 0,

    a: std.mem.Allocator,
    nodes: []Node,
    edges: []Edge,
    used: usize = 0,
    pending: std.PriorityQueue(u32, void, before) = .empty,

    fn init(a: std.mem.Allocator, n: usize) !Graph {
        const nodes = try a.alloc(Node, n);
        errdefer a.free(nodes);
        @memset(nodes, .{});
        const edges = try a.alloc(Edge, 2 * n);
        errdefer a.free(edges);
        const bits = try a.alloc(u64, (n + 63) / 64);
        errdefer a.free(bits);
        @memset(bits, 0);
        var g = Graph{ .bits = bits, .a = a, .nodes = nodes, .edges = edges };
        try g.pending.ensureUnusedCapacity(a, n);
        return g;
    }
    fn deinit(g: *Graph) void {
        g.a.free(g.nodes);
        g.a.free(g.edges);
        g.a.free(g.bits);
        g.pending.deinit(g.a);
    }
    fn connect(g: *Graph, src: u32, dst: u32) void {
        std.debug.assert(src < dst);
        g.edges[g.used] = .{ .dst = dst, .next = g.nodes[src].first };
        g.nodes[src].first = @intCast(g.used);
        g.used += 1;
    }
    fn formula(g: *Graph, i: u32, op: Op, l: u32, r: u32) void {
        g.nodes[i] = .{ .op = op, .left = l, .right = r };
        g.connect(l, i);
        if (l != r and op != .positive) g.connect(r, i);
        g.nodes[i].value = g.compute(i);
    }
    fn compute(g: *Graph, i: u32) i64 {
        const x = g.nodes[i];
        const l = g.nodes[x.left].value;
        const r = g.nodes[x.right].value;
        return switch (x.op) {
            .input => unreachable,
            .add => l + r,
            .sub => l - r,
            .mul => l * r,
            .positive => @intFromBool(l > 0),
        };
    }
    fn update(g: *Graph, i: u32, v: i64) !void {
        const node = &g.nodes[i];
        if (node.value == v) return;
        node.value = v;
        var link = node.first;
        while (link) |idx| {
            const e = g.edges[idx];
            link = e.next;
            if (g.use_bits) {
                const word = e.dst / 64;
                g.bits[word] |= @as(u64, 1) << @intCast(e.dst % 64);
                g.low = @min(g.low, word);
                g.high = @max(g.high, word);
                continue;
            }
            if (g.nodes[e.dst].queued) continue;
            g.nodes[e.dst].queued = true;
            try g.pending.push(g.a, e.dst);
        }
    }
    fn flush(g: *Graph) !usize {
        var count: usize = 0;
        if (g.use_bits) {
            while (g.low <= g.high) {
                const word = &g.bits[g.low];
                if (word.* == 0) {
                    g.low += 1;
                    continue;
                }
                const i: u32 = @intCast(g.low * 64 + @ctz(word.*));
                word.* &= word.* - 1;
                g.nodes[i].runs += 1;
                count += 1;
                try g.update(i, g.compute(i));
            }
            g.low = std.math.maxInt(usize);
            g.high = 0;
            return count;
        }
        while (g.pending.pop()) |i| {
            g.nodes[i].queued = false;
            g.nodes[i].runs += 1;
            count += 1;
            try g.update(i, g.compute(i));
        }
        return count;
    }
};
fn tick(io: std.Io) std.Io.Timestamp {
    return std.Io.Timestamp.now(io, .awake);
}
fn ns(io: std.Io, start: std.Io.Timestamp) u64 {
    return @intCast(start.durationTo(tick(io)).nanoseconds);
}
fn report(label: []const u8, times: []u64) void {
    std.mem.sort(u64, times, {}, std.sort.asc(u64));
    std.debug.print("{s} median {d} ns\n", .{ label, times[times.len / 2] });
}

fn prices(io: std.Io, a: std.mem.Allocator, n: u32) !void {
    var g = try Graph.init(a, 2 * n + 1);
    defer g.deinit();
    for (1..n + 1) |index| {
        const i: u32 = @intCast(index);
        g.nodes[i].value = i;
        g.formula(n + i, .mul, 0, i);
    }
    var samples: [11]u64 = undefined;
    for (std.meta.tags(Mode)) |mode| {
        g.use_bits = mode == .bits;
        const full = mode == .dense;
        for (0..samples.len + 2) |j| {
            const price: i64 = @intCast(j + 1);
            const start = tick(io);
            if (full) {
                g.nodes[0].value = price;
                for (n + 1..2 * n + 1) |i| g.nodes[i].value = g.compute(@intCast(i));
            } else {
                try g.update(0, price);
                if (try g.flush() != n) return error.WrongWork;
            }
            const elapsed = ns(io, start);
            if (j >= 2) samples[j - 2] = elapsed;
            for (1..n + 1) |i| if (g.nodes[n + i].value != price * @as(i64, @intCast(i))) return error.WrongPrice;
        }
        if (n > 100) report(@tagName(mode), &samples);
    }
}
test "all different prices follow the changed rate" {
    try prices(t.io, t.allocator, 40);
}
pub fn main(init: std.process.Init) !void {
    try prices(init.io, std.heap.smp_allocator, 100000);
    try density(init.io, std.heap.smp_allocator, 100000);
    try balances(init.io, std.heap.smp_allocator, 500000);
    try demand(init.io, std.heap.smp_allocator, 500000);
}

fn density(io: std.Io, a: std.mem.Allocator, n: u32) !void {
    var g = try Graph.init(a, 2 * n + 1);
    defer g.deinit();
    g.nodes[0].value = 3;
    const ids = try a.alloc(u32, n);
    defer a.free(ids);
    for (ids, 1..) |*p, i| {
        p.* = @intCast(i);
        g.nodes[i].value = @intCast(i);
        g.formula(n + p.*, .mul, 0, p.*);
    }
    var rng = std.Random.DefaultPrng.init(450);
    rng.random().shuffle(u32, ids);
    for ([_]usize{ 1, 100, 1000, 5000, 10000, 50000, 100000 }) |k| {
        if (k > n) break;
        if (n > 100) std.debug.print("{d} inputs\n", .{k});
        for (std.meta.tags(Mode)) |mode| {
            g.use_bits = mode == .bits;
            const full = mode == .dense;
            var times: [11]u64 = undefined;
            for (0..times.len + 2) |j| {
                const delta: i64 = if (j % 2 == 0) 1 else -1;
                const start = tick(io);
                if (full) {
                    for (ids[0..k]) |i| g.nodes[i].value += delta;
                    for (n + 1..2 * n + 1) |i| g.nodes[i].value = g.compute(@intCast(i));
                } else {
                    for (ids[0..k]) |i| try g.update(i, g.nodes[i].value + delta);
                    if (try g.flush() != k) return error.WrongWork;
                }
                const elapsed = ns(io, start);
                if (j >= 2) times[j - 2] = elapsed;
                for (1..n + 1) |i| if (g.nodes[n + i].value != 3 * g.nodes[i].value) return error.WrongPrice;
            }
            if (n > 100) report(@tagName(mode), &times);
        }
    }
}

test "paste batches match every recalculated price" {
    try density(t.io, t.allocator, 100);
}

test "invoice joins unequal paths once after every input is ready" {
    for ([_]bool{ false, true }) |bits| {
        var g = try Graph.init(t.allocator, 135);
        defer g.deinit();
        g.use_bits = bits;
        g.formula(3, .mul, 0, 1); // price * units
        g.formula(4, .add, 3, 2); // gross with fee
        g.formula(64, .mul, 3, 5); // discount on base only
        g.formula(65, .add, 64, 6); // additional credit
        g.formula(130, .sub, 4, 65); // net
        g.formula(131, .add, 130, 7); // shipping
        for (1..100) |i| {
            const v: i64 = @intCast(i);
            try g.update(7, v);
            try g.update(1, 2 * v);
            try g.update(2, 3 * v);
            try g.update(0, v);
            try g.update(5, 1);
            try g.update(6, v);
            try t.expectEqual(6, try g.flush());
            try t.expectEqual(3 * v, g.nodes[131].value);
            for ([_]usize{ 3, 4, 64, 65, 130, 131 }) |idx| try t.expectEqual(i, g.nodes[idx].runs);
        }
    }
}

test "stock availability cuts off changes before ten thousand dependents" {
    for ([_]bool{ false, true }) |bits| {
        const n = 10000;
        var g = try Graph.init(t.allocator, 2 * n + 2);
        defer g.deinit();
        g.use_bits = bits;
        g.nodes[0].value = 100;
        g.formula(1, .positive, 0, 0);
        for (2..n + 2) |i| {
            g.nodes[i].value = @intCast(i);
            g.formula(@intCast(i + n), .mul, 1, @intCast(i));
        }
        for (1..100) |i| {
            try g.update(0, @intCast(100 - i));
            try t.expectEqual(1, try g.flush());
        }
        try g.update(0, 0);
        try t.expectEqual(n + 1, try g.flush());
        for (g.nodes[n + 2 ..]) |node| {
            try t.expectEqual(1, node.runs);
            try t.expectEqual(0, node.value);
        }
    }
}

fn balances(io: std.Io, a: std.mem.Allocator, n: u32) !void {
    var g = try Graph.init(a, 2 * n + 1);
    defer g.deinit();
    for (1..n + 1) |index| {
        const i: u32 = @intCast(index);
        g.nodes[i].value = 1;
        g.formula(n + i, .add, if (i == 1) 0 else n + i - 1, i);
    }
    for ([_]bool{ false, true }) |bits| {
        g.use_bits = bits;
        for ([_]u32{ 1, n / 2, n }) |j| {
            var times: [11]u64 = undefined;
            for (0..times.len + 2) |k| {
                const start = tick(io);
                try g.update(j, g.nodes[j].value + 1);
                if (try g.flush() != n - j + 1) return error.BadSuffix;
                const elapsed = ns(io, start);
                if (k >= 2) times[k - 2] = elapsed;
                var sum: i64 = 0;
                for (1..n + 1) |i| {
                    sum += g.nodes[i].value;
                    if (g.nodes[n + i].value != sum) return error.StaleBalance;
                }
            }
            if (n > 100) {
                std.debug.print("suffix {d} ", .{n - j + 1});
                report(if (bits) "bits" else "heap", &times);
            }
        }
    }
}
test "editing a payment changes exactly the following balances" {
    try balances(t.io, t.allocator, 100);
}

// One-based payment indices. Each tree entry holds a power-of-two range.
const Fenwick = struct {
    sums: []i64,
    fn add(f: Fenwick, i: usize, delta: i64) void {
        std.debug.assert(i > 0);
        var p = i;
        while (p < f.sums.len) : (p += p & (0 -% p)) f.sums[p] += delta;
    }
    fn window(f: Fenwick, payments: []const i64, first: usize, out: []i64) void {
        var sum = f.prefix(first - 1);
        for (out, first..) |*balance, i| {
            sum += payments[i];
            balance.* = sum;
        }
    }
    fn prefix(f: Fenwick, i: usize) i64 {
        var p = i;
        var sum: i64 = 0;
        while (p != 0) : (p &= p - 1) sum += f.sums[p];
        return sum;
    }
};
const Query = enum { tree, scan, window };
fn demand(io: std.Io, a: std.mem.Allocator, n: usize) !void {
    const sums = try a.alloc(i64, n + 1);
    defer a.free(sums);
    const output = try a.alloc(i64, n);
    defer a.free(output);
    const payments = try a.alloc(i64, n + 1);
    defer a.free(payments);
    const f = Fenwick{ .sums = sums };
    for ([_]usize{ 1, n / 2, n }) |j| {
        for ([_]usize{ 40, n }) |window| {
            for (std.meta.tags(Query)) |method| {
                @memset(sums, 0);
                @memset(payments, 1);
                for (1..n + 1) |i| f.add(i, 1);
                var times: [11]u64 = undefined;
                for (0..times.len + 2) |k| {
                    const first = n - window + 1;
                    const start = tick(io);
                    payments[j] += 1;
                    if (method == .window) {
                        f.add(j, 1);
                        f.window(payments, first, output[first - 1 ..]);
                    } else if (method == .tree) {
                        f.add(j, 1);
                        for (first..n + 1) |i| output[i - 1] = f.prefix(i);
                    } else {
                        var sum: i64 = 0;
                        for (1..n + 1) |i| {
                            sum += payments[i];
                            if (i >= first) output[i - 1] = sum;
                        }
                    }
                    const elapsed = ns(io, start);
                    if (k >= 2) times[k - 2] = elapsed;
                    for (first..n + 1) |i| {
                        const expected = i + (if (i >= j) k + 1 else 0);
                        if (output[i - 1] != expected) return error.WrongPrefix;
                    }
                }
                if (n > 100) {
                    std.debug.print("edit {d} window {d} ", .{ j, window });
                    report(@tagName(method), &times);
                }
            }
        }
    }
}
test "visible running balances and export match the known amounts" {
    try demand(t.io, t.allocator, 100);
}

test "scroll and edit with negative corrections and changing windows" {
    const n = 1023;
    var payments: [n + 1]i64 = @splat(0);
    var sums: [n + 1]i64 = @splat(0);
    var out: [40]i64 = undefined;
    const f = Fenwick{ .sums = &sums };
    var rng = std.Random.DefaultPrng.init(196);
    const rnd = rng.random();
    for (0..4096) |_| {
        const j = rnd.uintLessThan(usize, n) + 1;
        const delta = @as(i64, rnd.uintLessThan(u32, 201)) - 100;
        payments[j] += delta;
        f.add(j, delta);
        const first = rnd.uintLessThan(usize, n - out.len + 1) + 1;
        f.window(&payments, first, &out);
        var sum: i64 = 0;
        for (payments[1..], 1..) |p, i| {
            sum += p;
            if (i >= first and i < first + out.len) try t.expectEqual(sum, out[i - first]);
        }
        try t.expectEqual(sum, f.prefix(n));
    }
}
