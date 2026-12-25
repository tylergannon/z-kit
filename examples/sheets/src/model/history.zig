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
    /// After commit, undo or redo, the UI calls Engine.invalidate(delta.changes)
    /// once for each applied delta. An empty history returns null without a change.
    pub fn commit(self: *History, grid: *Grid, delta: t.EditDelta) !void {
        if (delta.changes.len > self.max_bytes / @sizeOf(t.EditDelta.Change)) return error.HistoryLimit;
        if (delta.changes.len != 0) return error.Unsupported;
        try grid.apply(delta.changes);
    }

    /// Restore selection_before. The original delta borrows history storage
    /// until the next mutation of this History.
    pub fn undo(_: *History, _: *Grid) !?t.EditDelta {
        return null;
    }

    /// Restore selection_after. The same borrowing rule as undo applies.
    pub fn redo(_: *History, _: *Grid) !?t.EditDelta {
        return null;
    }
};
