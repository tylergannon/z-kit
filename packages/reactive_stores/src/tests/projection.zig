//! Checks field access through optional, tagged or positional projections.
const std = @import("std");
const g = @import("reactive_graph");
const s = @import("../root.zig");
const t = std.testing;
const Trip = @import("../testing/trip.zig").Trip;
const Stops = @import("../testing/trip.zig").Stops;
const Mode = @import("../testing/trip.zig").Mode;
const visits = @import("../testing/trip.zig").visits;
const Watch = @import("../testing/trip.zig").Watch;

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
