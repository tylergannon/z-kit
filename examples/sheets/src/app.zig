//! App owns the pinned workbook lifetime from graph initialization through worker shutdown.
const std = @import("std");
const g = @import("reactive_graph");
const t = @import("types.zig");
const Grid = @import("model/grid.zig").Grid;
const History = @import("model/history.zig").History;
const Engine = @import("recalc/engine.zig").Engine;
const GridView = @import("ui/grid.zig").GridView;

/// Keep App at a stable address. Formula and CSV operations use caller arenas.
pub const App = struct {
    rt: g.Runtime,
    owner: g.Owner,
    worker: g.Worker,
    grid: Grid,
    history: History,
    engine: Engine,
    view: GridView,

    /// The host and thread-safe allocator must outlive deinit.
    pub fn init(self: *App, gpa: std.mem.Allocator, io: std.Io, host: *anyopaque, wake: *const fn (*anyopaque) void, limits: t.WorkbookLimits) !void {
        self.rt = g.Runtime.init(gpa);
        errdefer self.rt.deinit();
        self.owner = try .new(&self.rt);
        errdefer self.owner.deinit();
        self.worker = .{ .rt = &self.rt, .io = io, .gpa = gpa, .limit = 4, .host = host, .wake = wake };
        errdefer self.worker.deinit();
        self.grid = try Grid.init(self.owner, limits);
        errdefer self.grid.deinit();
        self.history = try History.init(gpa, limits.max_history_bytes);
        errdefer self.history.deinit();
        self.engine = try Engine.init(self.owner, &self.worker, &self.grid);
        errdefer self.engine.deinit();
        self.view = try GridView.init(self.owner, &self.grid, &self.history, &self.engine);
    }

    /// Detach the GTK source first. Cancel scoped deliveries before joining.
    pub fn deinit(self: *App) g.Stats {
        self.view.deinit();
        self.engine.deinit();
        self.history.deinit();
        self.grid.deinit();
        self.owner.deinit();
        self.worker.deinit();
        self.rt.executor.runUntilIdle() catch @panic("Sheets executor failed at shutdown");
        const stats = self.rt.stats;
        std.debug.assert(stats.owners == 0 and stats.effects == 0 and stats.guards == 0 and stats.nodes == 0 and stats.tasks == 0);
        self.rt.deinit();
        return stats;
    }
};

test "workbook startup rolls back on allocation failure and releases the entire graph on close" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, lifecycle, .{});
}

fn lifecycle(gpa: std.mem.Allocator) !void {
    var app: App = undefined;
    var host: u8 = 0;
    try app.init(gpa, std.testing.io, &host, struct {
        fn wake(_: *anyopaque) void {}
    }.wake, .{ .max_cells = 1, .max_cell_bytes = 8, .max_content_bytes = 8, .max_history_bytes = 0, .max_import_bytes = 8 });
    try std.testing.expectEqual(g.Stats{}, app.deinit());
}
