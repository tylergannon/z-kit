//! Checks which action tickets may publish results.
const std = @import("std");
const g = @import("../root.zig");
const t = std.testing;
const Host = @import("../testing/worker_host.zig").Host;
const Gate = @import("../testing/worker_host.zig").Gate;
const Text = @import("../testing/payload.zig").Text;
const Q = @import("../testing/payload.zig").Q;
const q = @import("../testing/payload.zig").q;
const shout = @import("../testing/payload.zig").shout;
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
