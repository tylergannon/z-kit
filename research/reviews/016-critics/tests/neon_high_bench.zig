//! Deterministic memory footprint + multi-edit cliff measurements for 016-handles/store.zig.
//! Run with: zig run -OReleaseFast critique_bench.zig
const std = @import("std");
const h = @import("store.zig");

const Flags = struct {
    done: bool = false,
    urgent: bool = false,
};

const Task = struct {
    id: u32,
    flags: Flags = .{},
    points: u16 = 0,
    title: []const u8 = "",
};

const Root = struct {
    next_id: u32 = 1,
    selected: ?u32 = null,
};

const Board = h.Store(Root, Task);

fn viewDone(s: *Board, id: u32) u16 {
    const task = s.item(id) orelse return h.missing;
    return @intFromBool(task.child("flags").child("done").get());
}
fn viewUrgent(s: *Board, id: u32) u16 {
    const task = s.item(id) orelse return h.missing;
    return @intFromBool(task.child("flags").child("urgent").get());
}
fn viewPoints(s: *Board, id: u32) u16 {
    const task = s.item(id) orelse return h.missing;
    return task.child("points").get();
}

const Each = h.Each(Board, .{ viewDone, viewUrgent, viewPoints });

const CountingAllocator = struct {
    child: std.mem.Allocator,
    live_bytes: usize = 0,
    peak_bytes: usize = 0,
    alloc_count: usize = 0,
    free_count: usize = 0,

    fn allocator(self: *CountingAllocator) std.mem.Allocator {
        return .{
            .ptr = self,
            .vtable = &.{
                .alloc = alloc,
                .resize = resize,
                .remap = remap,
                .free = free,
            },
        };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        const res = self.child.rawAlloc(len, alignment, ret_addr) orelse return null;
        self.live_bytes += len;
        self.peak_bytes = @max(self.peak_bytes, self.live_bytes);
        self.alloc_count += 1;
        return res;
    }

    fn resize(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        if (!self.child.rawResize(buf, alignment, new_len, ret_addr)) return false;
        self.live_bytes = self.live_bytes - buf.len + new_len;
        self.peak_bytes = @max(self.peak_bytes, self.live_bytes);
        return true;
    }

    fn remap(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        const res = self.child.rawRemap(buf, alignment, new_len, ret_addr) orelse return null;
        self.live_bytes = self.live_bytes - buf.len + new_len;
        self.peak_bytes = @max(self.peak_bytes, self.live_bytes);
        return res;
    }

    fn free(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        self.child.rawFree(buf, alignment, ret_addr);
        self.live_bytes -= buf.len;
        self.free_count += 1;
    }
};

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    std.debug.print("sizes: Task={d}B Handle(Task)={d}B Slot={d}B Cell={d}B Row={d}B\n", .{
        @sizeOf(Task),
        @sizeOf(h.Handle(Task)),
        @sizeOf(Board.Slot),
        @sizeOf(h.Cell),
        @sizeOf(Each.Row),
    });

    const n: usize = 100_000;
    var counter = CountingAllocator{ .child = std.heap.smp_allocator };
    const a = counter.allocator();

    var board: Board = undefined;
    board.init(a, .{});
    defer board.deinit();
    var each: Each = .{ .s = &board };
    defer each.deinit();

    var next_id: u32 = 1;
    for (0..n) |i| {
        _ = try board.append(next_id, .{ .id = next_id, .points = @intCast(i % 7) });
        next_id += 1;
    }
    try each.reconcile();
    try board.flush();

    const raw_bytes = n * @sizeOf(Task);
    std.debug.print("n={d} raw_data={d}B live_heap={d}B ({d:.1}x) peak_heap={d}B allocs={d} ({d:.1}/item)\n", .{
        n,
        raw_bytes,
        counter.live_bytes,
        @as(f64, @floatFromInt(counter.live_bytes)) / @as(f64, @floatFromInt(raw_bytes)),
        counter.peak_bytes,
        counter.alloc_count,
        @as(f64, @floatFromInt(counter.alloc_count)) / @as(f64, @floatFromInt(n)),
    });

    // Shrink to 10 items and check retained heap memory (never shrinks!)
    const bytes_before_clear = counter.live_bytes;
    while (board.order.items.len > 10) board.remove(board.order.items.len - 1);
    try each.reconcile();
    try board.flush();
    std.debug.print("after_shrink_to_10: live_heap={d}B (was {d}B, retained {d:.1}%)\n", .{
        counter.live_bytes,
        bytes_before_clear,
        @as(f64, @floatFromInt(counter.live_bytes)) * 100.0 / @as(f64, @floatFromInt(bytes_before_clear)),
    });

    // Refill to 100,000 for multi-edit cliff & removeKey timings
    while (board.order.items.len < n) {
        _ = try board.append(next_id, .{ .id = next_id, .points = 1 });
        next_id += 1;
    }
    try each.reconcile();
    try board.flush();

    // 1. Single append + remove (hits `one` fast path)
    {
        const iters = 200;
        const start = std.Io.Timestamp.now(io, .awake);
        for (0..iters) |step| {
            if (step % 2 == 0) {
                _ = try board.append(next_id, .{ .id = next_id });
                next_id += 1;
            } else {
                board.remove(board.order.items.len - 1);
            }
            try each.reconcile();
            try board.flush();
        }
        const ns: u64 = @intCast(start.durationTo(std.Io.Timestamp.now(io, .awake)).nanoseconds);
        std.debug.print("bench_100k single_append_or_remove: {d} ns/event\n", .{ns / iters});
    }

    // 2. Two appends in one batch, then two removes in next batch (falls off `one` fast path!)
    {
        const iters = 40;
        const start = std.Io.Timestamp.now(io, .awake);
        for (0..iters) |step| {
            if (step % 2 == 0) {
                _ = try board.append(next_id, .{ .id = next_id });
                next_id += 1;
                _ = try board.append(next_id, .{ .id = next_id });
                next_id += 1;
            } else {
                board.remove(board.order.items.len - 1);
                board.remove(board.order.items.len - 1);
            }
            try each.reconcile();
            try board.flush();
        }
        const ns: u64 = @intCast(start.durationTo(std.Io.Timestamp.now(io, .awake)).nanoseconds);
        std.debug.print("bench_100k two_appends_or_removes_in_one_batch: {d} ns/event\n", .{ns / iters});
    }

    // 3. One front insert + one back append in one batch (head=0, tail=0 => full 100k hash rebuild!)
    {
        const iters = 20;
        const placed_before = each.placed;
        const start = std.Io.Timestamp.now(io, .awake);
        for (0..iters) |step| {
            if (step % 2 == 0) {
                _ = try board.insert(0, next_id, .{ .id = next_id });
                next_id += 1;
                _ = try board.append(next_id, .{ .id = next_id });
                next_id += 1;
            } else {
                board.remove(0);
                board.remove(board.order.items.len - 1);
            }
            try each.reconcile();
            try board.flush();
        }
        const ns: u64 = @intCast(start.durationTo(std.Io.Timestamp.now(io, .awake)).nanoseconds);
        std.debug.print("bench_100k front_plus_back_in_one_batch: {d} ns/event (re-placed {d} rows/event)\n", .{
            ns / iters,
            (each.placed - placed_before) / iters,
        });
    }

    // 4. removeKey on the last item (O(N) linear scan of order!)
    {
        const iters = 200;
        const start = std.Io.Timestamp.now(io, .awake);
        for (0..iters) |_| {
            const k = next_id;
            next_id += 1;
            _ = try board.append(k, .{ .id = k });
            try each.reconcile();
            try board.flush();
            _ = board.removeKey(k);
            try each.reconcile();
            try board.flush();
        }
        const ns: u64 = @intCast(start.durationTo(std.Io.Timestamp.now(io, .awake)).nanoseconds);
        std.debug.print("bench_100k append_plus_removeKey_last: {d} ns/pair\n", .{ns / iters});
    }
}
