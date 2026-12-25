//! Checks keyed lookup across reordering, refresh or repair.
const std = @import("std");
const g = @import("reactive_graph");
const s = @import("../root.zig");
const t = std.testing;
const Trip = @import("../testing/trip.zig").Trip;
const visits = @import("../testing/trip.zig").visits;
const Watch = @import("../testing/trip.zig").Watch;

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
