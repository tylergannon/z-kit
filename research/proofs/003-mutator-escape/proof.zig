//! Research only. The lifetime of a draft is a different question from
//! whether a later write can still reach live state.
const std = @import("std");
const testing = std.testing;

const Task = struct {
    flags: struct { done: bool = false } = .{},
};

var retained: ?*Task = null;
var interior: ?*bool = null;

fn completeNow(task: *Task) void {
    task.flags.done = true;
}

fn completeAndRetain(task: *Task) void {
    completeNow(task);
    retained = task;
}

fn keepField(task: *Task) void {
    completeNow(task);
    interior = &task.flags.done;
}

test "identical pointer signatures permit a retained alias" {
    const draft = try testing.allocator.create(Task);
    defer testing.allocator.destroy(draft);
    defer retained = null;
    defer interior = null;

    const Helper = *const fn (*Task) void;
    const helpers = [_]Helper{ completeNow, completeAndRetain, keepField };
    for (helpers, 0..) |helper, i| {
        draft.* = .{};
        retained = null;
        interior = null;
        helper(draft);
        const committed = draft.*;
        try testing.expect(committed.flags.done);

        // Keep the draft alive for this test. Never exercise a dangling write.
        if (retained) |alias| alias.flags.done = false;
        if (interior) |field| field.* = false;
        try testing.expectEqual(i == 0, draft.flags.done);
        try testing.expect(committed.flags.done);
    }
}

test "an error cannot roll back writes through shared slice storage" {
    const WithTitle = struct {
        title: struct { bytes: []u8 },
        fn edit(copy: @This()) error{Rejected}!void {
            copy.title.bytes[0] = 'X';
            return error.Rejected;
        }
    };
    var bytes = [_]u8{'A'};
    const tracked: WithTitle = .{ .title = .{ .bytes = &bytes } };
    try testing.expectError(error.Rejected, WithTitle.edit(tracked));
    try testing.expectEqualStrings("X", tracked.title.bytes);
}

pub fn requireValue(comptime T: type) void {
    switch (@typeInfo(T)) {
        .bool, .int => {},
        .array => |array| requireValue(array.child),
        .@"struct" => |record| {
            for (record.field_types) |field_type| requireValue(field_type);
        },
        else => @compileError("replacement requires a self-contained value, found " ++ @typeName(T)),
    }
}

pub fn replace(comptime T: type, tracked: *T, helper: *const fn (T) anyerror!T) !bool {
    comptime requireValue(T);
    const next = try helper(tracked.*);
    if (std.meta.eql(tracked.*, next)) return false;
    tracked.* = next;
    return true;
}

fn complete(snapshot: Task) error{Rejected}!Task {
    var next = snapshot;
    completeNow(&next); // The adapter still trusts this helper not to retain.
    return next;
}

fn reject(_: Task) error{Rejected}!Task {
    return error.Rejected;
}

test "by-value replacement reports change and skips error and no-op writes" {
    var tracked: Task = .{};
    try testing.expectError(error.Rejected, replace(Task, &tracked, reject));
    try testing.expect(!tracked.flags.done);
    try testing.expect(try replace(Task, &tracked, complete));
    try testing.expect(tracked.flags.done);
    try testing.expect(!try replace(Task, &tracked, complete));
    try testing.expect(tracked.flags.done);
}
