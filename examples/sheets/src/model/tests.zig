//! Proves sparse workbook transactions stay atomic across edits and history traversal.
const std = @import("std");
const g = @import("reactive_graph");
const t = @import("../types.zig");
const Grid = @import("grid.zig").Grid;
const History = @import("history.zig").History;
const testing = std.testing;
const Change = t.EditDelta.Change;
const a = address(0, 0);
const b = address(0, 1);
const last = address(999_999, 16_383);

fn address(row: u32, col: u16) t.Address {
    return .{ .sheet = .first, .cell = .{ .row = row, .col = col } };
}

fn text(bytes: []const u8) t.Cell {
    return .{ .content = .{ .literal = .{ .text = bytes } } };
}

fn formula(bytes: []const u8) t.Cell {
    return .{ .content = .{ .formula = bytes } };
}

fn number(n: f64) t.Cell {
    return .{ .content = .{ .literal = .{ .number = n } } };
}

fn change(at: t.Address, before: t.Cell, after: t.Cell) Change {
    return .{ .address = at, .before = before, .after = after };
}

fn edit(changes: []const Change) t.EditDelta {
    return .{
        .changes = changes,
        .selection_before = t.Range.init(.first, a.cell, b.cell),
        .selection_after = t.Range.init(.first, last.cell, last.cell),
    };
}

const Workbook = struct {
    rt: g.Runtime,
    owner: g.Owner,
    grid: Grid,
    history: History,

    fn init(self: *Workbook, allocator: std.mem.Allocator, cells: usize, bytes: usize, history_bytes: usize) !void {
        self.rt = g.Runtime.init(allocator);
        errdefer self.rt.deinit();
        self.owner = try g.Owner.new(&self.rt);
        errdefer self.owner.deinit();
        self.grid = try Grid.init(self.owner, .{
            .max_cells = cells,
            .max_cell_bytes = bytes,
            .max_content_bytes = bytes,
            .max_history_bytes = history_bytes,
            .max_import_bytes = 0,
        });
        errdefer self.grid.deinit();
        self.history = try History.init(allocator, history_bytes);
    }

    fn deinit(self: *Workbook) void {
        self.history.deinit();
        self.grid.deinit();
        self.owner.deinit();
        self.rt.deinit();
    }

    fn commit(self: *Workbook, changes: []const Change) !void {
        try self.history.commit(&self.grid, edit(changes));
    }

    fn expectUsage(self: *Workbook, cells: usize, bytes: usize) !void {
        try testing.expectEqual(cells, self.grid.cellCount());
        try testing.expectEqual(cells, self.grid.populatedAddresses().len);
        try testing.expectEqual(bytes, self.grid.contentByteCount());
    }
};

test "sparse extremes on separate sheets own their inputs through moves and deletion" {
    var w: Workbook = undefined;
    try w.init(testing.allocator, 2, 8, 0);
    defer w.deinit();
    const grid = &w.grid;
    try w.expectUsage(0, 0);
    try testing.expectEqual(t.Cell{}, try grid.read(last));
    const other: t.Address = .{ .sheet = try grid.addSheet(), .cell = last.cell };
    try testing.expect(other.sheet != .first);
    try testing.expect(try grid.addSheet() != other.sheet);
    {
        const label = try testing.allocator.dupe(u8, "café");
        defer testing.allocator.free(label);
        const source = try testing.allocator.dupe(u8, "=A1");
        defer testing.allocator.free(source);
        try grid.apply(&.{ change(last, .{}, text(label)), change(other, .{}, formula(source)) });
        @memset(label, 0);
        @memset(source, 0);
    }
    try w.expectUsage(2, 8);
    try testing.expectEqualStrings("café", (try grid.read(last)).content.literal.text);
    try testing.expectEqualStrings("=A1", (try grid.read(other)).content.formula);
    // Both sources borrow from the grid, including a slice displaced first.
    try grid.apply(&.{ change(last, .{}, try grid.read(other)), change(other, .{}, try grid.read(last)) });
    try testing.expectEqualStrings("=A1", (try grid.read(last)).content.formula);
    try testing.expectEqualStrings("café", (try grid.read(other)).content.literal.text);
    try grid.apply(&.{change(last, .{}, .{})});
    try w.expectUsage(1, 5);
    try testing.expectEqual(other, grid.populatedAddresses()[0]);
    try grid.apply(&.{change(other, .{}, .{})});
    try w.expectUsage(0, 0);
    try testing.expectEqual(t.Cell{}, try grid.read(other));
}

test "blank formatting survives until explicitly reset, empty text stays literal" {
    var w: Workbook = undefined;
    try w.init(testing.allocator, 2, 0, 0);
    defer w.deinit();
    const styled: t.Cell = .{ .format = .{ .style = .{ .bold = true } } };
    try w.grid.apply(&.{ change(a, .{}, styled), change(b, .{}, text("")) });
    try w.expectUsage(2, 0);
    try testing.expectEqual(styled, try w.grid.read(a));
    try testing.expect((try w.grid.read(b)).content.literal == .text);
    try w.grid.apply(&.{ change(a, styled, .{}), change(b, text(""), .{}) });
    try w.expectUsage(0, 0);
}

test "bad coordinates, unknown sheets and byte or count overflow reject the entire batch" {
    var w: Workbook = undefined;
    try w.init(testing.allocator, 2, 5, 0);
    defer w.deinit();
    const grid = &w.grid;
    try grid.apply(&.{change(a, .{}, text("abc"))});
    const old = try grid.read(a);
    const replace = change(a, old, text("xyz"));
    for ([_]t.Address{ address(1_000_000, 0), address(0, 16_384) }) |bad| {
        try testing.expectError(error.OutOfBounds, grid.read(bad));
        try testing.expectError(error.OutOfBounds, grid.apply(&.{ replace, change(bad, .{}, .{}) }));
    }
    for ([_]u32{ 0, 2 }) |id| {
        const bad: t.Address = .{ .sheet = @fromBackingInt(id), .cell = a.cell };
        try testing.expectError(error.UnknownSheet, grid.read(bad));
        try testing.expectError(error.UnknownSheet, grid.apply(&.{ replace, change(bad, .{}, number(7)) }));
    }
    try testing.expectError(error.CellLimit, grid.apply(&.{ replace, change(b, .{}, formula("=A1")) }));
    try testing.expectError(error.CellLimit, grid.apply(&.{ replace, change(b, .{}, number(1)), change(last, .{}, number(2)) }));
    try testing.expectError(error.CellLimit, grid.apply(&.{ change(a, old, text("123456")), replace }));
    try w.expectUsage(1, 3);
    try testing.expectEqual(old.content.literal.text.ptr, (try grid.read(a)).content.literal.text.ptr);
    try testing.expectEqualStrings("abc", (try grid.read(a)).content.literal.text);
    try testing.expectEqual(t.Cell{}, try grid.read(b));
    try testing.expectEqual(t.Cell{}, try grid.read(last));

    try grid.apply(&.{change(b, .{}, text("de"))});
    // Insert before delete while both budgets are full.
    try grid.apply(&.{ change(last, .{}, formula("=A1")), change(a, .{}, .{}), change(b, .{}, text("fg")) });
    try w.expectUsage(2, 5);
    try testing.expectEqual(t.Cell{}, try grid.read(a));
    try testing.expectEqualStrings("=A1", (try grid.read(last)).content.formula);
}

test "a refused edit leaves the cell blank and history empty" {
    var w: Workbook = undefined;
    try w.init(testing.allocator, 1, 16, 0);
    defer w.deinit();
    try w.commit(&.{});
    try testing.expectError(error.HistoryLimit, w.commit(&.{change(a, .{}, number(1))}));
    try testing.expectEqual(t.Cell{}, try w.grid.read(a));
    try testing.expect(try w.history.undo(&w.grid) == null);
    try testing.expect(try w.history.redo(&w.grid) == null);
    try testing.expect(!w.history.isDirty());
    try testing.expectEqual(0, w.history.retainedBytes());
}

test "undo and redo own both snapshots, selections and formats across multiple steps" {
    var w: Workbook = undefined;
    try w.init(testing.allocator, 2, 20, 4096);
    defer w.deinit();
    const h = &w.history;
    const grid = &w.grid;
    const currency: t.Format = .{ .number = .currency, .currency = "USD".*, .decimals = 2, .style = .{ .italic = true, .fill_rgb = 123 } };
    var label = "book".*;
    var source = "=B1*2".*;
    var initial = text(&label);
    initial.format.style.bold = true;
    var total = formula(&source);
    total.format = currency;
    try testing.expect(!h.isDirty());
    try w.commit(&.{ change(a, .{}, initial), change(b, .{}, number(2)) });
    try testing.expect(h.isDirty());
    h.markSaved();
    var changes = [_]Change{ change(a, initial, total), change(b, number(2), number(3)) };
    try w.commit(&changes);
    changes = undefined;
    @memset(&label, 'x');
    @memset(&source, 'y');
    try testing.expect(h.isDirty());
    try testing.expectEqualStrings("=B1*2", (try grid.read(a)).content.formula);
    try testing.expectEqual(currency, (try grid.read(a)).format);
    const undone = (try h.undo(grid)).?;
    try testing.expectEqual(edit(&.{}).selection_before, undone.selection_before);
    try testing.expectEqual(2, undone.changes.len);
    try testing.expectEqualStrings("book", undone.changes[0].before.content.literal.text);
    try testing.expectEqualStrings("=B1*2", undone.changes[0].after.content.formula);
    try testing.expectEqualStrings("book", (try grid.read(a)).content.literal.text);
    try testing.expect(undone.changes[0].before.content.literal.text.ptr != (try grid.read(a)).content.literal.text.ptr);
    try testing.expect((try grid.read(a)).format.style.bold);
    try testing.expectEqual(number(2), try grid.read(b));
    try testing.expect(!h.isDirty());
    _ = (try h.undo(grid)).?;
    try w.expectUsage(0, 0);
    try testing.expect(h.isDirty());
    try testing.expect(try h.undo(grid) == null);
    _ = (try h.redo(grid)).?;
    try testing.expect(!h.isDirty());
    try testing.expectEqualStrings("book", (try grid.read(a)).content.literal.text);
    const redone = (try h.redo(grid)).?;
    try testing.expectEqual(edit(&.{}).selection_after, redone.selection_after);
    try testing.expectEqualStrings("=B1*2", (try grid.read(a)).content.formula);
    try testing.expectEqual(number(3), try grid.read(b));
    try testing.expectEqual(currency, (try grid.read(a)).format);
    try testing.expect(h.isDirty());
    try testing.expect(try h.redo(grid) == null);
}

test "repeated addresses count once and undo in reverse order" {
    var w: Workbook = undefined;
    try w.init(testing.allocator, 1, 3, 4096);
    defer w.deinit();
    try w.grid.apply(&.{change(a, .{}, text("old"))});
    try w.commit(&.{ change(a, text("old"), number(5)), change(a, number(5), formula("=5")) });
    try w.expectUsage(1, 2);
    try testing.expectEqualStrings("=5", (try w.grid.read(a)).content.formula);
    _ = (try w.history.undo(&w.grid)).?;
    try w.expectUsage(1, 3);
    try testing.expectEqualStrings("old", (try w.grid.read(a)).content.literal.text);
    _ = (try w.history.redo(&w.grid)).?;
    try w.expectUsage(1, 2);
}

test "history charges both payloads, refuses oversized branches and only clears redo on success" {
    var w: Workbook = undefined;
    try w.init(testing.allocator, 1, 4096, 4096);
    defer w.deinit();
    const h = &w.history;
    try w.commit(&.{change(a, .{}, number(1))});
    const fixed = h.retainedBytes();
    try testing.expect(fixed >= @sizeOf(Change) + 2 * @sizeOf(t.Range));
    try w.commit(&.{change(a, number(1), text("abc"))});
    try testing.expectEqual(2 * fixed + 3, h.retainedBytes());
    try w.commit(&.{change(a, text("abc"), formula("=42"))});
    const retained = 3 * fixed + 9;
    try testing.expectEqual(retained, h.retainedBytes());
    h.max_bytes = retained;
    h.markSaved();
    _ = (try h.undo(&w.grid)).?;
    try testing.expect(h.isDirty());
    const too_big = try testing.allocator.alloc(u8, retained - fixed - 2);
    defer testing.allocator.free(too_big);
    @memset(too_big, 't');
    // The three bytes in the before image put this step one byte over.
    try testing.expectError(error.HistoryLimit, w.commit(&.{change(a, text("abc"), text(too_big))}));
    try testing.expectError(error.CellLimit, w.commit(&.{change(b, .{}, number(2))}));
    try w.commit(&.{});
    try testing.expectEqual(retained, h.retainedBytes());
    try testing.expectEqual(0, h.droppedSteps());
    try testing.expectEqualStrings("abc", (try w.grid.read(a)).content.literal.text);
    _ = (try h.redo(&w.grid)).?;
    try testing.expect(!h.isDirty());
    _ = (try h.undo(&w.grid)).?;
    try w.commit(&.{change(a, text("abc"), number(7))});
    try testing.expect(h.isDirty()); // same depth, different generation
    try testing.expectEqual(3 * fixed + 6, h.retainedBytes());
    try testing.expectEqual(0, h.droppedSteps());
    try testing.expect(try h.redo(&w.grid) == null);
    _ = (try h.undo(&w.grid)).?;
    try testing.expectEqualStrings("abc", (try w.grid.read(a)).content.literal.text);
}

test "evict the oldest prefix, retaining the saved identity at the undo boundary" {
    var w: Workbook = undefined;
    try w.init(testing.allocator, 1, 4096, 4096);
    defer w.deinit();
    const h = &w.history;
    try w.commit(&.{change(a, .{}, number(1))});
    const cost = h.retainedBytes();
    h.max_bytes = 2 * cost;
    h.markSaved();
    try w.commit(&.{change(a, number(1), number(2))});
    try testing.expectEqual(0, h.droppedSteps());
    try w.commit(&.{change(a, number(2), number(3))});
    try testing.expectEqual(1, h.droppedSteps());
    try testing.expectEqual(2 * cost, h.retainedBytes());
    _ = (try h.undo(&w.grid)).?;
    try testing.expectEqual(number(2), try w.grid.read(a));
    _ = (try h.undo(&w.grid)).?;
    try testing.expectEqual(number(1), try w.grid.read(a));
    try testing.expect(!h.isDirty());
    try testing.expect(try h.undo(&w.grid) == null);
    _ = (try h.redo(&w.grid)).?;
    _ = (try h.redo(&w.grid)).?;
    // Exactly one whole budget. Both older steps must go.
    const payload = try testing.allocator.alloc(u8, cost);
    defer testing.allocator.free(payload);
    @memset(payload, 'x');
    try w.commit(&.{change(a, number(3), text(payload))});
    try testing.expectEqual(3, h.droppedSteps());
    try testing.expectEqual(2 * cost, h.retainedBytes());
    _ = (try h.undo(&w.grid)).?;
    try testing.expectEqual(number(3), try w.grid.read(a));
    try testing.expect(h.isDirty());
    try testing.expect(try h.undo(&w.grid) == null);
    try w.commit(&.{change(a, number(3), number(4))});
    try testing.expectEqual(3, h.droppedSteps());
    try testing.expectEqual(cost, h.retainedBytes());
    try testing.expect(try h.redo(&w.grid) == null);
}

test "allocation failures leave the cell inputs and undo cursor intact" {
    try testing.checkAllAllocationFailures(testing.allocator, allocationFailures, .{});
}

fn allocationFailures(allocator: std.mem.Allocator) !void {
    var w: Workbook = undefined;
    try w.init(allocator, 32, 128, 16384);
    defer w.deinit();
    const h = &w.history;
    const grid = &w.grid;
    try w.commit(&.{change(a, .{}, text("old"))});
    h.markSaved();
    const initial = h.retainedBytes();

    var batch: [32]Change = undefined;
    batch[0] = change(a, try grid.read(a), formula("=42"));
    for (batch[1..], 1..) |*entry, i| entry.* = change(address(@intCast(i), 0), .{}, number(@floatFromInt(i)));
    batch[1].after = text("new");
    w.commit(&batch) catch |err| {
        try w.expectUsage(1, 3);
        try testing.expectEqualStrings("old", (try grid.read(a)).content.literal.text);
        try testing.expectEqual(initial, h.retainedBytes());
        try testing.expect(!h.isDirty());
        return err;
    };
    const full = h.retainedBytes();
    _ = h.undo(grid) catch |err| {
        try w.expectUsage(32, 6);
        try testing.expectEqualStrings("=42", (try grid.read(a)).content.formula);
        try testing.expectEqual(full, h.retainedBytes());
        try testing.expect(h.isDirty());
        try testing.expect(try h.redo(grid) == null);
        return err;
    };
    _ = h.redo(grid) catch |err| {
        try w.expectUsage(1, 3);
        try testing.expectEqualStrings("old", (try grid.read(a)).content.literal.text);
        try testing.expectEqual(full, h.retainedBytes());
        try testing.expect(!h.isDirty());
        return err;
    };
    try w.expectUsage(32, 6);
    try testing.expectEqualStrings("new", (try grid.read(address(1, 0))).content.literal.text);
    try testing.expectEqual(number(31), try grid.read(address(31, 0)));
}

test "per-cell and workbook text limits apply independently across sheets" {
    var w: Workbook = undefined;
    try w.init(testing.allocator, 6, 7, 1024);
    defer w.deinit();
    w.grid.limits.max_cell_bytes = 4;
    const other: t.Address = .{ .sheet = try w.grid.addSheet(), .cell = a.cell };
    try testing.expectError(error.CellLimit, w.grid.apply(&.{change(a, .{}, text("12345"))}));
    try w.grid.apply(&.{ change(a, .{}, text("1234")), change(other, .{}, formula("=42")) });
    try testing.expectError(error.CellLimit, w.grid.apply(&.{change(b, .{}, text("x"))}));
    try w.expectUsage(2, 7);
    try w.grid.apply(&.{ change(b, .{}, text("x")), change(other, .{}, formula("=1")) });
    try w.expectUsage(3, 7);
}

test "sheet names are owned, unique and independent of stable IDs" {
    var w: Workbook = undefined;
    try w.init(testing.allocator, 1, 1, 0);
    defer w.deinit();
    const grid = &w.grid;
    try testing.expectEqualStrings("Sheet1", grid.sheetName(.first).?);
    const second = try grid.addSheet();
    try testing.expectEqualStrings("Sheet2", grid.sheetName(second).?);
    var label = "Old".*;
    const third = try grid.addSheetNamed(&label);
    @memset(&label, 'x');
    try testing.expectEqual(third, grid.sheetByName("old").?);
    try testing.expectError(error.DuplicateSheetName, grid.renameSheet(third, "SHEET2"));
    try testing.expectError(error.InvalidSheetName, grid.addSheetNamed("  "));
    try grid.renameSheet(third, "Sheet4");
    try testing.expectEqual(null, grid.sheetByName("Old"));
    const fourth = try grid.addSheet();
    try testing.expectEqualStrings("Sheet5", grid.sheetName(fourth).?);
    try testing.expectEqual(third, grid.sheets()[2].id);
}

test "sparse row bounds and range visits stay exact through deletion, undo and redo" {
    var w: Workbook = undefined;
    try w.init(testing.allocator, 10, 100, 8192);
    defer w.deinit();
    const grid = &w.grid;
    const other: t.Address = .{ .sheet = try grid.addSheet(), .cell = last.cell };
    const mid = address(64, 0);
    const far = address(999_999, 0);
    const styled: t.Cell = .{ .format = .{ .style = .{ .bold = true } } };
    try w.commit(&.{
        change(far, .{}, number(4)), change(mid, .{}, number(3)),         change(other, .{}, number(5)),
        change(a, .{}, number(1)),   change(address(63, 0), .{}, styled), change(address(7, 1), .{}, number(2)),
    });
    const Extent = @import("grid.zig").Extent;
    try testing.expectEqual(Extent{ .min_row = 0, .max_row = 999_999, .count = 5 }, grid.sheetExtent(.first).?);
    try testing.expectEqual(Extent{ .min_row = 0, .max_row = 999_999, .count = 4 }, grid.colExtent(.first, 0).?);
    var seen: std.ArrayList(t.Address) = .empty;
    defer seen.deinit(testing.allocator);
    try grid.forEachInRange(.init(.first, address(1, 0).cell, mid.cell), &seen, struct {
        fn visit(list: *std.ArrayList(t.Address), at: t.Address, _: t.Cell) !void {
            try list.append(testing.allocator, at);
        }
    }.visit);
    try testing.expectEqualSlices(t.Address, &.{ address(63, 0), mid }, seen.items);
    try w.commit(&.{ change(a, number(1), .{}), change(far, number(4), .{}), change(mid, number(3), number(8)) });
    const smaller: Extent = .{ .min_row = 7, .max_row = 64, .count = 3 };
    try testing.expectEqual(smaller, grid.sheetExtent(.first).?);
    try testing.expectEqual(Extent{ .min_row = 63, .max_row = 64, .count = 2 }, grid.colExtent(.first, 0).?);
    _ = try w.history.undo(grid);
    try testing.expectEqual(5, grid.sheetExtent(.first).?.count);
    _ = try w.history.redo(grid);
    try testing.expectEqual(smaller, grid.sheetExtent(.first).?);
    try grid.apply(&.{change(other, .{}, .{})});
    try testing.expectEqual(null, grid.sheetExtent(other.sheet));
    try testing.expectEqual(null, grid.colExtent(other.sheet, last.cell.col));
}

test "a refused edit rolls back staged column blocks and sheet bindings" {
    try testing.checkAllAllocationFailures(testing.allocator, bindingFailures, .{});
}

fn bindingFailures(allocator: std.mem.Allocator) !void {
    var w: Workbook = undefined;
    try w.init(allocator, 10, 128, 0);
    defer w.deinit();
    const grid = &w.grid;
    const second = try grid.addSheetNamed("Other");
    try grid.apply(&.{change(a, .{}, formula("=Other!A1"))});
    try grid.renameSheet(second, "Moved");
    grid.apply(&.{
        change(a, .{}, formula("=Sheet1!A2")),
        change(last, .{}, formula("=Moved!A2")),
        change(b, .{}, number(8)),
    }) catch |err| {
        try testing.expectEqual(1, grid.sheetExtent(.first).?.count);
        try testing.expectEqual(0, grid.sheetExtent(.first).?.max_row);
        try testing.expectEqual(null, grid.colExtent(.first, last.cell.col));
        try testing.expectEqualSlices(t.SheetId, &.{second}, grid.sheetBindings(a));
        try testing.expectEqual(0, grid.sheetBindings(last).len);
        return err;
    };
    try testing.expectEqualSlices(t.SheetId, &.{.first}, grid.sheetBindings(a));
    try testing.expectEqualSlices(t.SheetId, &.{second}, grid.sheetBindings(last));
}

test "history says when undo and redo have a step, and a save covers only what it began with" {
    var w: Workbook = undefined;
    try w.init(testing.allocator, 10, 100, 8192);
    defer w.deinit();
    const h = &w.history;
    try testing.expect(!h.canUndo() and !h.canRedo() and !h.isDirty());
    try w.commit(&.{change(a, .{}, number(1))});
    try testing.expect(h.canUndo() and !h.canRedo());
    const saving = h.state();
    try w.commit(&.{change(a, number(1), number(2))});
    // The save that began before the second edit finishes after it.
    h.markSavedAt(saving);
    try testing.expect(h.isDirty());
    _ = try h.undo(&w.grid);
    try testing.expect(!h.isDirty() and h.canUndo() and h.canRedo());
    _ = try h.undo(&w.grid);
    try testing.expect(h.isDirty() and !h.canUndo() and h.canRedo());
    // Another way to the same number of steps is not the saved workbook.
    try w.commit(&.{change(a, .{}, number(3))});
    try testing.expect(h.isDirty() and h.canUndo() and !h.canRedo());
}
