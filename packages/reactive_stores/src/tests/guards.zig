//! Checks borrow lifetimes across disposal or deferred errors.
const std = @import("std");
const g = @import("reactive_graph");
const s = @import("../root.zig");
const t = std.testing;
const Trip = @import("../testing/trip.zig").Trip;
const visits = @import("../testing/trip.zig").visits;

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
