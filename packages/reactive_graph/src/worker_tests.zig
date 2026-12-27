const std = @import("std");
const g = @import("root.zig");
const t = std.testing;
const Io = std.Io;

pub const Gate = std.atomic.Value(bool);

/// Owned text, the shape a route or decoded tile has.
pub const Text = struct {
    gpa: std.mem.Allocator,
    s: []u8,
    pub fn init(gpa: std.mem.Allocator, s: []const u8) !Text {
        return .{ .gpa = gpa, .s = try gpa.dupe(u8, s) };
    }
    pub fn clone(self: *const Text) !Text {
        return init(self.gpa, self.s);
    }
    pub fn deinit(self: *Text) void {
        self.gpa.free(self.s);
    }
};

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
    fn pumpOne(h: *Host) !void {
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

pub const Q = struct {
    text: Text,
    gate: ?*Gate = null,
    pub fn clone(self: *const Q) !Q {
        return .{ .text = try self.text.clone(), .gate = self.gate };
    }
    pub fn deinit(self: *Q) void {
        self.text.deinit();
    }
};
pub fn q(s: []const u8, gate: ?*Gate) !Q {
    return .{ .text = try Text.init(t.allocator, s), .gate = gate };
}
/// Waits for its gate or its cancel flag, then upper-cases.
pub fn shout(c: g.Control, in: *const Q) anyerror!Text {
    if (in.gate) |gate| while (!gate.load(.acquire)) {
        try c.check();
        try c.io.sleep(.fromMilliseconds(1), .awake);
    };
    if (in.text.s.len == 0) return error.Empty;
    const out = try Text.init(c.gpa, in.text.s);
    for (out.s) |*b| b.* = std.ascii.toUpper(b.*);
    return out;
}

fn ownedSignals(a: std.mem.Allocator) !void {
    var rt = g.Runtime.init(a);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    var first = try Text.init(a, "first");
    const s = g.RwSignal(Text).newWithDrop(root, first, Text.deinit) catch |err| {
        first.deinit();
        return err;
    };
    try s.set(try Text.init(a, "second"));
    var w = try s.write();
    defer w.deinit();
    w.replace(try Text.init(a, "third"));
    try w.commit();
    var shared = try Text.init(a, "shared");
    const arc = g.ArcRwSignal(Text).newWithDrop(&rt, shared, Text.deinit) catch |err| {
        shared.deinit();
        return err;
    };
    defer arc.deinit();
    try arc.set(try Text.init(a, "updated"));
    var r = try s.readUntracked();
    defer r.deinit();
    root.deinit();
    try t.expectEqualStrings("third", r.value.s);
}

test "owned signals transfer on success, replace exactly once and pin through teardown" {
    try t.checkAllAllocationFailures(t.allocator, ownedSignals, .{});
}

test "worker lanes overlap off the UI, cancellation never runs waiting work, delivery runs on UI" {
    const Input = struct {
        started: *std.atomic.Value(usize),
        gate: *Gate,
        ui: std.Thread.Id,
        fn run(c: g.Control, in: *const @This()) anyerror!Text {
            if (std.Thread.getCurrentId() == in.ui) return error.Inline;
            _ = in.started.fetchAdd(1, .release);
            while (!in.gate.load(.acquire)) {
                try c.check();
                try c.io.sleep(.fromMilliseconds(1), .awake);
            }
            return Text.init(c.gpa, "finished");
        }
    };
    const Sink = struct {
        ui: std.Thread.Id,
        received: usize = 0,
        canceled: usize = 0,
        fn done(self: *@This(), result: anyerror!Text) anyerror!void {
            try t.expectEqual(self.ui, std.Thread.getCurrentId());
            var value = result catch |err| {
                if (err != error.Canceled) return err;
                self.canceled += 1;
                return;
            };
            defer value.deinit();
            try t.expectEqualStrings("finished", value.s);
            self.received += 1;
        }
    };
    var gate = Gate.init(false);
    var started = std.atomic.Value(usize).init(0);
    var sink = Sink{ .ui = std.Thread.getCurrentId() };
    const in = Input{ .started = &started, .gate = &gate, .ui = sink.ui };
    var h: Host = undefined;
    try h.init(2, .unlimited);
    defer h.deinit();
    const first = try h.worker.submit(Input, Text, in, &sink, Input.run, Sink.done);
    _ = try h.worker.submit(Input, Text, in, &sink, Input.run, Sink.done);
    const waiting = try h.worker.submit(Input, Text, in, &sink, Input.run, Sink.done);
    for (0..5000) |_| {
        if (started.load(.acquire) == 2) break;
        h.ms(1);
    } else return error.Timeout;
    waiting.cancel();
    first.cancel();
    gate.store(true, .release);
    for (0..5000) |_| {
        if (h.worker.hasWork() and h.wakes.load(.monotonic) != 0) break;
        h.ms(1);
    } else return error.Timeout;
    try t.expectEqual(0, sink.received);
    try h.settle();
    try t.expectEqual(2, started.load(.acquire));
    try t.expectEqual(1, sink.received);
    try t.expectEqual(2, sink.canceled);
}

test "thread pool refusal delivers a deferred error without running work inline" {
    var seen = false;
    var h: Host = undefined;
    try h.init(1, .nothing);
    defer h.deinit();
    const Sink = struct {
        fn done(flag: *bool, result: anyerror!Text) anyerror!void {
            try t.expectError(error.ConcurrencyUnavailable, result);
            flag.* = true;
        }
    };
    _ = try h.worker.submit(Q, Text, try q("hello", null), &seen, shout, Sink.done);
    try t.expect(!seen);
    try h.settle();
    try t.expect(seen);
}

const ScopedSink = struct {
    token: g.CancelToken = undefined,
    completed: usize = 0,
    canceled: usize = 0,

    fn done(s: *@This(), result: anyerror!Text) !void {
        // The callback may cause a close, cancellation or another submit.
        try t.expect(s.token.slot.get() == null);
        s.token.cancel();
        var value = result catch |err| {
            if (err != error.Canceled) return err;
            s.canceled += 1;
            return;
        };
        defer value.deinit();
        try t.expectEqualStrings("TILE", value.s);
        s.completed += 1;
    }

    fn submit(s: *@This(), h: *Host, owner: g.Owner, gate: ?*Gate) !void {
        var input = try q("tile", gate);
        errdefer input.deinit();
        s.token = try h.worker.submitScoped(owner, Q, Text, input, s, shout, done);
    }
};

test "scoped cancellation expires before delivery and cannot target reused slots" {
    var h: Host = undefined;
    var s = ScopedSink{};
    var gate = Gate.init(false);
    try h.init(1, .unlimited);
    defer h.deinit();
    try s.submit(&h, h.root, &gate);
    const stale = s.token;
    s.token.cancel();
    stale.cancel();
    try h.settle();
    try t.expectEqual(1, s.canceled);

    const high_water = h.rt.arena.slots.items.len;
    for (0..32) |_| {
        try s.submit(&h, h.root, null);
        stale.cancel();
        try h.settle();
        try t.expectEqual(high_water, h.rt.arena.slots.items.len);
    }
    try t.expectEqual(32, s.completed);
    try t.expectEqual(1, s.canceled);
    try s.submit(&h, h.root, null);
    try h.pumpOne();
    s.token.cancel();
    s.token.cancel();
    try h.settle();
    try t.expectEqual(32, s.completed);
    try t.expectEqual(2, s.canceled);
    h.worker.deinit();
    s.token.cancel();
}

test "cancelAndSuppress retires a queued submission before the same key is reused" {
    var h: Host = undefined;
    var gate = Gate.init(false);
    var blocker = ScopedSink{};
    var tile = ScopedSink{};
    try h.init(1, .unlimited);
    defer h.deinit();
    try blocker.submit(&h, h.root, &gate);
    try tile.submit(&h, h.root, null);
    const old = tile.token;
    const high_water = h.rt.arena.slots.items.len;
    old.cancelAndSuppress();
    try t.expect(h.worker.head == null);

    // Reuse the callback context and arena slot before draining the old job.
    try tile.submit(&h, h.root, null);
    try t.expectEqual(high_water, h.rt.arena.slots.items.len);
    old.cancelAndSuppress();
    old.cancel();
    try h.rt.executor.drain();
    try t.expectEqual(2, h.worker.count);
    try t.expectEqual(0, tile.canceled);
    try t.expectEqual(0, tile.completed);

    // A running job must also see the cancel flag to release the lane.
    blocker.token.cancelAndSuppress();
    try h.settle();
    try t.expectEqual(0, blocker.canceled);
    try t.expectEqual(0, blocker.completed);
    try t.expectEqual(0, tile.canceled);
    try t.expectEqual(1, tile.completed);
}

test "cancelAndSuppress drops completed owned output even after ordinary cancellation" {
    var h: Host = undefined;
    var tile = ScopedSink{};
    try h.init(1, .unlimited);
    defer h.deinit();
    for ([_]bool{ false, true }) |cancel_first| {
        try tile.submit(&h, h.root, null);
        try h.pumpOne(); // The executor now holds an allocated Text.
        const old = tile.token;
        if (cancel_first) old.cancel();
        old.cancelAndSuppress();
        old.cancelAndSuppress();
        try h.settle();
        old.cancelAndSuppress();
        try t.expectEqual(0, tile.completed);
        try t.expectEqual(0, tile.canceled);
    }
}

test "scoped jobs cancel at owner cleanup and never call a retired context" {
    var h: Host = undefined;
    var s = ScopedSink{};
    var gate = Gate.init(false);
    try h.init(1, .unlimited);
    defer h.deinit();
    const view = try h.root.child();
    try s.submit(&h, view, &gate);
    const running = s.token;
    try s.submit(&h, view, null);
    const waiting = s.token;
    view.cleanup();
    try s.submit(&h, view, null);
    running.cancel();
    waiting.cancel();
    try h.settle();
    try t.expectEqual(1, s.completed);
    try t.expectEqual(0, s.canceled);

    try s.submit(&h, view, null);
    try h.pumpOne();
    // Drain a successful owned result from a cleanup hook, while the
    // registration still exists but earlier cleanups may have freed ctx.
    try view.onCleanup(&h, struct {
        fn drain(host: *Host) void {
            host.rt.executor.runUntilIdle() catch unreachable;
        }
    }.drain);
    view.cleanup();
    try t.expectEqual(0, h.worker.count);
    try t.expectEqual(1, s.completed);
    try t.expectEqual(0, s.canceled);

    try s.submit(&h, view, &gate);
    view.deinit();
    try t.expectError(error.Disposed, s.submit(&h, view, null));
    h.worker.deinit();
    s.token.cancel();
    try t.expectEqual(1, s.completed);
    try t.expectEqual(0, s.canceled);
}
