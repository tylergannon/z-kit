//! Proves reactive teardown when a workbook closes.
const std = @import("std");
const g = @import("reactive_graph");
const Engine = @import("engine.zig").Engine;
const Grid = @import("../model/grid.zig").Grid;

test "closing a calculation releases its worker scope and graph nodes" {
    var rt = g.Runtime.init(std.testing.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    var worker: g.Worker = .{
        .rt = &rt,
        .gpa = std.testing.allocator,
        .io = std.testing.io,
        .limit = 1,
        .host = &rt,
        .wake = struct {
            fn wake(_: *anyopaque) void {}
        }.wake,
    };
    defer worker.deinit();
    var grid = try Grid.init(owner, .{ .max_cells = 10, .max_cell_bytes = 32, .max_history_bytes = 32, .max_import_bytes = 32 });
    defer grid.deinit();
    const before = rt.stats;
    {
        var engine = try Engine.init(owner, &worker, &grid);
        defer engine.deinit();
        try engine.invalidate(&.{});
        try std.testing.expect(try engine.value(.{ .sheet = .first, .cell = .{ .row = 0, .col = 0 } }) == .blank);
    }
    try std.testing.expectEqual(before.owners, rt.stats.owners);
    try std.testing.expectEqual(before.nodes, rt.stats.nodes);
}
