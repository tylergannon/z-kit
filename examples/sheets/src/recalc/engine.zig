//! Owns reactive value publication when committed inputs invalidate calculations.
const g = @import("reactive_graph");
const t = @import("../types.zig");
const Grid = @import("../model/grid.zig").Grid;
const Jobs = @import("jobs.zig").Jobs;

pub const Engine = struct {
    grid: *const Grid,
    jobs: Jobs,
    changed: g.Trigger,

    pub fn init(owner: g.Owner, worker: *g.Worker, grid: *const Grid) !Engine {
        var jobs = try Jobs.init(owner, worker);
        errdefer jobs.deinit();
        return .{ .grid = grid, .jobs = jobs, .changed = try .new(owner) };
    }

    pub fn deinit(self: *Engine) void {
        self.jobs.deinit();
        self.changed.deinit();
    }

    pub fn value(self: *const Engine, at: t.Address) !t.Value {
        try self.changed.track();
        return switch ((try self.grid.read(at)).content) {
            .literal => |literal| literal,
            .formula => error.Unsupported,
        };
    }

    pub fn invalidate(self: *Engine, changes: []const t.EditDelta.Change) !void {
        if (changes.len != 0) try self.changed.notify();
    }
};
