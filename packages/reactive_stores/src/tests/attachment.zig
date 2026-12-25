//! Checks when an editor follows a row or loses its incarnation.
const std = @import("std");
const g = @import("reactive_graph");
const s = @import("../root.zig");
const t = std.testing;
const Trip = @import("../testing/trip.zig").Trip;
const Journey = @import("../testing/trip.zig").Journey;
const Journeys = @import("../testing/trip.zig").Journeys;
const visits = @import("../testing/trip.zig").visits;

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
