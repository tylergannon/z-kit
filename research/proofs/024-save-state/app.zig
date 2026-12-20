// All source changes in the trial happen in a temporary copy of this module.
const std = @import("std");

pub const State = struct {
    query: [:0]const u8 = "",
    draft: [:0]const u8 = "",
    selected: u32 = 0,
    points: u32 = 0,
};

pub const heading = "Tasks";
pub const reverse = false;
pub const board = "Home";
pub const version = 1;

pub fn enter(s: *State) void {
    s.points += 1;
}

pub fn summary(buf: []u8, s: State) [:0]const u8 {
    return std.mem.printSentinel(buf, "Points {d}", .{s.points}, 0) catch unreachable;
}
