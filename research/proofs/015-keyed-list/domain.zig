const std = @import("std");

pub const Flags = struct {
    done: bool = false,
    urgent: bool = false,
};

// The author supplies the key. Nothing else about a task is special.
pub const Task = struct {
    id: u32,
    flags: Flags = .{},
    points: u16 = 0,
};

pub const Model = struct {
    tasks: std.ArrayList(Task) = .empty,
    next_id: u32 = 1,
    selected: ?u32 = null,
};
