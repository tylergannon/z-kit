//! A stand-in for the GLib main loop in tests: a thread pool, a runtime, a worker
//! and a `settle` that pumps finished jobs until nothing is left to do.
const std = @import("std");
const g = @import("reactive_graph");
const t = std.testing;

pub const Host = struct {
    threaded: std.Io.Threaded,
    rt: g.Runtime,
    worker: g.Worker,

    /// `h` must stay at this address until `deinit`.
    pub fn init(h: *Host) void {
        h.threaded = .init(t.allocator, .{ .concurrent_limit = .unlimited });
        h.rt = .init(t.allocator);
        h.worker = .{ .rt = &h.rt, .io = h.threaded.io(), .gpa = t.allocator, .limit = 4, .host = h, .wake = wake };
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
