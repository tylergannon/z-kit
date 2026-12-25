//! A stand-in for the GLib main loop in tests: a thread pool, a runtime, a worker
//! and a `settle` that pumps finished jobs until nothing is left to do.
const std = @import("std");
const g = @import("reactive_graph");
const t = std.testing;

/// An allocator that refuses once its count of allowed requests runs out, to
/// play "out of memory" at a chosen moment. Safe to share with worker threads.
pub const Flaky = struct {
    left: std.atomic.Value(i64) = .init(std.math.maxInt(i64)),

    pub fn allocator(f: *Flaky) std.mem.Allocator {
        return .{ .ptr = f, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }
    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const f: *Flaky = @ptrCast(@alignCast(ctx));
        if (f.left.fetchSub(1, .monotonic) <= 0) return null;
        return t.allocator.rawAlloc(len, alignment, ra);
    }
    fn resize(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ra: usize) bool {
        return t.allocator.rawResize(memory, alignment, new_len, ra);
    }
    fn remap(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ra: usize) ?[*]u8 {
        return t.allocator.rawRemap(memory, alignment, new_len, ra);
    }
    fn free(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ra: usize) void {
        t.allocator.rawFree(memory, alignment, ra);
    }
};

pub const Host = struct {
    /// What the worker allocates from. Open-handed unless a test says otherwise.
    flaky: Flaky,
    threaded: std.Io.Threaded,
    rt: g.Runtime,
    worker: g.Worker,

    /// `h` must stay at this address until `deinit`.
    pub fn init(h: *Host) void {
        h.threaded = .init(t.allocator, .{ .concurrent_limit = .unlimited });
        h.rt = .init(t.allocator);
        h.flaky = .{};
        h.worker = .{ .rt = &h.rt, .io = h.threaded.io(), .gpa = h.flaky.allocator(), .limit = 4, .host = h, .wake = wake };
    }

    fn wake(_: *anyopaque) void {}

    pub fn turn(h: *Host) !void {
        h.worker.pump();
        try h.rt.executor.drain();
    }

    pub fn ms(h: *Host, n: i64) void {
        h.worker.io.sleep(.fromMilliseconds(n), .awake) catch {};
    }

    /// Runs until every job has been delivered and every effect has run.
    pub fn settle(h: *Host) !void {
        for (0..10000) |_| {
            try h.turn();
            if (h.worker.count == 0 and !h.rt.executor.hasWork()) return;
            h.ms(1);
        }
        return error.Timeout;
    }

    /// Call after the owners are closed.
    pub fn deinit(h: *Host) void {
        h.worker.deinit();
        h.rt.deinit();
        h.threaded.deinit();
    }
};
