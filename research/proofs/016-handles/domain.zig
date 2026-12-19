const std = @import("std");

pub const Flags = struct {
    done: bool = false,
    urgent: bool = false,
};

// 015's task with text added. The author supplies the key.
pub const Task = struct {
    id: u32,
    flags: Flags = .{},
    points: u16 = 0,
    title: []const u8 = "",
};

/// The standalone values, for the handle store.
pub const Root = struct {
    next_id: u32 = 1,
    selected: ?u32 = null,
};

/// The same state as plain Zig, for the reference build.
pub const Model = struct {
    tasks: std.ArrayList(Task) = .empty,
    next_id: u32 = 1,
    selected: ?u32 = null,
};
