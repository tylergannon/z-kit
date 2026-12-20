const std = @import("std");
const t = std.testing;
const d = @import("domain");
const Store = @import("host").Store;

const Counter = struct {
    changes: usize = 0,

    fn read(_: *anyopaque, _: d.Key) void {}

    fn change(user: *anyopaque, _: d.Key) void {
        const self: *Counter = @ptrCast(@alignCast(user));
        self.changes += 1;
    }
};

test "Enter beats an earlier autosave even when the original title was restored" {
    var store = try Store.init(t.allocator, 1);
    defer store.deinit();
    try store.run(0, .{ .edit = "Buy milk" });
    var counter: Counter = .{};
    store.observer = .{ .user = &counter, .onRead = Counter.read, .onChange = Counter.change };

    var timer = try store.post(0, "Buy mil");
    defer timer.deinit();
    try store.run(0, .{ .edit = "Buy milk" });
    try t.expectEqual(0, counter.changes);

    timer.deliver(&store) catch |err| if (err != error.Expired) return err;
    if (counter.changes != 0) std.debug.print("late notifications: {d}\n", .{counter.changes});
    try t.expectEqualStrings("Buy milk", store.rows[0].title);
    try t.expectEqual(0, counter.changes);
}

test "a pending autosave still applies if the user pauses" {
    var store = try Store.init(t.allocator, 1);
    defer store.deinit();
    try store.run(0, .{ .edit = "Buy milk" });
    var counter: Counter = .{};
    store.observer = .{ .user = &counter, .onRead = Counter.read, .onChange = Counter.change };

    var timer = try store.post(0, "Buy mil");
    defer timer.deinit();
    try timer.deliver(&store);
    try t.expectEqualStrings("Buy mil", store.rows[0].title);
    try t.expectEqual(1, counter.changes);
}
