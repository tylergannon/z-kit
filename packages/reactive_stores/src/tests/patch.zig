//! Checks transactional publication of store patches.
const std = @import("std");
const g = @import("reactive_graph");
const s = @import("../root.zig");
const t = std.testing;
const Trip = @import("../testing/trip.zig").Trip;
const Stops = @import("../testing/trip.zig").Stops;
const Journey = @import("../testing/trip.zig").Journey;
const Journeys = @import("../testing/trip.zig").Journeys;
const visits = @import("../testing/trip.zig").visits;
const Watch = @import("../testing/trip.zig").Watch;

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
