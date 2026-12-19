const std = @import("std");
const Task = @import("domain.zig").Task;
const Store = @import("proxy.zig").Store(Task);
const Proxy = @import("proxy.zig").Proxy(Task);
const testing = std.testing;

test "a proxy retained by value observes intervening updates" {
    var host: Store = .{ .id = 1, .value = .{} };
    const saved: Proxy = host.proxy();
    try host.proxy().set(&host, "priority", 5);
    try saved.set(&host, "done", true);
    try testing.expectEqual(Task{ .done = true, .priority = 5 }, try saved.read(&host));
    try testing.expectEqual(2, host.revision);
}

test "a saved proxy refuses a different host or a reused slot" {
    var host: Store = .{ .id = 1, .value = .{} };
    var other: Store = .{ .id = 2, .value = .{} };
    const saved = host.proxy();
    try testing.expectError(error.Stale, saved.set(&other, "done", true));
    host.replace(.{ .priority = 4 });
    try testing.expectError(error.Stale, saved.read(&host));
    try testing.expectError(error.Stale, saved.set(&host, "done", true));
    try testing.expectError(error.Stale, saved.edit(&host, Task.finish));
    try testing.expectEqual(Task{ .priority = 4 }, host.value);
    try testing.expectEqual(1, host.revision);
    try testing.expectEqual(0, other.revision);
}

test "an ordinary mutator on a draft publishes once, skips no-ops and rolls back errors" {
    var host: Store = .{ .id = 1, .value = .{ .priority = 3 } };
    const task = host.proxy();
    try testing.expectError(error.Rejected, task.edit(&host, Task.failAfterWrite));
    try testing.expectEqual(Task{ .priority = 3 }, host.value);
    try testing.expectEqual(0, host.revision);
    try task.edit(&host, Task.finish);
    try testing.expectEqual(Task{ .done = true }, host.value);
    try testing.expectEqual(1, host.revision);
    try task.edit(&host, Task.finish);
    try testing.expectEqual(1, host.revision);
}

test "counterexample: an ordinary pointer can outlive a change notification" {
    var host: Store = .{ .id = 1, .value = .{} };
    // Deliberately bypass the proxy. Keep the host alive and in place.
    const saved = &host.value;
    try host.proxy().set(&host, "priority", 5);
    const observed = host.revision;
    try saved.finish();
    try testing.expect(host.value.done);
    try testing.expectEqual(observed, host.revision);
}
