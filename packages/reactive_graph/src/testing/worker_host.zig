//! Hosts worker tests that control UI turns or cancellation timing.
const std = @import("std");
const g = @import("../root.zig");
const t = std.testing;
const Io = std.Io;

pub const Gate = std.atomic.Value(bool);

pub const Host = struct {
    threaded: Io.Threaded,
    rt: g.Runtime,
    worker: g.Worker,
    root: g.Owner,
    wakes: std.atomic.Value(usize) = .init(0),

    pub fn init(h: *Host, limit: usize, pool: Io.Limit) !void {
        h.wakes = .init(0);
        h.threaded = .init(t.allocator, .{ .concurrent_limit = pool });
        errdefer h.threaded.deinit();
        h.rt = .init(t.allocator);
        errdefer h.rt.deinit();
        h.worker = .{ .rt = &h.rt, .io = h.threaded.io(), .gpa = t.allocator, .limit = limit, .host = h, .wake = wake };
        h.root = try g.Owner.new(&h.rt);
    }
    fn wake(p: *anyopaque) void {
        const h: *Host = @ptrCast(@alignCast(p));
        _ = h.wakes.fetchAdd(1, .monotonic);
    }
    pub fn turn(h: *Host) !void {
        h.worker.pump();
        try h.rt.executor.drain();
    }
    pub fn pumpOne(h: *Host) !void {
        for (0..5000) |_| {
            if (h.worker.hasWork()) return h.worker.pump();
            h.ms(1);
        }
        return error.Timeout;
    }
    pub fn ms(h: *Host, n: i64) void {
        h.worker.io.sleep(.fromMilliseconds(n), .awake) catch {};
    }
    pub fn settle(h: *Host) !void {
        for (0..5000) |_| {
            try h.turn();
            if (h.worker.count == 0 and !h.rt.executor.hasWork()) return;
            h.ms(1);
        }
        return error.Timeout;
    }
    pub fn deinit(h: *Host) void {
        h.root.deinit();
        h.worker.deinit();
        h.rt.deinit();
        h.threaded.deinit();
    }
};
