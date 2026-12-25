//! Proves workbook edit boundaries when history cannot retain a transaction.
const std = @import("std");
const g = @import("reactive_graph");
const t = @import("../types.zig");
const Grid = @import("grid.zig").Grid;
const History = @import("history.zig").History;

test "a refused edit leaves the cell blank and history empty" {
    var rt = g.Runtime.init(std.testing.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    var grid = try Grid.init(owner, .{ .max_cells = 1, .max_cell_bytes = 16, .max_history_bytes = 0, .max_import_bytes = 16 });
    defer grid.deinit();
    var history = try History.init(std.testing.allocator, 0);
    defer history.deinit();
    const cell = try t.CellCoord.init(0, 0);
    const at: t.Address = .{ .sheet = .first, .cell = cell };
    const selection = t.Range.init(.first, cell, cell);
    try std.testing.expectError(error.HistoryLimit, history.commit(&grid, .{
        .changes = &.{.{ .address = at, .before = .{}, .after = .{ .content = .{ .literal = .{ .number = 1 } } } }},
        .selection_before = selection,
        .selection_after = selection,
    }));
    try std.testing.expect((try grid.read(at)).content.literal == .blank);
    const undone: ?t.EditDelta = try history.undo(&grid);
    const redone: ?t.EditDelta = try history.redo(&grid);
    try std.testing.expect(undone == null);
    try std.testing.expect(redone == null);
}
