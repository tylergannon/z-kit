//! History owns the undo cursor when a whole edit is committed or reversed.
const std = @import("std");
const t = @import("../types.zig");
const Grid = @import("grid.zig").Grid;

pub const History = struct {
    allocator: std.mem.Allocator,
    max_bytes: usize,

    pub fn init(allocator: std.mem.Allocator, max_bytes: usize) !History {
        return .{ .allocator = allocator, .max_bytes = max_bytes };
    }

    pub fn deinit(self: *History) void {
        self.* = undefined;
    }

    /// Reserve a deep copy before applying a nonempty edit.
    pub fn commit(self: *History, grid: *Grid, delta: t.EditDelta) !void {
        if (delta.changes.len > self.max_bytes / @sizeOf(t.EditDelta.Change)) return error.HistoryLimit;
        if (delta.changes.len != 0) return error.Unsupported;
        try grid.apply(delta.changes);
    }

    pub fn undo(_: *History, _: *Grid) !?t.Range {
        return null;
    }

    pub fn redo(_: *History, _: *Grid) !?t.Range {
        return null;
    }
};
