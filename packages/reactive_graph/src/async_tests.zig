const std = @import("std");
const g = @import("root.zig");
const t = std.testing;
const helpers = @import("worker_tests.zig");
const Host = helpers.Host;
const Gate = helpers.Gate;
const Text = helpers.Text;
const Q = helpers.Q;
const q = helpers.q;
const shout = helpers.shout;
const Search = g.Action(Q, Text);

fn expectValue(a: Search, want: ?[]const u8) !void {
    var guard = try (try a.value()).readUntracked();
    defer guard.deinit();
    if (want) |s| try t.expectEqualStrings(s, guard.value.*.?.ok.s) else try t.expect(guard.value.* == null);
}

test "action: a late older result never replaces a newer one" {
    var h: Host = undefined;
    try h.init(4, .unlimited);
    defer h.deinit();
    const a = try Search.new(h.root, &h.worker, shout);
    var slow = Gate.init(false);
    _ = try a.dispatch(try q("ca", &slow));
    const winner = try a.dispatch(try q("cafe", null));
    for (0..5000) |_| {
        if (try (try a.version()).getUntracked() != 0) break;
        try h.turn();
        h.ms(1);
    }
    try expectValue(a, "CAFE");
    try t.expect(try a.pending());
    slow.store(true, .release);
    try h.settle();
    try expectValue(a, "CAFE");
    try t.expectEqual(winner.id, try a.publishedId());
    try t.expect(!try a.pending());
    try t.expectEqual(1, try (try a.version()).getUntracked());
    try t.expect((try (try a.input()).getUntracked()) == null);
    // Errors are values, not lost.
    const failed = try a.dispatch(try q("", null));
    try h.settle();
    try t.expectEqual(error.Empty, (try (try a.value()).getUntracked()).?.err);
    try t.expectEqual(failed.id, try a.publishedId());
}

test "action: abort settles at once, a stale abort does nothing, UI code can resolve" {
    var h: Host = undefined;
    try h.init(1, .unlimited);
    defer h.deinit();
    const a = try Search.new(h.root, &h.worker, shout);
    var never = Gate.init(false);
    const first = try a.dispatch(try q("one", &never));
    const second = try a.dispatch(try q("two", &never)); // waiting for the lane
    try second.abort();
    try first.abort();
    try t.expect(!try a.pending());
    try h.settle();
    try expectValue(a, null);
    const third = try a.dispatch(try q("three", null));
    try h.settle();
    try third.abort();
    try expectValue(a, "THREE");
    const dialog = try a.begin(try q("path", null));
    try t.expect(try a.pending());
    try dialog.resolve(try Text.init(t.allocator, "picked"));
    try expectValue(a, "picked");
}

test "action: publishedId tracks the retained success or error across retries and aborts" {
    var h: Host = undefined;
    try h.init(1, .unlimited);
    defer h.deinit();
    const a = try Search.new(h.root, &h.worker, shout);
    const View = struct {
        search: Search,
        runs: usize = 0,
        id: ?u64 = null,
        failure: ?anyerror = null,

        fn render(v: *@This()) !void {
            v.runs += 1;
            v.id = try v.search.publishedId();
            var result = try (try v.search.value()).readUntracked();
            defer result.deinit();
            try t.expectEqual(v.id == null, result.value.* == null);
            v.failure = if (result.value.*) |outcome| switch (outcome) {
                .ok => null,
                .err => |err| err,
            } else null;
        }
    };
    var view = View{ .search = a };
    _ = try g.ImmediateEffect.new(h.root, &view, View.render);
    try t.expectEqual(1, view.runs);
    const first = try a.dispatchLatest(try q("same", null));
    try h.settle();
    try t.expectEqual(first.id, view.id.?);
    try expectValue(a, "SAME");
    const retry = try a.beginLatest(try q("same", null));
    try retry.abort();
    try t.expectEqual(first.id, try a.publishedId());
    try t.expectEqual(2, view.runs);

    const failed = try a.beginLatest(try q("same", null));
    try failed.resolve(error.Timeout);
    try retry.resolve(try Text.init(t.allocator, "late"));
    try t.expectEqual(failed.id, view.id.?);
    try t.expectEqual(error.Timeout, view.failure.?);
    const canceled = try a.beginLatest(try q("same", null));
    try canceled.resolve(error.Canceled);
    try t.expectEqual(failed.id, try a.publishedId());
    try t.expectEqual(3, view.runs);
    try t.expectEqual(2, try (try a.version()).getUntracked());
    {
        const blocked = try a.beginLatest(try q("next", null));
        var previous = try (try a.value()).readUntracked();
        defer previous.deinit();
        try t.expectError(error.Borrowed, blocked.resolve(try Text.init(t.allocator, "blocked")));
        try t.expectEqual(error.Timeout, previous.value.*.?.err);
        try t.expectEqual(failed.id, try a.publishedId());
    }
    a.deinit();
    try t.expectError(error.Disposed, a.publishedId());
}

test "action: latest retires running, queued and manual tickets only on acceptance" {
    var h: Host = undefined;
    var never = Gate.init(false);
    try h.init(1, .unlimited);
    defer h.deinit();
    const a = try Search.new(h.root, &h.worker, shout);
    const running = try a.dispatch(try q("running", &never));
    const queued = try a.dispatch(try q("queued", &never));
    const manual = try a.begin(try q("manual", null));
    h.worker.limit = 0;
    try t.expectError(error.InvalidLimit, a.dispatchLatest(try q("rejected", null)));
    h.worker.limit = 1;
    try t.expectEqual(3, try a.in_flight.getUntracked());
    try t.expectEqualStrings("manual", (try (try a.input()).getUntracked()).?.text.s);

    const winner = try a.dispatchLatest(try q("winner", null));
    try t.expectEqual(1, try a.in_flight.getUntracked());
    try running.abort();
    try queued.abort();
    try manual.resolve(try Text.init(t.allocator, "stale"));
    try t.expect(try a.pending());
    try h.settle();
    try t.expect(!try a.pending());
    try t.expectEqual(winner.id, try a.publishedId());
    try expectValue(a, "WINNER");

    _ = try a.dispatchLatest(try q("blocked", &never));
    const replacement = try a.beginLatest(try q("replace", null));
    try replacement.abort();
    try t.expect(!try a.pending());
    try h.settle();
    try t.expectEqual(winner.id, try a.publishedId());
    try t.expectEqual(1, try (try a.version()).getUntracked());
}

test "action clear drops an owned result once and publishes one coherent empty state" {
    const Plan = struct {
        text: Text,
        drops: *usize,
        pub fn deinit(plan: *@This()) void {
            plan.text.deinit();
            plan.drops.* += 1;
        }
        fn unused(_: g.Control, _: *const void) anyerror!@This() {
            return error.UnexpectedWork;
        }
    };
    const RouteAction = g.Action(void, Plan);
    const View = struct {
        route: RouteAction,
        runs: usize = 0,
        fn render(v: *@This()) !void {
            var guard = try (try v.route.value()).read();
            defer guard.deinit();
            try t.expectEqual(guard.value.* == null, try v.route.publishedId() == null);
            try t.expectEqual(v.runs, try (try v.route.version()).get());
            v.runs += 1;
        }
    };
    var drops: usize = 0;
    var h: Host = undefined;
    try h.init(1, .unlimited);
    defer h.deinit();
    const route = try RouteAction.new(h.root, &h.worker, Plan.unused);
    var view = View{ .route = route };
    _ = try g.ImmediateEffect.new(h.root, &view, View.render);
    try route.clear();
    try t.expectEqual(1, view.runs);
    const ticket = try route.beginLatest({});
    try ticket.resolve(.{ .text = try Text.init(t.allocator, "road"), .drops = &drops });
    try t.expectEqual(2, view.runs);
    try route.clear();
    try t.expectEqual(1, drops);
    try t.expectEqual(3, view.runs);
    try t.expect(try route.publishedId() == null);
    try t.expect((try (try route.value()).getUntracked()) == null);
    try route.clear();
    try t.expectEqual(3, view.runs);
    const next = try route.beginLatest({});
    try t.expectEqual(ticket.id + 1, next.id);
    try next.resolve(error.NoRoute);
    try route.clear();
    try t.expectEqual(5, view.runs);
    try t.expectEqual(4, try (try route.version()).getUntracked());
    route.deinit();
    try t.expectError(error.Disposed, route.clear());
    try t.expectEqual(1, drops);
}

test "action clear preserves pending work and cannot revive a superseded ticket" {
    var gate = Gate.init(false);
    var h: Host = undefined;
    try h.init(1, .unlimited);
    defer h.deinit();
    const a = try Search.new(h.root, &h.worker, shout);
    const first = try a.begin(try q("first", null));
    try first.resolve(try Text.init(t.allocator, "previous"));
    const stale = try a.begin(try q("stale", null));
    const next = try a.dispatchLatest(try q("new", &gate));
    try a.clear();
    try stale.resolve(try Text.init(t.allocator, "late"));
    try t.expect(try a.pending());
    try t.expectEqualStrings("new", (try (try a.input()).getUntracked()).?.text.s);
    try t.expect(try a.publishedId() == null);
    try expectValue(a, null);
    gate.store(true, .release);
    try h.settle();
    try t.expectEqual(next.id, try a.publishedId());
    try expectValue(a, "NEW");
    const retired = try a.dispatchLatest(try q("retire", null));
    try retired.abort();
    try a.clear();
    try h.settle();
    try t.expect(!try a.pending());
    try t.expect(try a.publishedId() == null);
    try expectValue(a, null);
    try t.expectEqual(4, try (try a.version()).getUntracked());
}

test "action clear preserves publication on borrow conflicts and commits before observer failure" {
    var h: Host = undefined;
    try h.init(1, .unlimited);
    defer h.deinit();
    const a = try Search.new(h.root, &h.worker, shout);
    const ticket = try a.begin(try q("query", null));
    try ticket.resolve(try Text.init(t.allocator, "answer"));
    _ = try g.ImmediateEffect.new(h.root, a, struct {
        fn observe(search: Search) !void {
            if (try search.publishedId() == null) return error.Cleared;
        }
    }.observe);
    {
        var value = try (try a.value()).readUntracked();
        defer value.deinit();
        try t.expectError(error.Borrowed, a.clear());
        try t.expectEqualStrings("answer", value.value.*.?.ok.s);
    }
    {
        var version = try (try a.version()).readUntracked();
        defer version.deinit();
        try t.expectError(error.Borrowed, a.clear());
        try t.expectEqual(1, version.value.*);
    }
    try t.expectEqual(ticket.id, try a.publishedId());
    try expectValue(a, "answer");
    try t.expectError(error.Cleared, a.clear());
    try expectValue(a, null);
    try t.expect(try a.publishedId() == null);
    try t.expectEqual(2, try (try a.version()).getUntracked());
    try a.clear();
}

test "action: closing its pane mid-request cancels, frees, and never calls back" {
    var h: Host = undefined;
    try h.init(4, .unlimited);
    defer h.deinit();
    const pane = try h.root.child();
    const a = try Search.new(pane, &h.worker, shout);
    var never = Gate.init(false);
    var seen: usize = 0;
    const Ctx = struct { a: Search, n: *usize };
    _ = try g.Effect.new(pane, Ctx{ .a = a, .n = &seen }, struct {
        fn f(c: Ctx) !void {
            var guard = try (try c.a.value()).read();
            guard.deinit();
            c.n.* += 1;
        }
    }.f);
    const ticket = try a.dispatch(try q("x", &never));
    try h.turn();
    try t.expectEqual(1, seen);
    pane.deinit();
    try h.settle();
    try t.expectEqual(1, seen);
    try ticket.abort();
    try t.expectError(error.Disposed, a.pending());
}

test "multi action: downloads finish independently and one can be canceled" {
    var h: Host = undefined;
    try h.init(2, .unlimited);
    defer h.deinit();
    const M = g.MultiAction(Q, Text);
    const m = try M.new(h.root, &h.worker, shout);
    var a = Gate.init(false);
    var b = Gate.init(false);
    const s1 = try m.dispatch(try q("north", &a));
    const s2 = try m.dispatch(try q("south", &b));
    const s3 = try m.dispatch(try q("east", null));
    try s1.cancel();
    for (0..5000) |_| {
        if (!try s3.pending.getUntracked()) break;
        try h.turn();
        h.ms(1);
    }
    try t.expect(try s2.pending.getUntracked());
    b.store(true, .release);
    try h.settle();
    try t.expect((try s1.value.getUntracked()) == null);
    var guard = try s2.value.readUntracked();
    defer guard.deinit();
    try t.expectEqualStrings("SOUTH", guard.value.*.?.ok.s);
    try t.expectEqual(3, try m.version.getUntracked());
    var history = try m.submissions.readUntracked();
    defer history.deinit();
    try t.expectEqual(3, history.value.slice().len);
}

test "aborting newest ticket never revives older result and duplicate completion drops payload" {
    var h: Host = undefined;
    try h.init(2, .unlimited);
    defer h.deinit();
    const a = try Search.new(h.root, &h.worker, shout);
    const old = try a.begin(try q("old", null));
    const newer = try a.begin(try q("new", null));
    try newer.abort();
    try t.expect(try a.pending());
    try old.resolve(try Text.init(t.allocator, "stale"));
    try newer.resolve(try Text.init(t.allocator, "aborted"));
    try expectValue(a, null);
    try t.expectEqual(0, try (try a.version()).getUntracked());
    try t.expect(!try a.pending());
}
const Num = struct { n: u32, gate: ?*Gate };
fn square(c: g.Control, in: *const Num) anyerror!u32 {
    if (in.gate) |gate| while (!gate.load(.acquire)) {
        try c.check();
        try c.io.sleep(.fromMilliseconds(1), .awake);
    };
    return in.n * in.n;
}
const Src = struct { sig: g.RwSignal(u32), gate: ?*Gate };
fn source(s: Src) !Num {
    return .{ .n = try s.sig.get(), .gate = s.gate };
}
const Derived = g.AsyncDerived(u32);
fn current(d: Derived) !?u32 {
    var guard = try d.read();
    defer guard.deinit();
    return if (guard.value.*) |v| v.ok else null;
}

test "async derived: changes during a load collapse, and suspense is per pane" {
    var h: Host = undefined;
    try h.init(4, .unlimited);
    defer h.deinit();
    const sig = try g.RwSignal(u32).new(h.root, 2);
    var gate = Gate.init(false);
    const d = try Derived.new(h.root, &h.worker, Src{ .sig = sig, .gate = &gate }, source, square);
    const quiet = try Derived.new(h.root, &h.worker, Src{ .sig = sig, .gate = null }, source, square);

    const View = struct { d: Derived, last: ?u32 = null, runs: usize = 0 };
    const show = struct {
        fn f(v: *View) !void {
            v.last = try current(v.d);
            v.runs += 1;
        }
    }.f;
    var views = [_]View{ .{ .d = d }, .{ .d = quiet }, .{ .d = d } };
    var panes: [3]g.Owner = undefined;
    var sus: [3]g.Suspense = undefined;
    for (&views, &panes, &sus) |*v, *p, *s| {
        p.* = try h.root.child();
        s.* = try g.Suspense.provide(p.*);
        _ = try g.Effect.new(p.*, v, show);
    }
    for (0..5000) |_| {
        if (views[1].last != null) break;
        try h.turn();
        h.ms(1);
    }
    try t.expect(try sus[0].pending());
    try t.expect(!try sus[1].pending());
    // Five edits while the first load is stuck.
    for (3..8) |n| {
        try sig.set(@intCast(n));
        try h.turn();
    }
    panes[2].deinit(); // a reader closes mid-load
    gate.store(true, .release);
    try h.settle();
    try t.expectEqual(49, views[0].last.?);
    try t.expectEqual(49, views[1].last.?);
    try t.expect(!try sus[0].pending());
    try t.expectEqual(3, views[0].runs);

    // The old value stays while a reload is pending, and suspense returns.
    gate.store(false, .release);
    try sig.set(9);
    try h.turn();
    try t.expect(try sus[0].pending());
    try t.expectEqual(49, (try current(d)).?);
    // An optimistic value beats the load already running.
    try d.set(1000);
    try t.expect(!try d.loading());
    try t.expect(!try sus[0].pending());
    gate.store(true, .release);
    try h.settle();
    try t.expectEqual(1000, (try current(d)).?);
    try t.expect(!try sus[0].pending());
}

const Trans = struct {
    h: *Host,
    owner: g.Owner,
    sig: g.RwSignal(u32),
    gate: *Gate,
    done: *usize,
    create: bool,
    fn action(c: Trans) !void {
        if (c.create) {
            for (0..2) |_| _ = try Derived.new(c.owner, &c.h.worker, Src{ .sig = c.sig, .gate = c.gate }, source, square);
        } else try c.sig.set(50);
    }
    fn finished(c: Trans) anyerror!void {
        c.done.* += 1;
    }
};

test "transition: waits for loads created inside, survives closing, misses reloads" {
    var h: Host = undefined;
    try h.init(4, .unlimited);
    defer h.deinit();
    const sig = try g.RwSignal(u32).new(h.root, 2);
    var gate = Gate.init(false);
    var done: usize = 0;
    var c = Trans{ .h = &h, .owner = h.root, .sig = sig, .gate = &gate, .done = &done, .create = true };
    try g.transition(h.root, c, Trans.action, Trans.finished);
    for (0..10) |_| {
        try h.turn();
        h.ms(1);
    }
    try t.expectEqual(0, done);
    gate.store(true, .release);
    try h.settle();
    try t.expectEqual(1, done);

    // The pane creating the loads closes. The transition still ends.
    gate.store(false, .release);
    const pane = try h.root.child();
    c.owner = pane;
    try g.transition(h.root, c, Trans.action, Trans.finished);
    pane.deinit();
    try h.settle();
    try t.expectEqual(2, done);
    // The transition's own pane closes. Its callback must not run.
    const other = try h.root.child();
    c.owner = other;
    try g.transition(other, c, Trans.action, Trans.finished);
    other.deinit();
    try h.settle();
    try t.expectEqual(2, done);

    // Writing a source starts reloads on a later turn, outside the transition.
    c.create = false;
    try g.transition(h.root, c, Trans.action, Trans.finished);
    try h.turn();
    try h.turn();
    try t.expectEqual(3, done);
    try t.expect(h.worker.count != 0);
    gate.store(true, .release);
    try h.settle();
}

test "stream preserves every sample through one coalesced wake and a terminal close" {
    const Reader = struct {
        stream: g.Stream(Text),
        count: usize = 0,
        runs: usize = 0,
        closed: bool = false,
        fn drain(self: *@This()) !void {
            self.runs += 1;
            while (try self.stream.next()) |sample| {
                var text = sample;
                defer text.deinit();
                try t.expectEqual(@as(u8, @intCast(self.count)), text.s[0]);
                self.count += 1;
            }
            self.closed = try self.stream.closed();
        }
    };
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    var r = Reader{ .stream = try .new(root) };
    _ = try g.RenderEffect.new(root, &r, Reader.drain);
    for (0..100) |i| try r.stream.send(try Text.init(t.allocator, &.{@intCast(i)}));
    try r.stream.close();
    try t.expectError(error.Closed, r.stream.send(try Text.init(t.allocator, "late")));
    try rt.executor.runUntilIdle();
    try t.expectEqual(100, r.count);
    try t.expect(r.closed);
    try t.expectEqual(2, r.runs);
}

fn allFailures(a: std.mem.Allocator) !void {
    // Pool refusal lets us exercise every allocation on the calling
    // thread, including job storage, without sharing FailingAllocator.
    var pool = std.Io.Threaded.init(t.allocator, .{ .concurrent_limit = .nothing });
    defer pool.deinit();
    var rt = g.Runtime.init(a);
    defer rt.deinit();
    var worker = g.Worker{
        .rt = &rt,
        .io = pool.io(),
        .gpa = a,
        .limit = 2,
        .host = &rt,
        .wake = struct {
            fn wake(_: *anyopaque) void {}
        }.wake,
    };
    defer worker.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();

    var input = Q{ .text = try Text.init(a, "tile") };
    const token = worker.submitScoped(root, Q, Text, input, {}, shout, struct {
        fn done(_: void, result: anyerror!Text) !void {
            try t.expectError(error.ConcurrencyUnavailable, result);
        }
    }.done) catch |err| {
        input.deinit();
        return err;
    };
    try rt.executor.runUntilIdle();
    token.cancel();

    const action = try Search.new(root, &worker, shout);
    _ = try action.dispatch(.{ .text = try Text.init(a, "hello") });
    const ticket = try action.begin(.{ .text = try Text.init(a, "manual") });
    try ticket.resolve(try Text.init(a, "result"));
    try action.clear();
    _ = try action.dispatchLatest(.{ .text = try Text.init(a, "replace") });
    const multi = try g.MultiAction(Q, Text).new(root, &worker, shout);
    _ = try multi.dispatch(.{ .text = try Text.init(a, "job") });
    const stream = try g.Stream(Text).new(root);
    try stream.send(try Text.init(a, "sample"));

    const C = struct {
        root: g.Owner,
        worker: *g.Worker,
        sig: g.RwSignal(u32),
        fn begin(c: @This()) !void {
            const d = try Derived.new(c.root, c.worker, Src{ .sig = c.sig, .gate = null }, source, square);
            _ = try g.RenderEffect.new(c.root, d, show);
        }
        fn show(d: Derived) !void {
            var r = try d.read();
            defer r.deinit();
        }
        fn done(_: @This()) void {}
    };
    _ = try g.Suspense.provide(root);
    const c = C{ .root = root, .worker = &worker, .sig = try .new(root, 1) };
    try g.transition(root, c, C.begin, C.done);
    try rt.executor.runUntilIdle();
    try c.sig.set(2);
    try rt.executor.runUntilIdle();
}

test "all async constructors, dispatch, owned clones, subscriptions, stream and transition unwind on OOM" {
    try t.checkAllAllocationFailures(t.allocator, allFailures, .{});
}

const Route = struct {
    const D = g.AsyncDerived(Text);
    revision: g.RwSignal(u8),
    gate: Gate = .init(false),
    started: std.atomic.Value(usize) = .init(0),
    route: D = undefined,

    const Input = struct {
        data: Text,
        gate: *Gate,
        started: *std.atomic.Value(usize),

        pub fn deinit(self: *@This()) void {
            self.data.deinit();
        }
    };

    fn sample(r: *Route) !Input {
        const rev = try r.revision.get();
        return .{ .data = try Text.init(t.allocator, &.{rev}), .gate = &r.gate, .started = &r.started };
    }
    fn load(c: g.Control, in: *const Input) anyerror!Text {
        _ = in.started.fetchAdd(1, .monotonic);
        while (!in.gate.load(.acquire)) {
            try c.check();
            try c.io.sleep(.fromMilliseconds(1), .awake);
        }
        return in.data.clone();
    }
    fn show(r: *Route) !void {
        var guard = try r.route.read();
        defer guard.deinit();
    }
    fn expect(r: *Route, rev: u8) !void {
        var guard = try r.route.read();
        defer guard.deinit();
        try t.expectEqual(rev, guard.value.*.?.ok.s[0]);
    }
};

fn awaitCompletion(h: *Host) !void {
    for (0..5000) |_| {
        if (h.worker.hasWork()) return;
        h.ms(1);
    }
    return error.Timeout;
}

test "A finishes before coalesced C, a failed C submission releases suspense and the next edit recovers" {
    for ([_]bool{ false, true }) |fail| {
        var jobs = t.FailingAllocator.init(t.allocator, .{});
        var route: Route = undefined;
        var h: Host = undefined;
        try h.init(2, .unlimited);
        defer h.deinit();
        // Only UI job storage uses the failing allocator. The load uses
        // its own thread-safe allocator for the output buffer.
        h.worker.gpa = jobs.allocator();
        route = .{ .revision = try .new(h.root, 'A') };
        const pane = try g.Suspense.provide(h.root);
        route.route = try Route.D.new(h.root, &h.worker, &route, Route.sample, Route.load);
        _ = try g.RenderEffect.new(h.root, &route, Route.show);
        try route.revision.set('B');
        try h.turn();
        try route.revision.set('C');
        try h.turn();
        try t.expectEqual(1, try pane.count());
        route.gate.store(true, .release);
        try awaitCompletion(&h);
        if (fail) jobs.fail_index = jobs.alloc_index;
        if (fail) try t.expectError(error.OutOfMemory, h.turn()) else try h.turn();
        jobs.fail_index = std.math.maxInt(usize);
        try route.expect('A');
        try t.expectEqual(!fail, try route.route.loading());
        try t.expectEqual(!fail, try pane.pending());
        try h.settle();
        try route.expect(if (fail) 'A' else 'C');
        try t.expectEqual(@as(usize, if (fail) 1 else 2), route.started.load(.monotonic));
        try t.expect(!try pane.pending());
        try route.revision.set('D');
        try h.settle();
        try route.expect('D');
        try t.expect(!try pane.pending());
    }
}

test "queued and late completions never touch recycled arena slots" {
    var gate = Gate.init(false);
    var h: Host = undefined;
    try h.init(2, .unlimited);
    defer h.deinit();
    for (0..60) |i| {
        const pane = try h.root.child();
        const a = try Search.new(pane, &h.worker, shout);
        const m = try g.MultiAction(Q, Text).new(pane, &h.worker, shout);
        const t1 = try a.dispatch(try q("cancel", &gate));
        _ = try a.dispatch(try q("latest", null));
        const sub = try m.dispatch(try q("tile", null));
        if (i % 3 == 0) try h.turn();
        if (i % 5 == 0) try t1.abort();
        pane.deinit();
        try t.expectError(error.Disposed, sub.cancel());
        try t1.resolve(try Text.init(t.allocator, "too late"));
    }
    try h.settle();
    try t.expectEqual(0, h.rt.stats.nodes);
    try t.expectEqual(1, h.rt.stats.owners);
}

test "owned async results transfer once even on guard conflict, observer failure and disposal" {
    var route: Route = undefined;
    var h: Host = undefined;
    try h.init(1, .unlimited);
    defer h.deinit();
    route = .{ .revision = try .new(h.root, 'A') };
    route.route = try Route.D.new(h.root, &h.worker, &route, Route.sample, Route.load);
    const show = struct {
        fn run(d: Route.D) !void {
            var value = try d.read();
            defer value.deinit();
            if (value.value.* != null) return error.Render;
        }
    }.run;
    _ = try g.ImmediateEffect.new(h.root, route.route, show);
    try t.expectError(error.Render, route.route.set(try Text.init(t.allocator, "B")));
    var held = try route.route.read();
    defer held.deinit();
    try t.expectError(error.Borrowed, route.route.set(try Text.init(t.allocator, "C")));
    route.route.deinit();
    try t.expectError(error.Disposed, route.route.set(try Text.init(t.allocator, "D")));
    try h.settle();
    try t.expectEqualStrings("B", held.value.*.?.ok.s);
}

test "closing a pane during immediate action publication cancels safely" {
    var gate = Gate.init(false);
    var h: Host = undefined;
    try h.init(2, .unlimited);
    defer h.deinit();
    const pane = try h.root.child();
    const action = try Search.new(pane, &h.worker, shout);
    const View = struct {
        owner: g.Owner,
        action: Search,
        fn render(v: @This()) !void {
            if (try v.action.pending()) v.owner.deinit();
        }
    };
    _ = try g.ImmediateEffect.new(h.root, View{ .owner = pane, .action = action }, View.render);
    const ticket = try action.dispatch(try q("hello", &gate));
    try t.expect(pane.isDisposed());
    try ticket.abort();
    try h.settle();
    try t.expectEqual(0, h.worker.count);
}

test "canceled loads preserve suspense without waking route readers, including queued replacement" {
    const View = struct {
        route: Derived,
        busy: g.Suspense,
        draws: usize = 0,
        last: ?u32 = null,
        spinning: bool = false,

        fn load(_: g.Control, n: *const Num) anyerror!u32 {
            if (n.n == 3 or n.n == 5) return error.Canceled;
            return n.n;
        }
        fn draw(view: *@This()) !void {
            view.draws += 1;
            view.last = try current(view.route);
        }
        fn spinner(view: *@This()) !void {
            view.spinning = try view.busy.pending();
        }
    };

    for ([_]bool{ false, true }) |queue_replacement| {
        var h: Host = undefined;
        try h.init(1, .unlimited);
        defer h.deinit();
        const pane = try h.root.child();
        const sig = try g.RwSignal(u32).new(h.root, 2);
        var view = View{
            .route = try Derived.new(h.root, &h.worker, Src{ .sig = sig, .gate = null }, source, View.load),
            .busy = try g.Suspense.provide(pane),
        };
        _ = try g.RenderEffect.new(pane, &view, View.draw);
        _ = try g.RenderEffect.new(pane, &view, View.spinner);
        try h.settle();
        const initial = view.draws;
        try t.expectEqual(2, view.last.?);
        try sig.set(3);
        try h.rt.executor.runUntilIdle();
        try t.expect(view.spinning);
        try t.expectEqual(1, try view.busy.count());
        if (queue_replacement) {
            // Keep 3 active on the UI side until 5 is queued, even if
            // the pool has already finished 3. Both loads cancel.
            try sig.set(5);
            try h.rt.executor.runUntilIdle();
            try awaitCompletion(&h);
            try h.turn();
            try t.expect(view.spinning);
            try t.expectEqual(1, try view.busy.count());
        }
        try h.settle();
        try t.expect(!view.spinning);
        try t.expect(!try view.route.loading());
        try t.expectEqual(initial, view.draws);
        try t.expectEqual(2, view.last.?);

        try sig.set(4);
        try h.rt.executor.runUntilIdle();
        try t.expect(try view.route.loading());
        try t.expectEqual(1, try view.busy.count());
        try t.expect(view.spinning);
        try h.settle();
        try t.expect(!view.spinning);
        try t.expectEqual(initial + 1, view.draws);
        try t.expectEqual(4, view.last.?);
    }
}

test "transition releases its own load while queued reload keeps suspense pending" {
    const C = struct {
        h: *Host,
        sig: g.RwSignal(u32),
        next_gate: Gate = .init(false),
        route: Derived = undefined,
        completions: usize = 0,

        fn sample(c: *@This()) !Num {
            const n = try c.sig.get();
            return .{ .n = n, .gate = if (n == 1) null else &c.next_gate };
        }
        fn start(c: *@This()) !void {
            c.route = try Derived.new(c.h.root, &c.h.worker, c, sample, square);
        }
        fn done(c: *@This()) void {
            c.completions += 1;
        }
        fn read(c: *@This()) !void {
            _ = try current(c.route);
        }
    };
    var c: C = undefined;
    var h: Host = undefined;
    try h.init(1, .unlimited);
    defer h.deinit();
    c = .{ .h = &h, .sig = try .new(h.root, 1) };
    const busy = try g.Suspense.provide(h.root);
    try g.transition(h.root, &c, C.start, C.done);
    _ = try g.RenderEffect.new(h.root, &c, C.read);
    try c.sig.set(2);
    try h.rt.executor.runUntilIdle();
    try t.expectEqual(0, c.completions);
    try awaitCompletion(&h);
    h.worker.pump();
    try h.rt.executor.runUntilIdle();
    try t.expectEqual(1, (try current(c.route)).?);
    try t.expect(try c.route.loading());
    try t.expectEqual(1, try busy.count());
    try t.expectEqual(1, c.completions);
    c.next_gate.store(true, .release);
    try h.settle();
    try t.expectEqual(4, (try current(c.route)).?);
    try t.expectEqual(1, c.completions);
    try t.expect(!try busy.pending());
}

test "MultiAction retires settled and pending submissions without stale handles or growth" {
    const M = g.MultiAction(Q, Text);
    const View = struct {
        jobs: M,
        renders: usize = 0,
        len: usize = 0,

        fn show(v: *@This()) !void {
            var history = try v.jobs.submissions.read();
            defer history.deinit();
            v.renders += 1;
            v.len = history.value.slice().len;
        }
    };
    var gate = Gate.init(false);
    var h: Host = undefined;
    try h.init(1, .unlimited);
    defer h.deinit();
    const jobs = try M.new(h.root, &h.worker, shout);
    var v = View{ .jobs = jobs };
    _ = try g.RenderEffect.new(h.root, &v, View.show);
    const first = try jobs.dispatch(try q("first", null));
    const second = try jobs.dispatch(try q("second", null));
    const third = try jobs.dispatch(try q("third", null));
    try h.settle();
    try t.expectEqual(3, v.len);
    var output = try second.value.readUntracked();
    defer output.deinit();
    try t.expect(try jobs.remove(second));
    try t.expectEqualStrings("SECOND", output.value.*.?.ok.s);
    output.deinit();
    try t.expectError(error.Disposed, second.cancel());
    try h.settle();
    try t.expectEqual(2, v.len);
    {
        var history = try jobs.submissions.readUntracked();
        defer history.deinit();
        const entries = history.value.slice();
        try t.expect(std.meta.eql(first, entries[0]));
        try t.expect(std.meta.eql(third, entries[1]));
        try t.expectError(error.Borrowed, jobs.clear());
        try t.expectError(error.Borrowed, jobs.remove(first));
    }
    const pending = try jobs.dispatch(try q("gated", &gate));
    const waiting = try jobs.dispatch(try q("waiting", &gate));
    try t.expect(!try jobs.remove(second));
    try t.expect(try jobs.remove(pending));
    try jobs.clear();
    try t.expectError(error.Disposed, waiting.pending.getUntracked());
    try h.settle();
    try t.expectEqual(3, try jobs.version.getUntracked());
    try t.expectEqual(0, v.len);
    const baseline = h.rt.stats;
    const renders = v.renders;
    try jobs.clear();
    try t.expect(!try jobs.remove(first));
    try h.settle();
    try t.expectEqual(renders, v.renders);
    for (0..10) |_| {
        for (0..24) |_| _ = try jobs.dispatch(try q("tile", null));
        try jobs.clear();
        try h.settle();
        try t.expectEqual(baseline.nodes, h.rt.stats.nodes);
        try t.expectEqual(baseline.owners, h.rt.stats.owners);
        try t.expectEqual(0, h.worker.count);
    }
}
