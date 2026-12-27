//! Checks asynchronous recomputation across suspense transitions.
const std = @import("std");
const g = @import("../root.zig");
const t = std.testing;
const Host = @import("../testing/worker_host.zig").Host;
const Gate = @import("../testing/worker_host.zig").Gate;
const Text = @import("../testing/payload.zig").Text;
const Src = @import("../testing/payload.zig").Src;
const Num = @import("../testing/payload.zig").Num;
const square = @import("../testing/payload.zig").square;
const source = @import("../testing/payload.zig").source;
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
