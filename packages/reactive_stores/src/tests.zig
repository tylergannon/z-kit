const std = @import("std");
const g = @import("reactive_graph");
const s = @import("root.zig");
const t = std.testing;
const Stop = struct { id: u32, note: i32 = 0, coord: i32 = 12 };
const Stops = s.Vec(Stop, 8);
const Mode = union(enum) { walking, driving: struct { avoid_tolls: bool = false, height: u16 = 140 } };
const Trip = struct {
    stops: Stops = .{},
    mode: Mode = .walking,
    address: ?Stop = null,
    pub const store_options = .{ .stops = .{ .key = .id } };
};
test "projections" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const trip = try s.Store(Trip).new(owner, .{});
    const stops = trip.field(.stops);
    const note = stops.atKey(2).field(.note);
    try t.expectEqual(null, try note.tryGet());
    var list: Stops = .{};
    try list.append(.{ .id = 2 });
    try stops.set(list);
    try note.set(7);
    try t.expectEqual(7, (try stops.atIndex(0).get()).note);
    const erased = try note.erase(owner);
    try t.expectEqual(7, try erased.get());
    try t.expect(try trip.field(.mode).is(.walking));
    try t.expectError(error.Absent, trip.field(.mode).variantField(.driving, .avoid_tolls).set(true));
    try t.expectEqual(null, try trip.field(.address).unwrap().tryGet());
}
test "patch warm" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const trip = try s.Store(Trip).new(owner, .{});
    const stops = trip.field(.stops);
    var list: Stops = .{};
    try list.append(.{ .id = 2 });
    try stops.patch(list);
    const note = stops.atKey(2).field(.note);
    try t.expectEqual(0, try note.get());
    list.items()[0].note = 44;
    try trip.patch(.{ .stops = list, .address = .{ .id = 1 }, .mode = .{ .driving = .{} } });
    try t.expectEqual(44, try note.get());
}

fn visits(ids: []const u32) Stops {
    var list: Stops = .{};
    for (ids) |id| list.append(.{ .id = id, .note = @intCast(id) }) catch unreachable;
    return list;
}

const Watch = struct {
    field: s.Field(i32),
    runs: usize = 0,
    value: ?i32 = null,
    membership: ?s.Subfield(s.Store(Trip), .stops) = null,

    fn run(self: *Watch) anyerror!void {
        if (self.membership) |list| try list.trackMembership();
        self.value = try self.field.tryGet();
        self.runs += 1;
    }
};

fn exercise(a: std.mem.Allocator) !void {
    var rt = g.Runtime.init(a);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const trip = try s.Store(Trip).new(owner, .{ .stops = visits(&.{ 10, 20 }) });
    const list = trip.field(.stops);
    const visit = list.atKey(10);
    const note = visit.field(.note);
    var watchers = [_]Watch{
        .{ .field = try note.erase(owner) },
        .{ .field = try visit.field(.coord).erase(owner) },
        .{ .field = try list.atKey(20).field(.note).erase(owner) },
        .{ .field = try list.atIndex(0).field(.note).erase(owner) },
        .{ .field = try note.erase(owner), .membership = list },
        .{ .field = try list.atKey(30).field(.note).erase(owner) },
    };
    for (&watchers) |*w| _ = try g.RenderEffect.new(owner, w, Watch.run);
    try watchers[0].field.set(12);
    try rt.executor.runUntilIdle();
    try expectRuns(&watchers, &.{ 2, 1, 1, 2, 2, 1 });
    try visit.set(.{ .id = 10, .note = 12 });
    try rt.executor.runUntilIdle();
    try expectRuns(&watchers, &.{ 3, 2, 1, 3, 3, 1 });

    var incoming = visits(&.{ 20, 10, 30 });
    incoming.items()[1].note = 12;
    try trip.patch(.{ .stops = incoming });
    try rt.executor.runUntilIdle();
    try expectRuns(&watchers, &.{ 3, 2, 1, 4, 4, 2 });
    try t.expectEqual(20, watchers[3].value);
    try t.expectEqual(30, watchers[5].value);
    try note.set(17);
    try rt.executor.runUntilIdle();
    try t.expectEqual(17, (try list.atIndex(1).getUntracked()).note);
    try expectRuns(&watchers, &.{ 4, 2, 1, 4, 5, 2 });

    try trip.patch(.{ .stops = visits(&.{ 20, 30 }) });
    try rt.executor.runUntilIdle();
    try expectRuns(&watchers, &.{ 4, 2, 1, 5, 6, 2 });
    try t.expectEqual(null, watchers[4].value);
    try t.expectError(error.Absent, note.set(88));
    try t.expectEqual(20, (try list.atIndex(0).getUntracked()).note);
    try list.patch(visits(&.{ 20, 30, 10 }));
    try rt.executor.runUntilIdle();
    try expectRuns(&watchers, &.{ 5, 3, 1, 6, 7, 2 });
    try t.expectEqual(10, watchers[0].value);
    try list.patch(visits(&.{ 20, 30, 10 }));
    try t.expect(!rt.executor.hasWork());

    var writer = try list.write();
    defer writer.deinit();
    writer.untrack();
    try writer.value.insert(0, .{ .id = 40 });
    try writer.commit();
    try t.expect(!rt.executor.hasWork());
    try t.expectEqual(10, try note.getUntracked());
    try list.set(visits(&.{ 30, 20, 10 }));
    try rt.executor.runUntilIdle();
    try expectRuns(&watchers, &.{ 6, 4, 2, 7, 8, 3 });
}

fn expectRuns(watches: []const Watch, counts: []const usize) !void {
    for (watches, counts) |watch, count| try t.expectEqual(count, watch.runs);
}

test "keyed visits, position, membership, absent return, quiet removal, sibling isolation and OOM" {
    try t.checkAllAllocationFailures(t.allocator, exercise, .{});
}

fn sharedLifetimes(a: std.mem.Allocator) !void {
    var rt = g.Runtime.init(a);
    defer rt.deinit();
    const trip = try s.ArcStore(Trip).new(&rt, .{ .stops = visits(&.{ 3, 4 }) });
    const erased = blk: {
        defer trip.deinit();
        break :blk try trip.field(.stops).atKey(3).field(.note).eraseArc();
    };
    const copy = erased.clone();
    erased.deinit();
    defer copy.deinit();
    try copy.set(2);
    var reader = try copy.read();
    defer reader.deinit();
    try t.expectEqual(2, reader.value.*);
    try t.expectError(error.Borrowed, copy.set(1));

    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const standalone = try s.Store(i32).new(owner, 5);
    const editor = try standalone.erase(owner);
    try editor.set(7);
    var guard = try editor.write();
    defer guard.deinit();
    try t.expectError(error.Borrowed, standalone.get());
    standalone.deinit();
    _ = try s.Store(i32).new(owner, 9);
    try t.expectEqual(7, guard.value.*);
    try guard.commit();
    try t.expectError(error.Disposed, editor.get());
    owner.cleanup();
    try t.expectError(error.Disposed, editor.set(1));
}

test "arc erasure retains its model, arena erasure checks both lifetimes, guards pin on disposal" {
    try t.checkAllAllocationFailures(t.allocator, sharedLifetimes, .{});
}

test "warm OOM after parent swap preserves old slots and absent watchers through repair" {
    var failing = t.FailingAllocator.init(t.allocator, .{});
    var rt = g.Runtime.init(failing.allocator());
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const trip = try s.Store(Trip).new(owner, .{ .stops = visits(&.{ 10, 20 }) });
    const list = trip.field(.stops);
    const visit = list.atKey(10).field(.note);
    var active = Watch{ .field = try visit.erase(owner) };
    var waiting = Watch{ .field = try list.atKey(90).field(.note).erase(owner) };
    _ = try g.RenderEffect.new(owner, &active, Watch.run);
    _ = try g.RenderEffect.new(owner, &waiting, Watch.run);
    const replacement = visits(&.{ 20, 30, 40, 50, 60, 70, 80, 10 });
    var writer = try trip.write();
    writer.untrack();
    writer.value.stops = replacement;
    try writer.commit();
    failing.fail_index = failing.alloc_index;
    try t.expectError(error.OutOfMemory, visit.set(33));
    try t.expectEqual(20, (try trip.getUntracked()).stops.buffer[0].note);
    failing.fail_index = std.math.maxInt(usize);
    try visit.set(44);
    try rt.executor.runUntilIdle();
    try t.expectEqual(44, active.value);
    try t.expectEqual(1, waiting.runs);
    try trip.patch(.{ .stops = visits(&.{ 90, 20 }) });
    try rt.executor.runUntilIdle();
    try t.expectEqual(90, waiting.value);
    try t.expectEqual(2, active.runs);
}

test "a failed staged patch or duplicate leaves the old snapshot and subscriptions intact" {
    var step: usize = 0;
    while (true) : (step += 1) {
        var failing = t.FailingAllocator.init(t.allocator, .{});
        var rt = g.Runtime.init(failing.allocator());
        defer rt.deinit();
        const owner = try g.Owner.new(&rt);
        defer owner.deinit();
        const trip = try s.Store(Trip).new(owner, .{ .stops = visits(&.{ 10, 20 }) });
        const list = trip.field(.stops);
        var w = Watch{ .field = try list.atKey(10).field(.note).erase(owner) };
        _ = try g.RenderEffect.new(owner, &w, Watch.run);
        try t.expectError(error.DuplicateKey, trip.patch(.{ .stops = visits(&.{ 10, 10 }) }));
        var next = visits(&.{ 20, 30, 10 });
        next.items()[2].note = 111;
        failing.fail_index = failing.alloc_index + step;
        const result = trip.patch(.{ .stops = next });
        failing.fail_index = std.math.maxInt(usize);
        if (result) |_| {
            try rt.executor.runUntilIdle();
            try t.expectEqual(111, w.value);
            break;
        } else |err| try t.expectEqual(error.OutOfMemory, err);
        try t.expect(!rt.executor.hasWork());
        try t.expectEqual(2, try list.len());
        try t.expectEqual(10, try w.field.getUntracked());
        try w.field.set(99);
        try rt.executor.runUntilIdle();
        try t.expectEqual(99, w.value);
    }
    try t.expect(step >= 4);
}

test "publication order, no-op patch, and release before immediate reads" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const trip = try s.Store(Trip).new(owner, .{ .stops = visits(&.{ 1, 2 }) });
    const Log = struct {
        trip: s.Store(Trip),
        events: s.Vec(u8, 48) = .{},
        check: bool = false,

        fn record(self: *@This(), event: u8) !void {
            if (self.check) {
                const value = try self.trip.getUntracked();
                try t.expectEqual(2, value.stops.buffer[0].id);
                try t.expectEqual(42, value.stops.buffer[1].note);
            }
            try self.events.append(event);
        }
        fn root(self: *@This()) anyerror!void {
            _ = try self.trip.get();
            try self.record('R');
        }
        fn list(self: *@This()) anyerror!void {
            _ = try self.trip.field(.stops).len();
            try self.record('L');
        }
        fn note(self: *@This()) anyerror!void {
            _ = try self.trip.field(.stops).atKey(1).field(.note).get();
            try self.record('N');
        }
    };
    var log = Log{ .trip = trip };
    _ = try g.ImmediateEffect.new(owner, &log, Log.root);
    _ = try g.ImmediateEffect.new(owner, &log, Log.list);
    _ = try g.ImmediateEffect.new(owner, &log, Log.note);
    log.events.len = 0;
    log.check = true;
    var incoming = visits(&.{ 2, 1 });
    incoming.items()[1].note = 42;
    try trip.patch(.{ .stops = incoming });
    try t.expectEqualStrings("LRRLNN", log.events.slice());
    log.events.len = 0;
    try trip.patch(.{ .stops = incoming });
    try t.expectEqual(0, log.events.len);
    // The inner writer publishes ancestors and the collection's children,
    // then its direct trigger. Explicit keyed notification follows refresh.
    try trip.field(.stops).set(incoming);
    try t.expectEqualStrings("RLLNLNL", log.events.slice());
}

test "custom policy checks inequality, skipped ordinal and nested cold and warm patches" {
    const Plan = struct {
        local: i32 = 5,
        title: i32 = 6,
        days: s.Vec(Day, 3) = .{},
        const Day = struct {
            id: u8,
            trip: Trip,
        };
        pub const store_options = .{
            .local = .{ .skip = true },
            .title = .{ .patch = normalize },
            .days = .{ .key = .id },
        };
        fn normalize(old: *i32, new: i32) void {
            old.* = @max(6, new);
        }
    };
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    var initial: Plan = .{};
    try initial.days.append(.{ .id = 7, .trip = .{ .stops = visits(&.{ 2, 3 }) } });
    try initial.days.append(.{ .id = 8, .trip = .{ .stops = visits(&.{ 2, 3 }) } });
    const store = try s.Store(Plan).new(owner, initial);
    var next = initial;
    next.local = 100;
    next.days.items()[0].trip.stops = visits(&.{ 3, 2 });
    next.days.items()[0].trip.stops.items()[1].note = 7;
    try store.patch(next);
    const days = store.field(.days);
    const note = days.atKey(7).field(.trip).field(.stops).atKey(2).field(.note);
    try t.expectEqual(7, try note.get());
    try t.expectEqual(5, (try store.get()).local);
    var title = Watch{ .field = try store.field(.title).erase(owner) };
    var row = Watch{ .field = try note.erase(owner) };
    _ = try g.RenderEffect.new(owner, &title, Watch.run);
    _ = try g.RenderEffect.new(owner, &row, Watch.run);
    next.title = 1;
    std.mem.swap(Plan.Day, &next.days.items()[0], &next.days.items()[1]);
    next.days.items()[1].trip.stops = visits(&.{ 2, 3 });
    try store.patch(next);
    try rt.executor.runUntilIdle();
    try t.expectEqual(2, title.runs);
    try t.expectEqual(6, title.value);
    try t.expectEqual(2, row.runs);
    try t.expectEqual(2, row.value);
    next.title = 6;
    try store.patch(next);
    try t.expect(!rt.executor.hasWork());
}

test "optional and union projections refuse stale writes, track payload fields separately, and recover" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const trip = try s.Store(Trip).new(owner, .{ .mode = .{ .driving = .{} }, .address = .{ .id = 1 } });
    const mode = trip.field(.mode);
    const tolls = mode.variantField(.driving, .avoid_tolls);
    const address = trip.field(.address).unwrap().field(.note);
    const Probe = struct {
        tolls: s.Field(bool),
        note: s.Field(i32),
        runs: usize = 0,
        fn read(self: *@This()) anyerror!void {
            _ = try self.tolls.tryGet();
            _ = try self.note.tryGet();
            self.runs += 1;
        }
    };
    var probe = Probe{ .tolls = try tolls.erase(owner), .note = try address.erase(owner) };
    _ = try g.RenderEffect.new(owner, &probe, Probe.read);
    try trip.patch(.{ .mode = .{ .driving = .{ .height = 180 } }, .address = .{ .id = 4 } });
    try t.expect(!rt.executor.hasWork());
    try trip.patch(.{ .mode = .walking, .address = null });
    try rt.executor.runUntilIdle();
    try t.expectEqual(2, probe.runs);
    try t.expectError(error.Absent, probe.tolls.set(true));
    try t.expectError(error.Absent, probe.note.patch(44));
    try t.expect(!rt.executor.hasWork());
    try trip.patch(.{ .mode = .{ .driving = .{ .avoid_tolls = true } }, .address = .{ .id = 5, .note = 3 } });
    try rt.executor.runUntilIdle();
    try t.expectEqual(3, probe.runs);
    try t.expect(try tolls.getUntracked());
    try t.expectEqual(3, try address.getUntracked());
}

test "direct refresh failure after untracked mutation is repairable" {
    var failing = t.FailingAllocator.init(t.allocator, .{});
    var rt = g.Runtime.init(failing.allocator());
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const trip = try s.Store(Trip).new(owner, .{ .stops = visits(&.{ 10, 20 }) });
    const list = trip.field(.stops);
    var w = Watch{ .field = try list.atKey(10).field(.note).erase(owner) };
    _ = try g.RenderEffect.new(owner, &w, Watch.run);
    var writer = try list.write();
    writer.untrack();
    writer.value.* = visits(&.{ 20, 30, 40, 50, 60, 70, 80, 10 });
    failing.fail_index = failing.alloc_index;
    try t.expectError(error.OutOfMemory, writer.commit());
    try t.expectError(error.OutOfMemory, w.field.set(31));
    try t.expect(!rt.executor.hasWork());
    failing.fail_index = std.math.maxInt(usize);
    try w.field.set(55);
    try rt.executor.runUntilIdle();
    try t.expectEqual(55, w.value);
    try t.expectEqual(20, (try list.atIndex(0).getUntracked()).note);
}

test "reentrant immediate callback replaces enclosing optional before direct keyed refresh" {
    const Model = struct { trip: ?Trip };
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const model = try s.Store(Model).new(owner, .{ .trip = .{} });
    const Reenter = struct {
        model: s.Store(Model),
        clear: bool = false,
        fn observe(self: *@This()) anyerror!void {
            _ = try self.model.get();
            if (self.clear) {
                self.clear = false;
                try self.model.field(.trip).set(null);
            }
        }
    };
    var ctx = Reenter{ .model = model };
    _ = try g.ImmediateEffect.new(owner, &ctx, Reenter.observe);
    const list = model.field(.trip).unwrap().field(.stops);
    ctx.clear = true;
    try list.set(visits(&.{ 1, 2 }));
    try t.expectEqual(null, try list.tryGet());
    try model.set(.{ .trip = .{} });
    ctx.clear = true;
    try list.patch(visits(&.{ 2, 3 }));
    try t.expectEqual(null, try list.tryGet());
}

test "positional Vec, arrays, text content and float bit equality" {
    const Model = struct { points: s.Vec(i32, 4), pair: [2]i32, text: []const u8, x: f32 };
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    var m = Model{ .points = .{}, .pair = .{ 1, 2 }, .text = "abc", .x = std.math.nan(f32) };
    try m.points.append(1);
    const model = try s.Store(Model).new(owner, m);
    const Probe = struct {
        model: s.Store(Model),
        runs: usize = 0,
        fn read(self: *@This()) anyerror!void {
            _ = try self.model.get();
            self.runs += 1;
        }
    };
    var probe = Probe{ .model = model };
    _ = try g.RenderEffect.new(owner, &probe, Probe.read);
    var buffer = "abc".*;
    m.text = &buffer;
    try model.patch(m);
    try t.expect(!rt.executor.hasWork());
    m.x = 0.0;
    try model.patch(m);
    try rt.executor.runUntilIdle();
    m.x = -0.0;
    try model.patch(m);
    try rt.executor.runUntilIdle();
    try t.expectEqual(3, probe.runs);
    m.pair[1] = 4;
    try m.points.append(8);
    try model.patch(m);
    try t.expectEqual(4, try model.field(.pair).atIndex(1).get());
    try t.expectEqual(8, try model.field(.points).atIndex(1).get());
    _ = try m.points.orderedRemove(0);
    try model.patch(m);
    try t.expectError(error.Absent, model.field(.points).atIndex(1).set(8));
}

test "erased keyed collection preserves reconciliation and positional lookup" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const trip = try s.ArcStore(Trip).new(&rt, .{ .stops = visits(&.{ 2, 3 }) });
    defer trip.deinit();
    const list = trip.field(.stops);
    var w = Watch{ .field = try list.atKey(2).field(.note).erase(owner) };
    _ = try g.RenderEffect.new(owner, &w, Watch.run);
    const erased = try list.erase(owner);
    try t.expect(!rt.executor.hasWork());
    try erased.patch(visits(&.{ 3, 2 }));
    try t.expect(!rt.executor.hasWork());
    try erased.atIndex(1).field(.note).set(8);
    try rt.executor.runUntilIdle();
    try t.expectEqual(8, w.value);
}

test "attached editors follow moves but refuse a restored incarnation even without an intervening read" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const trip = try s.Store(Trip).new(owner, .{ .stops = visits(&.{ 1, 2 }) });
    const list = trip.field(.stops);
    const row = list.atKey(2);
    const editor = try (try row.attached()).field(.note).erase(owner);
    try trip.patch(.{ .stops = visits(&.{ 2, 1 }) });
    try editor.set(12);
    try t.expectEqual(12, (try list.getUntracked()).buffer[0].note);
    try trip.patch(.{ .stops = visits(&.{1}) });
    try trip.patch(.{ .stops = visits(&.{ 1, 2 }) });
    try t.expectError(error.Absent, editor.set(13));
    try t.expectEqual(2, (try row.getUntracked()).note);
    const current = try row.attached();
    try current.field(.note).set(14);
    var writer = try list.write();
    writer.untrack();
    _ = try writer.value.orderedRemove(1);
    try writer.commit();
    try t.expectError(error.Absent, row.attached());
    try list.set(visits(&.{ 2, 1 }));
    try t.expectError(error.Absent, current.get());
    try t.expectError(error.Absent, editor.get());
    try t.expectEqual(2, (try row.get()).note);
}

test "mode tag does not subscribe to payload edits" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const mode = try s.Store(Mode).new(owner, .{ .driving = .{} });
    _ = try g.RenderEffect.new(owner, mode, struct {
        fn run(m: s.Store(Mode)) anyerror!void {
            _ = try m.is(.driving);
        }
    }.run);
    try mode.variantField(.driving, .avoid_tolls).set(true);
    try t.expect(!rt.executor.hasWork());
    try mode.patch(.walking);
    try t.expect(rt.executor.hasWork());
}

test "an immediate observer can fail or dispose the model during publication" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const trip = try s.Store(Trip).new(owner, .{ .stops = visits(&.{ 1, 2 }) });
    const Probe = struct {
        trip: s.Store(Trip),
        armed: bool = false,
        renders: usize = 0,

        fn fail(self: *@This()) anyerror!void {
            _ = try self.trip.get();
            if (self.armed) return error.Failed;
        }
        fn count(self: *@This()) anyerror!void {
            _ = try self.trip.field(.stops).atKey(1).field(.note).get();
            self.renders += 1;
        }
        fn dispose(self: *@This()) anyerror!void {
            _ = try self.trip.field(.stops).len();
            if (self.armed) self.trip.deinit();
        }
    };
    var probe = Probe{ .trip = trip };
    const failing = try g.ImmediateEffect.new(owner, &probe, Probe.fail);
    const count = try g.RenderEffect.new(owner, &probe, Probe.count);
    probe.armed = true;
    try t.expectError(error.Failed, trip.field(.stops).atKey(1).field(.note).set(9));
    try rt.executor.runUntilIdle();
    try t.expectEqual(2, probe.renders);
    failing.deinit();
    count.deinit();
    probe.armed = false;
    _ = try g.ImmediateEffect.new(owner, &probe, Probe.dispose);
    probe.armed = true;
    try t.expectError(error.Disposed, trip.field(.stops).patch(visits(&.{ 2, 1 })));
    try t.expectError(error.Disposed, trip.get());
}

test "optional and tagged ancestors retire attached editors" {
    const Model = union(enum) { open: Trip, closed };
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const initial = Model{ .open = .{ .stops = visits(&.{ 1, 2 }) } };
    const model = try s.Store(?Model).new(owner, initial);
    const row = model.unwrap().variantField(.open, .stops).atKey(1);
    const first = try row.attached();
    try model.patch(.closed);
    try model.patch(initial);
    try t.expectError(error.Absent, first.get());
    const second = try row.attached();
    try model.set(null);
    try model.set(initial);
    try t.expectError(error.Absent, second.get());
    try t.expectEqual(1, (try row.get()).note);
}

const Journey = struct {
    id: u32,
    stops: Stops,
    local: u32 = 0,
    pub const store_options = .{ .stops = .{ .key = .id }, .local = .{ .skip = true } };
};
const Journeys = struct {
    trips: s.Vec(Journey, 4) = .{},
    pub const store_options = .{ .trips = .{ .key = .id } };
};

test "optional insertion and variant switch reject duplicate nested keys before publication" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const trip = try s.Store(?Trip).new(owner, null);
    const bad = Trip{ .stops = visits(&.{ 10, 20, 20 }) };
    try t.expectError(error.DuplicateKey, trip.patch(bad));
    try t.expectEqual(null, try trip.getUntracked());
    const Page = union(enum) { closed, open: Trip };
    const page = try s.Store(Page).new(owner, .closed);
    try t.expectError(error.DuplicateKey, page.patch(.{ .open = bad }));
    try t.expect(try page.is(.closed));
}

test "wholesale rows validate nested keys without warming the collection or applying skipped fields" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const model = try s.Store(Journeys).new(owner, .{});
    const positional = try s.Store(s.Vec(Journey, 4)).new(owner, .{});
    var next: Journeys = .{};
    try next.trips.append(.{ .id = 1, .stops = visits(&.{ 10, 20, 20 }) });
    try t.expectError(error.DuplicateKey, model.patch(next));
    try t.expectError(error.DuplicateKey, positional.patch(next.trips));
    try t.expectEqual(0, try model.field(.trips).len());
    try t.expectEqual(0, try positional.len());
    next.trips.items()[0].stops = visits(&.{ 10, 20 });
    try model.patch(next);
    next.trips.items()[0].local = 8;
    try model.patch(next);
    try t.expectEqual(8, (try model.getUntracked()).trips.buffer[0].local);
    next.trips.items()[0].stops = visits(&.{ 20, 20 });
    try t.expectError(error.DuplicateKey, model.patch(next));
    try t.expectEqual(10, (try model.getUntracked()).trips.buffer[0].stops.buffer[0].id);
}

test "attached nested key refuses a different trip at the same position" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    var initial: Journeys = .{};
    try initial.trips.append(.{ .id = 1, .stops = visits(&.{20}) });
    try initial.trips.append(.{ .id = 2, .stops = visits(&.{20}) });
    const model = try s.Store(Journeys).new(owner, initial);
    const list = model.field(.trips);
    const first = list.atIndex(0).field(.stops).atKey(20);
    const editor = try (try first.attached()).field(.note).erase(owner);
    const same = try first.attached();
    const other = try list.atIndex(1).field(.stops).atKey(20).attached();
    const stable = try list.atKey(1).field(.stops).atKey(20).attached();
    try editor.set(11);
    try other.field(.note).set(22);
    try t.expectEqual(11, (try same.getUntracked()).note);
    var reversed = try list.getUntracked();
    std.mem.swap(Journey, &reversed.items()[0], &reversed.items()[1]);
    try list.patch(reversed);
    try t.expectError(error.Absent, editor.set(99));
    try t.expectEqual(null, try editor.tryGet());
    try t.expectError(error.Absent, other.get());
    try t.expectEqual(22, (try first.getUntracked()).note);
    try stable.field(.note).set(33);
    try t.expectEqual(33, (try list.atKey(1).getUntracked()).stops.buffer[0].note);
}

fn wholesaleOom(a: std.mem.Allocator) !void {
    var rt = g.Runtime.init(a);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const model = try s.Store(?Journeys).new(owner, null);
    _ = try g.RenderEffect.new(owner, model, struct {
        fn run(m: s.Store(?Journeys)) anyerror!void {
            _ = try m.get();
        }
    }.run);
    var incoming: Journeys = .{};
    try incoming.trips.append(.{ .id = 1, .stops = visits(&.{ 1, 2, 3 }) });
    try incoming.trips.append(.{ .id = 2, .stops = visits(&.{ 1, 2, 3, 4, 5, 6, 7, 8 }) });
    model.patch(incoming) catch |err| {
        try t.expectEqual(null, try model.getUntracked());
        try t.expect(!rt.executor.hasWork());
        return err;
    };
    try t.expect(rt.executor.hasWork());
    try rt.executor.runUntilIdle();
    try t.expectEqual(8, (try model.getUntracked()).?.trips.buffer[1].stops.len);
}

test "allocation failures in nested key validation leave the model and subscribers untouched" {
    try t.checkAllAllocationFailures(t.allocator, wholesaleOom, .{});
}

test "unobserved reads allocate no triggers and an observer can subscribe later" {
    var failing = t.FailingAllocator.init(t.allocator, .{});
    var rt = g.Runtime.init(failing.allocator());
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const trip = try s.Store(Trip).new(owner, .{ .stops = visits(&.{1}) });
    const stops = trip.field(.stops);
    const note = stops.atKey(1).field(.note);
    const missing = stops.atKey(2).field(.note);
    // Warm path storage and slots independently of graph subscriptions.
    try t.expectEqual(1, try note.getUntracked());
    try t.expectError(error.Absent, missing.getUntracked());
    const nodes = rt.stats.nodes;
    failing.fail_index = failing.alloc_index;
    try t.expectEqual(1, try note.get());
    try t.expectEqual(null, try missing.tryGet());
    try stops.trackMembership();
    try t.expectEqual(1, (try stops.atIndex(0).get()).id);
    try t.expectEqual(nodes, rt.stats.nodes);
    failing.fail_index = std.math.maxInt(usize);

    var watcher = Watch{ .field = try missing.erase(owner) };
    _ = try g.RenderEffect.new(owner, &watcher, Watch.run);
    try t.expectEqual(null, watcher.value);
    try stops.patch(visits(&.{ 1, 2 }));
    try rt.executor.runUntilIdle();
    try t.expectEqual(2, watcher.value);
    try t.expectEqual(2, watcher.runs);
}

test "a deferred guard reports an immediate observer error once" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const value = try s.Store(u8).new(owner, 0);
    _ = try g.ImmediateEffect.new(owner, value, struct {
        fn observe(v: s.Store(u8)) anyerror!void {
            if (try v.get() != 0) return error.ObserverFailed;
        }
    }.observe);
    {
        var guard = try value.write();
        defer guard.deinit();
        guard.value.* = 1;
    }
    try t.expectError(error.ObserverFailed, rt.checkImmediate());
    try rt.checkImmediate();
    try t.expectEqual(1, try value.getUntracked());
}

test "an inspector detects a retired erased editor after coalesced restoration without tracking note edits" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const editor_owner = try owner.child();
    const trip = try s.Store(Trip).new(owner, .{ .stops = visits(&.{ 1, 2 }) });
    const list = trip.field(.stops);
    const row = list.atKey(2);
    const note = try (try row.attached()).field(.note).erase(editor_owner);
    const Inspector = struct {
        stops: @TypeOf(list),
        editor: s.Field(i32),
        runs: usize = 0,
        reusable: bool = false,

        fn render(self: *@This()) anyerror!void {
            try self.stops.trackMembership();
            try t.expect(try self.stops.atKey(2).isPresentUntracked());
            self.reusable = try self.editor.isPresentUntracked();
            self.runs += 1;
        }
    };
    var inspector = Inspector{ .stops = list, .editor = note };
    _ = try g.RenderEffect.new(owner, &inspector, Inspector.render);
    try t.expect(inspector.reusable);
    try note.set(11);
    try t.expect(!rt.executor.hasWork());
    try list.patch(visits(&.{ 2, 1 }));
    try rt.executor.runUntilIdle();
    try t.expect(inspector.reusable);

    try list.patch(visits(&.{1}));
    try list.patch(visits(&.{ 1, 2 }));
    try rt.executor.runUntilIdle();
    try t.expectEqual(3, inspector.runs);
    try t.expect(!inspector.reusable);
    try t.expectError(error.Absent, note.set(99));
    const rebound = try (try row.attached()).field(.note).erase(editor_owner);
    try t.expect(try rebound.isPresentUntracked());
    try rebound.set(42);
    try t.expectEqual(42, (try row.getUntracked()).note);
    try t.expect(!rt.executor.hasWork());
    editor_owner.deinit();
    try t.expectError(error.Disposed, rebound.isPresentUntracked());
}

test "untracked presence distinguishes null, absence, allocation failure and borrow conflict" {
    var failing = t.FailingAllocator.init(t.allocator, .{});
    var rt = g.Runtime.init(failing.allocator());
    defer rt.deinit();
    const trip = try s.ArcStore(Trip).new(&rt, .{});
    defer trip.deinit();
    const address = try trip.field(.address).eraseArc();
    defer address.deinit();
    failing.fail_index = failing.alloc_index;
    try t.expectError(error.OutOfMemory, address.isPresentUntracked());
    failing.fail_index = std.math.maxInt(usize);
    try t.expect(try address.isPresentUntracked());
    try t.expect(!try address.unwrap().isPresentUntracked());
    var writer = try trip.write();
    defer writer.deinit();
    try t.expectError(error.Borrowed, address.isPresentUntracked());
    writer.value.address = .{ .id = 1 };
    try writer.commit();
    try t.expect(try address.unwrap().isPresentUntracked());
    try t.expectEqual(0, rt.stats.guards);
}
