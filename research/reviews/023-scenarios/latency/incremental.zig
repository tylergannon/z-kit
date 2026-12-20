//! Keep the same 016 graph and field tracking as graph.zig, changing the
//! unit of recomputation to one predicate per row. Group changes by 256.
const std = @import("std");
const d = @import("domain");
const core = @import("core");
const view = @import("view");
const plain = @import("plain");
const Allocator = std.mem.Allocator;
const Heads = [std.meta.tags(d.Field).len]core.Head;
pub const Block = struct { count: usize = 0, next: usize = 0, queued: bool = false };
pub const Work = struct { rows: usize = 0, blocks: usize = 0, published: usize = 0 };

const Sheet = struct {
    graph: core.Core,
    copied: bool,
    prerequisite: ?usize = null,
    rows: []d.Task,
    heads: []Heads,
    cells: []*core.Cell,
    blocks: []Block,
    dirty: []usize,
    len: usize = 0,
    total: usize = 0,

    // The graph stores a pointer to this Sheet. Construct in place.
    fn init(self: *Sheet, a: Allocator, rows: []d.Task, copied: bool) !void {
        return self.initWithGate(a, rows, copied, null);
    }

    fn initWithGate(self: *Sheet, a: Allocator, rows: []d.Task, copied: bool, prerequisite: ?usize) !void {
        const n = rows.len;
        const heads = try a.alloc(Heads, n);
        errdefer a.free(heads);
        @memset(heads, @splat(.{}));
        const cells = try a.alloc(*core.Cell, n);
        errdefer a.free(cells);
        const blocks = try a.alloc(Block, (n + 255) / 256);
        errdefer a.free(blocks);
        @memset(blocks, .{});
        const dirty = try a.alloc(usize, blocks.len);
        errdefer a.free(dirty);
        self.* = .{ .prerequisite = prerequisite, .graph = .{ .a = a }, .rows = rows, .copied = copied, .heads = heads, .cells = cells, .blocks = blocks, .dirty = dirty };
        var mounted: usize = 0;
        errdefer {
            for (cells[0..mounted]) |cell| self.graph.unmount(cell);
            self.graph.deinit();
        }
        for (cells, 0..) |*cell, i| {
            cell.* = try self.graph.mount(predicate, self, @intCast(i));
            mounted += 1;
        }
        _ = try self.flush();
    }

    fn deinit(self: *Sheet) void {
        const a = self.graph.a;
        for (self.cells) |cell| self.graph.unmount(cell);
        self.graph.deinit();
        a.free(self.dirty);
        a.free(self.blocks);
        a.free(self.cells);
        a.free(self.heads);
    }

    fn read(ptr: *anyopaque, key: d.Key) void {
        const self: *Sheet = @ptrCast(@alignCast(ptr));
        self.graph.track(&self.heads[key.slot][@backingInt(key.field)]);
    }
    fn change(ptr: *anyopaque, key: d.Key) void {
        const self: *Sheet = @ptrCast(@alignCast(ptr));
        self.graph.wake(&self.heads[key.slot][@backingInt(key.field)]);
    }
    fn context(self: *Sheet) d.Context {
        return .{ .rows = self.rows, .allocator = self.graph.a, .observer = .{ .user = self, .onRead = read, .onChange = change } };
    }
    fn predicate(ptr: *anyopaque, i: u32) u16 {
        const self: *Sheet = @ptrCast(@alignCast(ptr));
        var ctx = self.context();
        var match = if (self.copied) view.copied(&ctx, self.rows, i) else view.direct(&ctx, self.rows, i);
        if (self.prerequisite) |p| {
            if (i != p and match) match = if (self.copied) view.copied(&ctx, self.rows, p) else view.direct(&ctx, self.rows, p);
        }
        const next: u16 = @intFromBool(match);
        const old = self.cells[i].value orelse 0;
        if (next != old) {
            const b = i / 256;
            const block = &self.blocks[b];
            if (!block.queued) {
                block.queued = true;
                self.dirty[self.len] = b;
                self.len += 1;
            }
            block.next = block.next - old + next;
        }
        return next;
    }
    fn flush(self: *Sheet) !Work {
        const start = self.graph.ran;
        try self.graph.flush();
        var next = self.total;
        for (self.dirty[0..self.len]) |b| {
            const block = &self.blocks[b];
            next = next - block.count + block.next;
            block.count = block.next;
            block.queued = false;
        }
        const work: Work = .{ .rows = self.graph.ran - start, .blocks = self.len, .published = @intFromBool(next != self.total) };
        self.len = 0;
        self.total = next;
        return work;
    }
    fn check(self: *Sheet) !void {
        var expected: usize = 0;
        for (self.rows, 0..) |_, i| expected += @intFromBool(plain.direct(self.rows, i));
        if (self.prerequisite) |p| {
            if (!plain.direct(self.rows, p)) expected = 0;
        }
        if (expected != self.total) return error.WrongCount;
    }
};

fn elapsed(io: std.Io, start: std.Io.Timestamp) u64 {
    return @intCast(start.durationTo(std.Io.Timestamp.now(io, .awake)).nanoseconds);
}
fn measure(comptime T: type, io: std.Io, n: usize, copied: bool) !void {
    const heap = std.heap.smp_allocator;
    const rows = try heap.alloc(d.Task, n);
    defer heap.free(rows);
    for (rows, 0..) |*row, i| row.* = .{ .done = i % 2 == 0, .flags = .{ .urgent = i % 5 == 0 } };
    defer for (rows) |*row| row.deinit(heap);
    var meter = std.testing.FailingAllocator.init(heap, .{});
    var sheet: T = undefined;
    const start = std.Io.Timestamp.now(io, .awake);
    try sheet.init(meter.allocator(), rows, copied);
    defer sheet.deinit();
    const init_ns = elapsed(io, start);
    try sheet.check();
    std.debug.print("{d} {s} startup {d} ns {d} B {d} allocs\n", .{ n, if (copied) "copy" else "direct", init_ns, meter.allocated_bytes - meter.freed_bytes, meter.allocations });
    for ([_]bool{ false, true }) |finish| {
        var samples: [15]u64 = undefined;
        for (0..samples.len + 2) |i| {
            var ctx = sheet.context();
            const t = std.Io.Timestamp.now(io, .awake);
            if (finish) view.finish(&ctx, &rows[2 * i + 1]) else view.rename(&ctx, &rows[1], if (i % 2 == 0) "Buy mil" else "Buy milk");
            try ctx.commit();
            const work = try sheet.flush();
            const ns = elapsed(io, t);
            if (i >= 2) samples[i - 2] = ns;
            if (work.rows != @as(usize, @intFromBool(finish or copied)) or work.blocks != @as(usize, @intFromBool(finish and (2 * i + 1) % 5 == 0))) return error.WrongWork;
        }
        try sheet.check();
        std.mem.sort(u64, &samples, {}, std.sort.asc(u64));
        std.debug.print("{s} median {d} ns\n", .{ if (finish) "finish" else "rename", samples[7] });
    }
    try scatter(io, &sheet);
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len > 1 and (std.mem.eql(u8, args[1], "gate") or std.mem.eql(u8, args[1], "factored"))) {
        for ([_]usize{ 10000, 100000, 500000 }) |n| for ([_]bool{ false, true }) |copy| try gateCost(init.io, n, copy, std.mem.eql(u8, args[1], "factored"));
        return;
    }
    inline for (.{ Sheet, @import("compact.zig").Compact }) |T| {
        std.debug.print("{s}\n", .{@typeName(T)});
        for ([_]usize{ 10000, 100000, 500000 }) |n| for ([_]bool{ false, true }) |copied| try measure(T, init.io, n, copied);
    }
}

test "completed task gains a dependency on urgency while still hidden" {
    for ([_]bool{ false, true }) |copied| {
        var rows: [2]d.Task = @splat(.{});
        var sheet: Sheet = undefined;
        try sheet.init(std.testing.allocator, &rows, copied);
        defer sheet.deinit();
        var a = sheet.context();
        view.finish(&a, &rows[0]);
        try a.commit();
        try std.testing.expectEqual(Work{ .rows = 1 }, try sheet.flush());
        try sheet.check();
        var b = sheet.context();
        view.urgent(&b, &rows[0]);
        try b.commit();
        try std.testing.expectEqual(Work{ .rows = 1, .blocks = 1, .published = 1 }, try sheet.flush());
        try sheet.check();
    }
}

fn scatter(io: std.Io, sheet: anytype) !void {
    const rows = sheet.rows;
    const a = std.heap.smp_allocator;
    const indices = try a.alloc(usize, rows.len / 2 - 17);
    defer a.free(indices);
    for (indices, 0..) |*p, i| p.* = (i + 17) * 2 + 1;
    var prng = std.Random.DefaultPrng.init(194);
    prng.random().shuffle(usize, indices);
    const count = @min(indices.len, 32768);
    const batches = 16;
    const len = count / batches;
    var times: [batches]u64 = undefined;
    for (&times, 0..) |*time, j| {
        const start = std.Io.Timestamp.now(io, .awake);
        for (indices[j * len ..][0..len]) |i| {
            var ctx = sheet.context();
            view.finish(&ctx, &rows[i]);
            try ctx.commit();
            const work = try sheet.flush();
            if (work.rows != 1 or work.published != @as(usize, @intFromBool(rows[i].flags.urgent))) return error.WrongScatter;
        }
        time.* = elapsed(io, start) / len;
    }
    try sheet.check();
    std.mem.sort(u64, &times, {}, std.sort.asc(u64));
    std.debug.print("scattered {d} edits median batch {d} ns/edit\n", .{ len * batches, times[8] });
}

pub fn batchCheck(sheet: anytype) !void {
    const rows = sheet.rows;
    var ctx = sheet.context();
    for ([_]usize{ 2, 4, 257 }) |i| {
        view.finish(&ctx, &rows[i]);
        view.urgent(&ctx, &rows[i]);
    }
    try ctx.commit();
    try std.testing.expectEqual(Work{ .rows = 3, .blocks = 2, .published = 1 }, try sheet.flush());
    try sheet.check();
    var swap = sheet.context();
    // Remove and add one contribution in separate blocks in this commit.
    swap.assign(2, .done, &rows[2].done, false);
    view.finish(&swap, &rows[258]);
    view.urgent(&swap, &rows[258]);
    try swap.commit();
    try std.testing.expectEqual(Work{ .rows = 2, .blocks = 2, .published = 0 }, try sheet.flush());
    try sheet.check();
}

test "batch joins and cancelling updates never publish an intermediate count" {
    for ([_]bool{ false, true }) |copied| {
        var rows: [513]d.Task = @splat(.{});
        var sheet: Sheet = undefined;
        try sheet.init(std.testing.allocator, &rows, copied);
        defer sheet.deinit();
        try batchCheck(&sheet);
    }
}

pub fn branchCheck(sheet: anytype) !void {
    const row = &sheet.rows[0];
    var a = sheet.context();
    view.finish(&a, row);
    try a.commit();
    try std.testing.expectEqual(Work{ .rows = 1 }, try sheet.flush());
    var b = sheet.context();
    b.assign(0, .done, &row.done, false);
    try b.commit();
    try std.testing.expectEqual(Work{ .rows = 1 }, try sheet.flush());
    var c = sheet.context();
    view.urgent(&c, row);
    try c.commit();
    try std.testing.expectEqual(Work{ .rows = @intFromBool(sheet.copied) }, try sheet.flush());
    var e = sheet.context();
    view.finish(&e, row);
    try e.commit();
    try std.testing.expectEqual(Work{ .rows = 1, .blocks = 1, .published = 1 }, try sheet.flush());
    try sheet.check();
}

test "a branch drops one field without changing output" {
    for ([_]bool{ false, true }) |copied| {
        var rows: [2]d.Task = @splat(.{});
        var sheet: Sheet = undefined;
        try sheet.init(std.testing.allocator, &rows, copied);
        defer sheet.deinit();
        try branchCheck(&sheet);
    }
}

test {
    _ = @import("compact.zig");
}

test "another task gates eligibility and no longer matters after local withdrawal" {
    for ([_]bool{ false, true }) |copied| {
        var rows: [3]d.Task = .{ .{ .flags = .{ .urgent = true } }, .{ .done = true, .flags = .{ .urgent = true } }, .{} };
        var sheet: Sheet = undefined;
        try sheet.initWithGate(std.testing.allocator, &rows, copied, 0);
        defer sheet.deinit();
        try sheet.check();
        var a = sheet.context();
        view.finish(&a, &rows[0]);
        try a.commit();
        try std.testing.expectEqual(Work{ .rows = 2, .blocks = 1, .published = 1 }, try sheet.flush());
        try sheet.check();
        var b = sheet.context();
        b.assign(1, .done, &rows[1].done, false);
        try b.commit();
        try std.testing.expectEqual(Work{ .rows = 1, .blocks = 1, .published = 1 }, try sheet.flush());
        try sheet.check();
        var c = sheet.context();
        c.assign(0, .done, &rows[0].done, false);
        try c.commit();
        try std.testing.expectEqual(Work{ .rows = 1, .blocks = 1, .published = 1 }, try sheet.flush());
        try sheet.check();
    }
}

fn gateCost(io: std.Io, n: usize, copied: bool, factored: bool) !void {
    const a = std.heap.smp_allocator;
    const rows = try a.alloc(d.Task, n);
    defer a.free(rows);
    @memset(rows, .{ .done = true, .flags = .{ .urgent = true } });
    var sheet: Sheet = undefined;
    try sheet.initWithGate(a, rows, copied, if (factored) null else 0);
    defer sheet.deinit();
    var samples: [9]u64 = undefined;
    for (0..samples.len + 2) |i| {
        const value = i % 2 == 1;
        var ctx = sheet.context();
        const start = std.Io.Timestamp.now(io, .awake);
        if (value) view.finish(&ctx, &rows[0]) else ctx.assign(0, .done, &rows[0].done, false);
        try ctx.commit();
        const work = try sheet.flush();
        const count = if (factored) gatedTotal(&sheet) else sheet.total;
        const ns = elapsed(io, start);
        if (i >= 2) samples[i - 2] = ns;
        if (work.rows != (if (factored) @as(usize, 1) else n) or count != (if (value) n else 0) or work.published != 1) return error.IncorrectGate;
    }
    std.mem.sort(u64, &samples, {}, std.sort.asc(u64));
    std.debug.print("gate {d} {s} median {d} ns\n", .{ n, if (copied) "copy" else "direct", samples[4] });
}

// Only the displayed count is gated. The local sum stays current.
fn gatedTotal(sheet: *Sheet) usize {
    return if (sheet.cells[0].value.? != 0) sheet.total else 0;
}
test "factored gate matches a count after editing while closed and reopening" {
    for ([_]bool{ false, true }) |copy| {
        var rows: [513]d.Task = @splat(.{ .flags = .{ .urgent = true } });
        var sheet: Sheet = undefined;
        try sheet.init(std.testing.allocator, &rows, copy);
        defer sheet.deinit();
        for ([_]usize{ 5, 300, 0, 23, 0, 15, 0 }) |i| {
            var ctx = sheet.context();
            if (rows[i].done) ctx.assign(i, .done, &rows[i].done, false) else view.finish(&ctx, &rows[i]);
            if (i == 0) view.finish(&ctx, &rows[63]);
            try ctx.commit();
            _ = try sheet.flush();
            var expected: usize = 0;
            for (0..rows.len) |j| expected += @intFromBool(plain.direct(&rows, j) and plain.direct(&rows, 0));
            try std.testing.expectEqual(expected, gatedTotal(&sheet));
        }
    }
}

test "mixed batches agree with plain Zig at every row and publication" {
    const n = 519; // a partial third block
    inline for (.{ Sheet, @import("compact.zig").Compact }) |T| {
        for ([_]bool{ false, true }) |copy| {
            var rows: [n]d.Task = @splat(.{});
            defer for (&rows) |*row| row.deinit(std.testing.allocator);
            var sheet: T = undefined;
            try sheet.init(std.testing.allocator, &rows, copy);
            defer sheet.deinit();
            var rng = std.Random.DefaultPrng.init(424242);
            const rnd = rng.random();
            for (0..1024) |event| {
                const before = sheet.total;
                var ctx = sheet.context();
                const k = if (event % 64 == 0) n else rnd.uintLessThan(usize, 9) + 1;
                for (0..k) |j| {
                    const i = if (j % 3 == 0) event % n else rnd.uintLessThan(usize, n);
                    const row = &rows[i];
                    switch (rnd.uintLessThan(u8, 5)) {
                        0 => view.finish(&ctx, row),
                        1 => view.urgent(&ctx, row),
                        2 => ctx.assign(i, .done, &row.done, false),
                        3 => ctx.assign(i, .flags_urgent, &row.flags.urgent, false),
                        else => view.rename(&ctx, row, if (event % 2 == 0) "red" else "pear"),
                    }
                }
                try ctx.commit();
                const work = try sheet.flush();
                var reference: usize = 0;
                for (0..n) |i| {
                    const expected = plain.direct(&rows, i);
                    const value = if (T == Sheet) sheet.cells[i].value.? != 0 else sheet.state[i].value;
                    try std.testing.expectEqual(expected, value);
                    reference += @intFromBool(expected);
                }
                try std.testing.expectEqual(reference, sheet.total);
                try std.testing.expectEqual(@as(usize, @intFromBool(reference != before)), work.published);
            }
        }
    }
}
