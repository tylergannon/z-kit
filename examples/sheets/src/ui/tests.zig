//! Proves the interface promises that hold without a display: geometry, selection, honest data entry and clipboard text.
const std = @import("std");
const g = @import("reactive_graph");
const t = @import("../types.zig");
const vp = @import("viewport.zig");
const ed = @import("editor.zig");
const view = @import("grid.zig");
const Grid = @import("../model/grid.zig").Grid;
const History = @import("../model/history.zig").History;
const Engine = @import("../recalc/engine.zig").Engine;

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

fn cell(row: u32, col: u16) t.CellCoord {
    return .{ .row = row, .col = col };
}

fn sized(width: f64, height: f64) vp.Viewport {
    var v: vp.Viewport = .{};
    v.setSize(width, height);
    return v;
}

// A1 names

test "column labels run from A through Z, AA and on to XFD, and read back as the same column" {
    var buf: [vp.max_col_label]u8 = undefined;
    try expectEqualStrings("A", vp.colLabel(&buf, 0));
    try expectEqualStrings("Z", vp.colLabel(&buf, 25));
    try expectEqualStrings("AA", vp.colLabel(&buf, 26));
    try expectEqualStrings("AZ", vp.colLabel(&buf, 51));
    try expectEqualStrings("ZZ", vp.colLabel(&buf, 701));
    try expectEqualStrings("AAA", vp.colLabel(&buf, 702));
    try expectEqualStrings("XFD", vp.colLabel(&buf, 16_383));

    var col: u32 = 0;
    while (col < vp.col_count) : (col += 1) {
        var name: [vp.max_cell_label]u8 = undefined;
        const at = cell(col * 61 % vp.row_count, @intCast(col));
        try expectEqual(at, try vp.parseCell(vp.cellLabel(&name, at)));
    }
}

test "the go-to box takes any case, dollar signs and a range, and refuses what is off the sheet" {
    try expectEqual(cell(0, 0), try vp.parseCell("A1"));
    try expectEqual(cell(6, 1), try vp.parseCell("b7"));
    try expectEqual(cell(6, 1), try vp.parseCell("$B$7"));
    try expectEqual(cell(999_999, 16_383), try vp.parseCell("XFD1000000"));
    try std.testing.expectError(error.OutOfBounds, vp.parseCell("XFE1"));
    try std.testing.expectError(error.OutOfBounds, vp.parseCell("A1000001"));
    try std.testing.expectError(error.OutOfBounds, vp.parseCell("A0"));
    try std.testing.expectError(error.OutOfBounds, vp.parseCell("ABCD1"));
    try std.testing.expectError(error.OutOfBounds, vp.parseCell("A99999999999999999999999"));
    for ([_][]const u8{ "", "A", "1", "A1B", "A-1", "A 1", "$", "A$", "é1" }) |bad| {
        try std.testing.expectError(error.InvalidReference, vp.parseCell(bad));
    }

    const one = try vp.parseTarget("  c3 ");
    try expectEqual(cell(2, 2), one.from);
    try expectEqual(cell(2, 2), one.to);
    const span = try vp.parseTarget("D9 : B2");
    try expectEqual(cell(8, 3), span.from);
    try expectEqual(cell(1, 1), span.to);
    try std.testing.expectError(error.InvalidReference, vp.parseTarget("A1:"));

    var buf: [2 * vp.max_cell_label + 1]u8 = undefined;
    try expectEqualStrings("B2:D9", vp.rangeLabel(&buf, t.Range.init(.first, span.from, span.to)));
    try expectEqualStrings("C3", vp.rangeLabel(&buf, t.Range.init(.first, one.from, one.to)));
    try expectEqualStrings("A1:XFD1000000", vp.rangeLabel(&buf, vp.Selection.all(cell(0, 0)).range(.first)));
}

// Sizes and offsets

test "a resized row or column moves everything after it and nothing before it" {
    var v = sized(1000, 700);
    defer v.deinit(std.testing.allocator);
    try expectEqual(104 * 16_384, v.cols.total());
    try expectEqual(26 * 1_000_000, v.rows.total());

    try v.resizeCol(std.testing.allocator, 2, 200);
    try v.resizeCol(std.testing.allocator, 10, 40);
    try expectEqual(208, v.cols.offset(2));
    try expectEqual(408, v.cols.offset(3));
    try expectEqual(408 + 7 * 104, v.cols.offset(10));
    try expectEqual(408 + 7 * 104 + 40, v.cols.offset(11));
    try expectEqual(200, v.cols.size(2));
    try expectEqual(104, v.cols.size(3));
    try expectEqual(104 * 16_384 + 96 - 64, v.cols.total());

    // Every pixel of every span maps back to its own index.
    var col: u32 = 0;
    while (col < 14) : (col += 1) {
        try expectEqual(col, v.cols.indexAt(v.cols.offset(col)));
        try expectEqual(col, v.cols.indexAt(v.cols.offset(col + 1) - 1));
    }
    try expectEqual(16_383, v.cols.indexAt(v.cols.total() - 1));
    try expectEqual(16_383, v.cols.indexAt(v.cols.total() + 5000));

    // Going back to the default drops the override rather than storing it.
    try v.resizeCol(std.testing.allocator, 2, 104);
    try v.resizeCol(std.testing.allocator, 10, 104);
    try expectEqual(0, v.cols.overrides.items.len);
    try expectEqual(104 * 16_384, v.cols.total());

    try v.resizeRow(std.testing.allocator, 999_999, 60);
    try expectEqual(26 * 1_000_000 + 34, v.rows.total());
    try expectEqual(999_999, v.rows.indexAt(v.rows.total() - 1));
}

test "a resize is held between the smallest and largest size, whatever is asked for" {
    var v = sized(1000, 700);
    defer v.deinit(std.testing.allocator);
    try v.resizeCol(std.testing.allocator, 0, -50);
    try expectEqual(v.metrics.min_size, v.cols.size(0));
    try v.resizeCol(std.testing.allocator, 0, 1e12);
    try expectEqual(v.metrics.max_size, v.cols.size(0));
    try v.resizeRow(std.testing.allocator, 3, std.math.nan(f64));
    try expectEqual(v.metrics.min_size, v.rows.size(3));
}

test "many scattered overrides keep offsets and lookups consistent" {
    var v = sized(1000, 700);
    defer v.deinit(std.testing.allocator);
    var prng = std.Random.DefaultPrng.init(7);
    const random = prng.random();
    var i: usize = 0;
    while (i < 400) : (i += 1) {
        try v.resizeRow(std.testing.allocator, random.uintLessThan(u32, vp.row_count), @floatFromInt(random.intRangeAtMost(u32, 12, 300)));
    }
    var expected: u64 = 0;
    var previous: u32 = 0;
    for (v.rows.overrides.items) |item| {
        expected += @as(u64, item.index - previous) * 26;
        try expectEqual(expected, v.rows.offset(item.index));
        try expectEqual(item.index, v.rows.indexAt(expected));
        try expectEqual(item.index, v.rows.indexAt(expected + item.size - 1));
        try expectEqual(@min(item.index + 1, vp.row_count - 1), v.rows.indexAt(expected + item.size));
        expected += item.size;
        previous = item.index + 1;
    }
}

// Scrolling

test "scrolling stops at both ends of the sheet and lands on whole pixels" {
    var v = sized(1000, 700);
    defer v.deinit(std.testing.allocator);
    v.scrollToPx(-500, -1);
    try expectEqual(0, v.scroll_x);
    try expectEqual(0, v.scroll_y);
    v.scrollBy(10.4, 25.6);
    try expectEqual(10, v.scroll_x);
    try expectEqual(26, v.scroll_y);

    v.scrollToPx(1e15, 1e15);
    try expectEqual(v.maxScrollX(), v.scroll_x);
    try expectEqual(v.maxScrollY(), v.scroll_y);
    // The last cell ends exactly at the widget's far edges.
    const last = v.cellRect(cell(999_999, 16_383));
    try expectEqual(1000, last.x + last.w);
    try expectEqual(700, last.y + last.h);

    v.scrollToPx(std.math.nan(f64), std.math.inf(f64));
    try expectEqual(0, v.scroll_x);
    try expectEqual(v.maxScrollY(), v.scroll_y);

    // A window that shrinks or grows keeps the offset in range.
    v.setSize(4000, 3000);
    try expectEqual(v.maxScrollY(), v.scroll_y);
    v.setSize(0, 0);
    try expect(v.scroll_y <= v.maxScrollY());
}

test "the row header widens for long row numbers and the last cell still ends at the edge" {
    var v = sized(1000, 700);
    defer v.deinit(std.testing.allocator);
    try expectEqual(54, v.metrics.header_width);
    v.scrollToPx(0, 26 * 99_990);
    try expectEqual(66, v.metrics.header_width);
    try expectEqual(vp.Hit{ .row_header = 99_990 }, v.hit(60, 30));
    try expectEqual(vp.Hit{ .cell = cell(99_990, 0) }, v.hit(66, 30));

    // One jump from the first cell to the last shows the whole last cell.
    v.scrollToPx(0, 0);
    v.goTo(cell(999_999, 16_383));
    try expectEqual(74, v.metrics.header_width);
    const last = v.cellRect(cell(999_999, 16_383));
    try expectEqual(1000, last.x + last.w);
    try expectEqual(700, last.y + last.h);
    v.goTo(cell(0, 0));
    try expectEqual(54, v.metrics.header_width);
}

test "the rows and columns on screen are exactly those with a visible pixel" {
    var v = sized(54 + 3 * 104 + 10, 28 + 2 * 26);
    defer v.deinit(std.testing.allocator);
    var cols = v.visibleCols();
    var seen: u32 = 0;
    while (cols.next()) |span| : (seen += 1) {
        try expectEqual(seen, span.index);
        try expectEqual(54 + @as(f64, @floatFromInt(seen)) * 104, span.start);
    }
    try expectEqual(4, seen);
    var rows = v.visibleRows();
    seen = 0;
    while (rows.next()) |_| seen += 1;
    try expectEqual(2, seen);

    v.scrollToPx(104 * 5 + 50, 26 * 1000);
    cols = v.visibleCols();
    const first = cols.next().?;
    try expectEqual(5, first.index);
    try expectEqual(54 - 50, first.start);
    rows = v.visibleRows();
    try expectEqual(1000, rows.next().?.index);

    // At the very end the iterator stops with the sheet, not past it.
    v.scrollToPx(1e15, 1e15);
    cols = v.visibleCols();
    var last: u32 = 0;
    while (cols.next()) |span| last = span.index;
    try expectEqual(16_383, last);
    rows = v.visibleRows();
    while (rows.next()) |span| last = span.index;
    try expectEqual(999_999, last);
}

test "frozen rows and columns stay put while the rest scrolls beneath them" {
    var v = sized(800, 400);
    defer v.deinit(std.testing.allocator);
    v.frozen_cols = 1;
    v.frozen_rows = 2;
    v.scrollToPx(104 * 10, 26 * 100);
    try expectEqual(54, v.colX(0));
    try expectEqual(28, v.rowY(0));
    try expectEqual(28 + 26, v.rowY(1));

    var cols = v.visibleCols();
    const frozen = cols.next().?;
    try expect(frozen.frozen and frozen.index == 0);
    const scrolled = cols.next().?;
    try expect(!scrolled.frozen);
    try expectEqual(11, scrolled.index);
    try expectEqual(54 + 104, scrolled.start);

    try expectEqual(vp.Hit{ .cell = cell(0, 0) }, v.hit(60, 30));
    try expectEqual(vp.Hit{ .cell = cell(102, 11) }, v.hit(54 + 104 + 1, 28 + 52 + 1));

    // Showing a frozen cell never scrolls. Showing a hidden one scrolls just enough.
    v.ensureVisible(cell(1, 0));
    try expectEqual(104 * 10, v.scroll_x);
    v.ensureVisible(cell(50, 5));
    try expectEqual(104 * 4, v.scroll_x);
    try expectEqual(26 * 48, v.scroll_y);
}

test "showing a cell scrolls the least distance and leaves a visible cell alone" {
    var v = sized(54 + 4 * 104, 28 + 10 * 26);
    defer v.deinit(std.testing.allocator);
    v.ensureVisible(cell(3, 2));
    try expectEqual(0, v.scroll_x);
    try expectEqual(0, v.scroll_y);

    v.ensureVisible(cell(10, 4));
    try expectEqual(104, v.scroll_x);
    try expectEqual(26, v.scroll_y);

    v.ensureVisible(cell(0, 0));
    try expectEqual(0, v.scroll_x);
    try expectEqual(0, v.scroll_y);

    v.ensureVisible(cell(999_999, 16_383));
    try expectEqual(v.maxScrollX(), v.scroll_x);
    try expectEqual(v.maxScrollY(), v.scroll_y);

    // A column wider than the page shows its left edge.
    try v.resizeCol(std.testing.allocator, 7, 900);
    v.ensureVisible(cell(0, 7));
    try expectEqual(@as(f64, @floatFromInt(v.cols.offset(7))), v.scroll_x);
}

// Hit testing

test "a point resolves to the corner, a header, a divider, the fill handle or one exact cell" {
    var v = sized(1000, 700);
    defer v.deinit(std.testing.allocator);
    try expectEqual(vp.Hit.corner, v.hit(10, 10));
    try expectEqual(vp.Hit{ .col_header = 0 }, v.hit(54 + 50, 10));
    try expectEqual(vp.Hit{ .col_header = 2 }, v.hit(54 + 2 * 104 + 50, 10));
    try expectEqual(vp.Hit{ .row_header = 3 }, v.hit(10, 28 + 3 * 26 + 13));
    try expectEqual(vp.Hit.outside, v.hit(-1, 5));
    try expectEqual(vp.Hit.outside, v.hit(1000, 5));

    // Cell edges: the first pixel belongs to the cell, the pixel past it to the next.
    // The selection is parked elsewhere so its fill handle is not in the way.
    v.select(.single(cell(20, 8)));
    try expectEqual(vp.Hit{ .cell = cell(0, 0) }, v.hit(54, 28));
    try expectEqual(vp.Hit{ .cell = cell(0, 0) }, v.hit(54 + 103.9, 28 + 25.9));
    try expectEqual(vp.Hit{ .cell = cell(1, 1) }, v.hit(54 + 104, 28 + 26));
    try expectEqual(vp.Hit{ .cell = cell(0, 1) }, v.hit(54 + 104, 28 + 25.9));

    // A divider is grabbed from either side and belongs to the column on its left.
    try expectEqual(vp.Hit{ .col_resize = 0 }, v.hit(54 + 104 - 3, 10));
    try expectEqual(vp.Hit{ .col_resize = 0 }, v.hit(54 + 104 + 3, 10));
    try expectEqual(vp.Hit{ .col_header = 1 }, v.hit(54 + 104 + 6, 10));
    try expectEqual(vp.Hit{ .row_resize = 4 }, v.hit(10, 28 + 5 * 26 - 2));
    try expectEqual(vp.Hit{ .row_resize = 4 }, v.hit(10, 28 + 5 * 26 + 2));

    // The handle sits on the bottom-right corner of the selection.
    v.select(.span(cell(1, 1), cell(2, 2)));
    try expectEqual(vp.Hit.fill_handle, v.hit(54 + 3 * 104 - 2, 28 + 3 * 26 + 2));
    try expectEqual(vp.Hit{ .cell = cell(2, 2) }, v.hit(54 + 3 * 104 - 20, 28 + 3 * 26 - 10));
    // Whole rows and columns have no handle.
    v.select(.columns(1, 1));
    try expect(v.fillHandle() == null);

    // Hit testing follows a scroll and a resize.
    v.select(.single(cell(0, 0)));
    try v.resizeCol(std.testing.allocator, 0, 300);
    v.scrollToPx(310, 26 * 500 + 5);
    try expectEqual(vp.Hit{ .cell = cell(500, 1) }, v.hit(54, 28));
    try expectEqual(vp.Hit{ .cell = cell(501, 2) }, v.hit(54 + 94, 28 + 21));
    try expectEqual(vp.Hit{ .col_resize = 1 }, v.hit(54 + 94 - 1, 5));
}

test "a drag that leaves the cells still names the nearest one" {
    var v = sized(1000, 700);
    defer v.deinit(std.testing.allocator);
    try expectEqual(cell(0, 0), v.nearestCell(-400, -400));
    try expectEqual(cell(2, 0), v.nearestCell(3, 28 + 2 * 26 + 1));
    const far = v.nearestCell(5000, 5000);
    try expectEqual(cell(25, 9), far);
}

// Selection

test "a backwards drag gives the same ordered rectangle and keeps the first cell active" {
    const forwards = vp.Selection.span(cell(2, 1), cell(9, 4));
    const backwards = vp.Selection.span(cell(9, 4), cell(2, 1));
    try expectEqual(forwards.range(.first), backwards.range(.first));
    try expectEqual(cell(2, 1), backwards.range(.first).first);
    try expectEqual(cell(9, 4), backwards.range(.first).last);
    try expectEqual(cell(9, 4), backwards.active);
    try expectEqual(32, backwards.range(.first).count());
    try expect(backwards.contains(cell(5, 3)) and !backwards.contains(cell(10, 3)));
    try expect(backwards.hasRow(2) and backwards.hasCol(4) and !backwards.hasCol(0));

    // Mixed directions: up and to the right.
    const mixed = vp.Selection.span(cell(9, 1), cell(2, 4)).range(.first);
    try expectEqual(cell(2, 1), mixed.first);
    try expectEqual(cell(9, 4), mixed.last);
}

test "whole rows, whole columns and select-all cover the full sheet" {
    const rows = vp.Selection.rows(7, 3).range(.first);
    try expectEqual(cell(3, 0), rows.first);
    try expectEqual(cell(7, 16_383), rows.last);
    const cols = vp.Selection.columns(2, 2).range(.first);
    try expectEqual(1_000_000, cols.count());
    const all = vp.Selection.all(cell(5, 5));
    try expectEqual(16_384_000_000, all.range(.first).count());
    try expectEqual(cell(5, 5), all.active);
}

test "arrow keys stop at the sheet edges and bring an offscreen active cell back into view" {
    var v = sized(54 + 4 * 104, 28 + 10 * 26);
    defer v.deinit(std.testing.allocator);
    try expectEqual(10, v.pageRows());
    v.moveActive(-1, -1);
    try expectEqual(cell(0, 0), v.selection.active);

    // Free scrolling leaves the active cell behind. The next move returns to it.
    v.scrollToPx(104 * 50, 26 * 5000);
    try expectEqual(cell(0, 0), v.selection.active);
    v.moveActive(1, 0);
    try expectEqual(cell(1, 0), v.selection.active);
    try expectEqual(0, v.scroll_x);
    try expectEqual(26, v.scroll_y);

    v.goTo(cell(999_999, 16_383));
    v.moveActive(1, 1);
    try expectEqual(cell(999_999, 16_383), v.selection.active);
    try expect(v.selection.isSingle());
}

test "shift-arrows grow and shrink the rectangle around a fixed anchor" {
    var v = sized(1000, 700);
    defer v.deinit(std.testing.allocator);
    v.goTo(cell(5, 5));
    v.extend(2, 0);
    v.extend(0, -3);
    try expectEqual(cell(5, 2), v.selection.range(.first).first);
    try expectEqual(cell(7, 5), v.selection.range(.first).last);
    try expectEqual(cell(5, 5), v.selection.active);
    v.extend(-2, 3);
    try expect(v.selection.isSingle());
    v.extend(-100, 0);
    try expectEqual(cell(0, 5), v.selection.cursor);

    // Whole rows grow by rows only and stay whole.
    v.select(.rows(4, 4));
    v.extend(2, 9);
    try expectEqual(vp.Selection.Kind.rows, v.selection.kind);
    try expectEqual(cell(4, 0), v.selection.range(.first).first);
    try expectEqual(cell(6, 16_383), v.selection.range(.first).last);
    try expectEqual(0, v.scroll_x);
}

test "enter and tab walk a multi-cell selection and wrap, or move a single cell" {
    var v = sized(1000, 700);
    defer v.deinit(std.testing.allocator);
    v.select(.span(cell(1, 1), cell(2, 2)));
    v.advance(.down);
    try expectEqual(cell(2, 1), v.selection.active);
    v.advance(.down);
    try expectEqual(cell(1, 2), v.selection.active);
    v.advance(.down);
    v.advance(.down);
    try expectEqual(cell(1, 1), v.selection.active);
    v.advance(.right);
    v.advance(.right);
    try expectEqual(cell(2, 1), v.selection.active);
    v.advance(.left);
    try expectEqual(cell(1, 2), v.selection.active);
    v.advance(.up);
    try expectEqual(cell(2, 1), v.selection.active);
    // The rectangle itself never moved.
    try expectEqual(cell(1, 1), v.selection.range(.first).first);
    try expectEqual(cell(2, 2), v.selection.range(.first).last);

    v.goTo(cell(0, 0));
    v.advance(.up);
    v.advance(.left);
    try expectEqual(cell(0, 0), v.selection.active);
    v.advance(.right);
    v.advance(.down);
    try expectEqual(cell(1, 1), v.selection.active);
}

// Honest data entry

fn expectNumber(expected: f64, text: []const u8) !void {
    const got = ed.recognize(text);
    errdefer std.debug.print("recognize(\"{s}\")\n", .{text});
    try expect(got.content == .literal and got.content.literal == .number);
    try expectEqual(expected, got.content.literal.number);
    try expect(got.kept == null);
}

fn expectText(text: []const u8, kept: ?ed.Kept) !void {
    const got = ed.recognize(text);
    errdefer std.debug.print("recognize(\"{s}\")\n", .{text});
    try expect(got.content == .literal and got.content.literal == .text);
    try expectEqualStrings(text, got.content.literal.text);
    try expectEqual(kept, got.kept);
}

test "enter after tabbing along a row returns to the column where the row began" {
    var v = sized(1000, 700);
    v.goTo(cell(4, 2));
    v.tab(.right);
    v.tab(.right);
    v.tab(.right);
    try expectEqual(cell(4, 5), v.selection.active);
    v.enter(.down);
    try expectEqual(cell(5, 2), v.selection.active);
    try expect(v.selection.isSingle());
    // The next row works the same way, and Shift+Tab is part of the run.
    v.tab(.right);
    v.tab(.right);
    v.tab(.left);
    v.enter(.down);
    try expectEqual(cell(6, 2), v.selection.active);

    // With no tabs before it, Enter just moves down.
    v.enter(.down);
    try expectEqual(cell(7, 2), v.selection.active);
    // Moving any other way ends the run.
    v.tab(.right);
    v.moveActive(1, 0);
    v.enter(.down);
    try expectEqual(cell(9, 3), v.selection.active);
    v.tab(.right);
    v.goTo(cell(0, 0));
    v.goTo(cell(8, 4));
    v.enter(.down);
    try expectEqual(cell(9, 4), v.selection.active);
    // Shift+Enter goes up from where it is.
    v.tab(.right);
    v.enter(.up);
    try expectEqual(cell(8, 5), v.selection.active);
    // On the last row there is no next row to go to.
    v.goTo(cell(vp.row_count - 1, 3));
    v.tab(.right);
    v.enter(.down);
    try expectEqual(cell(vp.row_count - 1, 3), v.selection.active);

    // Inside a multi-cell selection both keys still walk the rectangle.
    v.select(.span(cell(1, 1), cell(2, 2)));
    v.tab(.right);
    try expectEqual(cell(1, 2), v.selection.active);
    v.enter(.down);
    try expectEqual(cell(2, 2), v.selection.active);
    try expect(!v.selection.isSingle());
}

test "plain dot-decimal numbers convert" {
    try expectNumber(0, "0");
    try expectNumber(42, "42");
    try expectNumber(-17.25, "-17.25");
    try expectNumber(0.5, "0.5");
    try expectNumber(0.5, ".5");
    try expectNumber(5, "5.");
    try expectNumber(12, " 12 ");
    try expectNumber(123456789012345, "123456789012345");
    try expectNumber(1.5e20, "1.5E+20");
    try expectNumber(1e-7, "1e-7");
    try expectNumber(0.1234567890123456, "0.1234567890123456");
    try expectNumber(0.30000000000000004, "0.30000000000000004");
    try expectNumber(1.50, "1.50");
}

test "leading zeros, long identifiers and phone numbers stay exactly as typed" {
    try expectText("007", .leading_zero);
    try expectText("00", .leading_zero);
    try expectText("-007", .leading_zero);
    try expectText("0123.50", .leading_zero);
    try expectText("12345678901234567890", .long_number);
    try expectText("4111111111111111", .long_number);
    try expectText("1234567890123456", .long_number);
    try expectText("0.12345678901234567891", .long_number);
    try expectText("+15551234567", .plus_sign);
    try expectText("+5", .plus_sign);
    try expectText("555-1234", null);
    try expectText("(555) 123-4567", null);
    try expectText("+1 555 123 4567", null);
    try expectText("555.123.4567", null);
    try expectText("1,234", .grouping);
    try expectText("1,234.50", .grouping);
    try expectText("12E45", .exponent);
    try expectText("1e5", .exponent);
    try expectText("1e999999", .exponent);
    try expectText("1E+999", .long_number);
    try expectText("1.2.3", null);
    try expectText("12abc", null);
    try expectText("-", null);
    try expectText(".", null);
    try expectText("$5", null);
    try expectText("NaN", null);
    try expectText("inf", null);
    try expectText("0x10", null);
    try expectText("1_000", null);
    try expectText("   ", null);
    try expectText("  padded text ", null);
}

test "percentages, booleans and ISO dates are the only other forms that convert" {
    const pct = ed.recognize("12.5%");
    try expectEqual(0.125, pct.content.literal.number);
    try expectEqual(t.NumberFormat.percent, pct.format.?);
    try expectEqual(0.07, ed.recognize("7%").content.literal.number);
    try expectEqual(-0.5, ed.recognize("-50%").content.literal.number);
    try expectText("007%", .leading_zero);
    try expectText("%", null);
    try expectText("5 %", null);
    try expectText("12,5%", .grouping);

    try expect(ed.recognize("TRUE").content.literal.boolean);
    try expect(ed.recognize("true").content.literal.boolean);
    try expect(!ed.recognize("False").content.literal.boolean);
    try expectText("yes", null);
    try expectText("T", null);

    const date = ed.recognize("2026-03-01").content.literal.date;
    try expectEqual(2026, date.year);
    try expectEqual(3, date.month);
    try expectEqual(1, date.day);
    try expect(ed.recognize("2024-02-29").content.literal == .date);
    try expectText("2026-02-29", null);
    try expectText("2026-13-01", null);
    try expectText("2026-00-10", null);
    try expectText("0000-01-01", null);
    try expectText("2026-3-1", null);
    try expectText("03/01/2026", null);
    try expectText("2026-03-01T10:00", null);
}

test "an equals sign starts a formula and an apostrophe forces text" {
    const formula = ed.recognize("=SUM(A1:A3)");
    try expectEqualStrings("=SUM(A1:A3)", formula.content.formula);
    try expectText("=", null);
    try expect(ed.recognize("").content.literal == .blank);
    try expect(ed.recognize("'").content.literal == .blank);
    try expectEqualStrings("123", ed.recognize("'123").content.literal.text);
    try expectEqualStrings("=A1", ed.recognize("'=A1").content.literal.text);

    // Text from outside never becomes a formula, and keeps its apostrophe.
    const pasted = ed.recognizeLiteral("=SUM(A1:A3)");
    try expectEqualStrings("=SUM(A1:A3)", pasted.content.literal.text);
    try expectEqualStrings("'tis", ed.recognizeLiteral("'tis").content.literal.text);
    try expectEqual(5, ed.recognizeLiteral("5").content.literal.number);
}

test "numbers show at most fifteen digits and switch to an exponent only when they must" {
    var buf: [ed.number_text_max]u8 = undefined;
    // Added at run time: the compiler's own arithmetic is exact and would give 0.3.
    var tenth: f64 = 0.1;
    _ = &tenth;
    try expectEqualStrings("0", ed.numberText(&buf, 0, .shown));
    try expectEqualStrings("42", ed.numberText(&buf, 42, .shown));
    try expectEqualStrings("-17.25", ed.numberText(&buf, -17.25, .shown));
    try expectEqualStrings("0.3", ed.numberText(&buf, tenth + 0.2, .shown));
    try expectEqualStrings("0.30000000000000004", ed.numberText(&buf, tenth + 0.2, .exact));
    try expectEqualStrings("123456789012345", ed.numberText(&buf, 123456789012345, .shown));
    try expectEqualStrings("1E+15", ed.numberText(&buf, 1e15, .shown));
    try expectEqualStrings("1.5E+20", ed.numberText(&buf, 1.5e20, .exact));
    try expectEqualStrings("0.000001", ed.numberText(&buf, 0.000001, .shown));
    try expectEqualStrings("1E-10", ed.numberText(&buf, 1e-10, .shown));
    try expectEqualStrings("-2.5E-12", ed.numberText(&buf, -2.5e-12, .shown));
    try expectEqualStrings("0.333333333333333", ed.numberText(&buf, 1.0 / 3.0, .shown));
    try expectEqualStrings("1000000", ed.numberText(&buf, 1e6, .shown));
    try expectEqualStrings("1.7976931348623157E+308", ed.numberText(&buf, std.math.floatMax(f64), .exact));
}

test "the text offered for editing reads back as the very same cell" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const cells = [_]t.Cell{
        .{},
        .{ .content = .{ .literal = .{ .number = 0.30000000000000004 } } },
        .{ .content = .{ .literal = .{ .number = -1.5e20 } } },
        .{ .content = .{ .literal = .{ .number = 1e-12 } } },
        .{ .content = .{ .literal = .{ .number = 0.125 } }, .format = .{ .number = .percent } },
        .{ .content = .{ .literal = .{ .number = 0.07 } }, .format = .{ .number = .percent } },
        .{ .content = .{ .literal = .{ .boolean = true } } },
        .{ .content = .{ .literal = .{ .date = .{ .year = 2026, .month = 3, .day = 1 } } } },
        .{ .content = .{ .literal = .{ .text = "hello" } } },
        .{ .content = .{ .literal = .{ .text = "007" } } },
        .{ .content = .{ .literal = .{ .text = "123" } } },
        .{ .content = .{ .literal = .{ .text = "=A1" } } },
        .{ .content = .{ .literal = .{ .text = "TRUE" } } },
        .{ .content = .{ .literal = .{ .text = "'quoted" } } },
        .{ .content = .{ .literal = .{ .text = "2026-03-01" } } },
        .{ .content = .{ .formula = "=A1+1" } },
    };
    for (cells) |before| {
        const text = try ed.sourceText(arena, before);
        const again = ed.recognize(text);
        var after: t.Cell = .{ .content = again.content, .format = before.format };
        if (again.format) |format| after.format.number = format;
        errdefer std.debug.print("edit text \"{s}\"\n", .{text});
        try expect(ed.cellEql(before, after));
    }
    try expectEqualStrings("'123", try ed.sourceText(arena, cells[10]));
    try expectEqualStrings("007", try ed.sourceText(arena, cells[9]));
    try expectEqualStrings("12.5%", try ed.sourceText(arena, cells[4]));
    try expectEqualStrings("7%", try ed.sourceText(arena, cells[5]));
}

// Formulas that move

test "a copied formula shifts only its unlocked references and marks any pushed off the sheet" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try expectEqualStrings("=B3+$A2+B$1+$A$1", try ed.shiftFormula(arena, "=A2+$A1+A$1+$A$1", 1, 1));
    try expectEqualStrings("=SUM(C5:D9)*2", try ed.shiftFormula(arena, "=SUM(A1:B5)*2", 4, 2));
    try expectEqualStrings("=IF(B2>0,\"A1\",LOG10(B2))", try ed.shiftFormula(arena, "=IF(A1>0,\"A1\",LOG10(A1))", 1, 1));
    try expectEqualStrings("='My Sheet'!B1+Other!B1", try ed.shiftFormula(arena, "='My Sheet'!A1+Other!A1", 0, 1));
    try expectEqualStrings("=#REF!+A1", try ed.shiftFormula(arena, "=A1+A2", -1, 0));
    try expectEqualStrings("=#REF!", try ed.shiftFormula(arena, "=XFD1", 0, 1));
    try expectEqualStrings("=AA10", try ed.shiftFormula(arena, "=z9", 1, 1));
    try expectEqualStrings("=TRUE+1e5+ABCD1", try ed.shiftFormula(arena, "=TRUE+1e5+ABCD1", 3, 3));
    try expectEqualStrings("=A1", try ed.shiftFormula(arena, "=A1", 0, 0));
}

// Clipboard text

fn expectTable(expected: []const []const []const u8, text: []const u8) !void {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const rows = try ed.splitTsv(arena_state.allocator(), text);
    try expectEqual(expected.len, rows.len);
    for (expected, rows) |want, got| {
        try expectEqual(want.len, got.len);
        for (want, got) |a, b| try expectEqualStrings(a, b);
    }
}

test "tab-separated text keeps trailing blank cells, CRLF rows and quoted fields" {
    try expectTable(&.{ &.{ "a", "b" }, &.{ "c", "d" } }, "a\tb\nc\td\n");
    try expectTable(&.{ &.{ "a", "b" }, &.{ "c", "d" } }, "a\tb\r\nc\td\r\n");
    try expectTable(&.{ &.{ "a", "b" }, &.{ "c", "d" } }, "a\tb\rc\td");
    try expectTable(&.{ &.{ "a", "", "" }, &.{ "", "", "z" } }, "a\t\t\n\t\tz");
    try expectTable(&.{ &.{"a"}, &.{""}, &.{"b"} }, "a\n\nb\n");
    try expectTable(&.{&.{ "x", "" }}, "x\t");
    try expectTable(&.{&.{""}}, "\n");
    try expectTable(&.{}, "");
    try expectTable(&.{&.{ "line one\nline two", "say \"hi\"", "tab\there" }}, "\"line one\nline two\"\t\"say \"\"hi\"\"\"\t\"tab\there\"\n");
    try expectTable(&.{&.{ "5\" disk", "\u{6771}\u{4EAC}" }}, "5\" disk\t\u{6771}\u{4EAC}");
    try expectTable(&.{&.{"open"}}, "\"open");
}

test "a field is quoted only when it holds a tab, a line end or a leading quote, and reads back unchanged" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const fields = [_][]const u8{ "plain", "", "two\nlines", "a\tb", "\"quoted\"", "5\" disk", "cr\r\nlf", "\u{00E9}t\u{00E9}" };
    var out: std.ArrayList(u8) = .empty;
    for (fields, 0..) |field, i| {
        if (i > 0) try out.append(arena, '\t');
        try ed.appendTsvField(arena, &out, field);
    }
    try out.append(arena, '\n');
    try expect(std.mem.startsWith(u8, out.items, "plain\t\t\"two\nlines\"\t\"a\tb\"\t\"\"\"quoted\"\"\"\t5\" disk\t"));
    const rows = try ed.splitTsv(arena, out.items);
    try expectEqual(1, rows.len);
    try expectEqual(fields.len, rows[0].len);
    for (fields, rows[0]) |want, got| try expectEqualStrings(want, got);
}

// The edit itself

const Workbook = struct {
    rt: g.Runtime,
    owner: g.Owner,
    worker: g.Worker,
    grid: Grid,
    history: History,
    engine: Engine,
    closed: bool,

    fn init(self: *Workbook) !void {
        self.closed = false;
        self.rt = g.Runtime.init(std.testing.allocator);
        self.owner = try g.Owner.new(&self.rt);
        self.worker = .{ .rt = &self.rt, .gpa = std.testing.allocator, .io = std.testing.io, .limit = 1, .host = &self.rt, .wake = struct {
            fn wake(_: *anyopaque) void {}
        }.wake };
        self.grid = try Grid.init(self.owner, .{ .max_cells = 100_000, .max_cell_bytes = 8 << 20, .max_content_bytes = 8 << 20, .max_history_bytes = 64 << 20, .max_import_bytes = 1 << 16 });
        self.history = try History.init(std.testing.allocator, 64 << 20);
        self.engine = try Engine.init(self.owner, &self.worker, &self.grid);
    }

    /// Closes the document and proves nothing reactive outlives it. The
    /// engine may keep nodes of its own for as long as it lives, so the
    /// count that must reach zero is the one taken after it has gone.
    fn close(self: *Workbook) !void {
        if (self.closed) return;
        self.closed = true;
        self.engine.deinit();
        self.history.deinit();
        self.grid.deinit();
        self.owner.deinit();
        try self.rt.executor.runUntilIdle();
        try expectEqual(0, self.rt.stats.owners);
        try expectEqual(0, self.rt.stats.nodes);
        try expectEqual(0, self.rt.stats.effects);
        try expectEqual(0, self.rt.stats.guards);
        try expectEqual(0, self.rt.stats.tasks);
    }

    fn deinit(self: *Workbook) void {
        self.close() catch {};
        self.worker.deinit();
        self.rt.deinit();
    }

    fn doc(self: *Workbook) ed.Document {
        return .{ .grid = &self.grid, .history = &self.history, .engine = &self.engine };
    }

    fn at(_: *Workbook, coord: t.CellCoord) t.Address {
        return .{ .sheet = .first, .cell = coord };
    }

    /// Runs file jobs to their end and lets everything they set off settle.
    fn finish(self: *Workbook) !void {
        for (0..20_000) |_| {
            self.worker.pump();
            try self.rt.executor.runUntilIdle();
            if (self.worker.count == 0 and !self.rt.executor.hasWork()) return;
            std.testing.io.sleep(.fromMilliseconds(1), .awake) catch {};
        }
        return error.Timeout;
    }

    /// Stores typed text in a cell. A model that cannot store yet skips the test.
    fn put(self: *Workbook, coord: t.CellCoord, text: []const u8) !void {
        try self.set(coord, .{ .content = ed.recognize(text).content });
    }

    fn set(self: *Workbook, coord: t.CellCoord, after: t.Cell) !void {
        return self.setOn(.first, coord, after);
    }

    /// As `put`, on any sheet.
    fn putOn(self: *Workbook, sheet: t.SheetId, coord: t.CellCoord, text: []const u8) !void {
        try self.setOn(sheet, coord, .{ .content = ed.recognize(text).content });
    }

    fn setOn(self: *Workbook, sheet: t.SheetId, coord: t.CellCoord, after: t.Cell) !void {
        const range = t.Range.init(sheet, coord, coord);
        const address: t.Address = .{ .sheet = sheet, .cell = coord };
        _ = self.doc().submit(.{
            .changes = &.{.{ .address = address, .before = try self.grid.read(address), .after = after }},
            .selection_before = range,
            .selection_after = range,
        }) catch |err| return if (err == error.Unsupported) error.SkipZigTest else err;
    }

    fn textAt(self: *Workbook, coord: t.CellCoord) ![]const u8 {
        return self.textOn(.first, coord);
    }

    fn numberAt(self: *Workbook, coord: t.CellCoord) !f64 {
        return (try self.engine.value(self.at(coord))).number;
    }

    fn textOn(self: *Workbook, sheet: t.SheetId, coord: t.CellCoord) ![]const u8 {
        return switch ((try self.grid.read(.{ .sheet = sheet, .cell = coord })).content) {
            .formula => |source| source,
            .literal => |value| switch (value) {
                .text => |text| text,
                .blank => "",
                else => "(other)",
            },
        };
    }
};

test "free scrolling does not retarget an active edit" {
    var viewport: vp.Viewport = .{};
    var editor: ed.Editor = .{};
    const address: t.Address = .{ .sheet = .first, .cell = viewport.origin };
    try editor.begin(address);
    try viewport.scrollTo(999_999, 16_383);
    try std.testing.expectError(error.OutOfBounds, viewport.scrollTo(1_000_000, 0));
    try std.testing.expectEqual(999_999, viewport.origin.row);
    try std.testing.expectEqual(address, editor.editing.?);
    editor.cancel();
    try std.testing.expect(editor.editing == null);
}

test "scrolling to a cell puts it at the top-left, or as near as the end of the sheet allows" {
    var v = sized(1000, 700);
    defer v.deinit(std.testing.allocator);
    try v.scrollTo(500, 7);
    try expectEqual(cell(500, 7), v.origin);
    try expectEqual(vp.Hit{ .cell = cell(500, 7) }, v.hit(54, 28));
    v.scrollBy(10, 30);
    try expectEqual(cell(501, 7), v.origin);
    try v.scrollTo(999_999, 16_383);
    try expectEqual(v.maxScrollY(), v.scroll_y);
    try expect(v.origin.row < 999_999 and v.origin.col < 16_383);
    try std.testing.expectError(error.OutOfBounds, v.scrollTo(0, 16_384));
}

test "an edit left untouched keeps the cell exactly, even when its text would read back differently" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var book: Workbook = undefined;
    try book.init();
    defer book.deinit();
    const where = book.at(cell(0, 0));
    const range = t.Range.init(.first, where.cell, where.cell);
    var third: f64 = 3;
    _ = &third;
    // Each of these shows as text that does not read back as the same cell.
    const awkward = [_]t.Cell{
        .{ .content = .{ .literal = .{ .number = 1234567890123456 } } },
        .{ .content = .{ .literal = .{ .number = 1 / third } }, .format = .{ .number = .percent } },
        .{ .content = .{ .literal = .{ .err = .{ .code = .div_zero } } } },
        .{ .content = .{ .literal = .{ .number = std.math.inf(f64) } } },
    };
    for (awkward) |before| {
        const offered = try ed.sourceText(arena, before);
        const again = ed.recognize(offered);
        var reread: t.Cell = .{ .content = again.content, .format = before.format };
        if (again.format) |format| reread.format.number = format;
        try expect(!ed.cellEql(before, reread));

        // The grid here holds no such cell, so any attempt to write would show as a change.
        var editor: ed.Editor = .{};
        try editor.beginAs(where, .in_place);
        const done = try editor.commit(book.doc(), offered, offered, range, range);
        try expect(!done.changed and done.kept == null);
        try expectEqual(ed.Mode.navigating, editor.mode());
    }
    const nothing = try book.doc().undo();
    try expect(nothing == null);
}

test "text is cut for display only on a whole character" {
    try expectEqualStrings("ab", ed.prefix("ab", 5));
    try expectEqualStrings("a", ed.prefix("a\u{00E9}b", 2));
    try expectEqualStrings("a\u{00E9}", ed.prefix("a\u{00E9}b", 3));
    try expectEqualStrings("", ed.prefix("\u{6771}\u{4EAC}", 2));
    try expectEqualStrings("\u{6771}", ed.prefix("\u{6771}\u{4EAC}", 5));
}

test "free scrolling leaves the edit and the active cell alone, and cancel leaves the cell untouched" {
    var book: Workbook = undefined;
    try book.init();
    defer book.deinit();
    var v = sized(1000, 700);
    defer v.deinit(std.testing.allocator);
    var editor: ed.Editor = .{};
    try expectEqual(ed.Mode.navigating, editor.mode());

    const at: t.Address = .{ .sheet = .first, .cell = v.selection.active };
    try editor.begin(at);
    try expectEqual(ed.Mode.editing, editor.mode());
    try std.testing.expectError(error.AlreadyEditing, editor.beginAs(at, .in_place));

    v.scrollToPx(1e15, 1e15);
    try expectEqual(at, editor.editing.?);
    try expectEqual(at.cell, v.selection.active);

    editor.cancel();
    try expectEqual(ed.Mode.navigating, editor.mode());
    try expect((try book.grid.read(at)).content.literal == .blank);
    const range = v.selection.range(.first);
    try std.testing.expectError(error.NotEditing, editor.commit(book.doc(), "5", null, range, range));
}

test "committing text that changes nothing ends the edit without an undo step" {
    var book: Workbook = undefined;
    try book.init();
    defer book.deinit();
    var editor: ed.Editor = .{};
    const at: t.Address = .{ .sheet = .first, .cell = cell(3, 3) };
    const range = t.Range.init(.first, at.cell, at.cell);
    try editor.beginAs(at, .in_place);
    const done = try editor.commit(book.doc(), "", null, range, range);
    try expect(!done.changed);
    try expectEqual(ed.Mode.navigating, editor.mode());
    const nothing = try book.doc().undo();
    try expect(nothing == null);
}

test "a refused commit keeps the edit open and says why in plain words" {
    var book: Workbook = undefined;
    try book.init();
    defer book.deinit();
    // A history with no room refuses every step.
    book.history.deinit();
    book.history = try History.init(std.testing.allocator, 0);
    var editor: ed.Editor = .{};
    const at: t.Address = .{ .sheet = .first, .cell = cell(0, 0) };
    const range = t.Range.init(.first, at.cell, at.cell);
    try editor.begin(at);
    try std.testing.expectError(error.HistoryLimit, editor.commit(book.doc(), "007", null, range, range));
    try expectEqual(ed.Mode.editing, editor.mode());
    try expect((try book.grid.read(at)).content.literal == .blank);

    var buf: [200]u8 = undefined;
    try expectEqualStrings("Edit was not applied: it is too large to undo. Nothing was changed.", ed.refusal(&buf, "Edit", error.HistoryLimit));
    try expectEqualStrings("Paste was not applied: the workbook is full. Nothing was changed.", ed.refusal(&buf, "Paste", error.CellLimit));
}

// Copy, cut and paste

test "a paste finds each copied cell in one forward pass, however many rows there are" {
    // 50,000 rows of three columns with the middle one blank, as a copied table has gaps.
    const rows = 50_000;
    const offsets = try std.testing.allocator.alloc(u64, rows * 2);
    defer std.testing.allocator.free(offsets);
    for (0..rows) |r| {
        offsets[2 * r] = r * 3;
        offsets[2 * r + 1] = r * 3 + 2;
    }
    var walker: view.ClipWalker = .{ .offsets = offsets, .cols = 3 };
    // Two copies down and two across, the way a tiled paste asks.
    for (0..2 * rows) |r| {
        for (0..6) |col| {
            const found = walker.find(r % rows, col % 3);
            if (col % 3 == 1) {
                try expect(found == null);
            } else {
                try expectEqual((r % rows) * 2 + col % 3 / 2, found.?);
            }
        }
    }
    // Each entry is passed a few times per copy, never once per row.
    try expect(walker.steps <= 8 * offsets.len);
}

const Sheet = struct {
    book: Workbook,
    gv: view.GridView,

    fn init(self: *Sheet) !void {
        try self.book.init();
        self.gv = try view.GridView.init(self.book.owner, &self.book.grid, &self.book.history, &self.book.engine);
    }

    fn deinit(self: *Sheet) void {
        self.gv.deinit();
        self.book.deinit();
    }

    fn select(self: *Sheet, from: t.CellCoord, to: t.CellCoord) void {
        self.gv.viewport.select(.span(from, to));
    }

    /// Cuts `from`..`to` and pastes it with its top-left cell at `onto`.
    fn move(self: *Sheet, from: t.CellCoord, to: t.CellCoord, onto: t.CellCoord) !void {
        self.select(from, to);
        try self.gv.snapshotSelection(true);
        self.select(onto, onto);
        try self.gv.pasteOwn(false);
    }

    fn notice(self: *Sheet) []const u8 {
        return self.gv.notice.buf[0..self.gv.notice.len];
    }
};

test "cells edited after a cut are not deleted by the paste" {
    var sheet: Sheet = undefined;
    try sheet.init();
    defer sheet.deinit();
    try sheet.book.put(cell(0, 0), "old");
    sheet.select(cell(0, 0), cell(0, 0));
    try sheet.gv.snapshotSelection(true);
    try expect(sheet.gv.hasPendingCut());

    // The cell changes behind the view's back, as an import or another window would do it.
    try sheet.book.put(cell(0, 0), "new");
    sheet.select(cell(0, 1), cell(0, 1));
    try std.testing.expectError(error.CutChanged, sheet.gv.pasteOwn(false));
    try expectEqualStrings("new", try sheet.book.textAt(cell(0, 0)));
    try expectEqualStrings("", try sheet.book.textAt(cell(0, 1)));
    try expect(!sheet.gv.hasPendingCut());
    try std.testing.expectError(error.NothingCopied, sheet.gv.pasteOwn(false));
}

test "any change made through the view ends a pending cut" {
    var sheet: Sheet = undefined;
    try sheet.init();
    defer sheet.deinit();
    try sheet.book.put(cell(0, 0), "old");
    try sheet.book.put(cell(5, 5), "other");
    sheet.select(cell(0, 0), cell(0, 0));
    try sheet.gv.snapshotSelection(true);
    sheet.select(cell(5, 5), cell(5, 5));
    sheet.gv.clearContents();
    try expect(!sheet.gv.hasPendingCut());
    try expectEqualStrings("old", try sheet.book.textAt(cell(0, 0)));

    // A copy is a picture of what was there, so it outlives later changes.
    sheet.select(cell(0, 0), cell(0, 0));
    try sheet.gv.snapshotSelection(false);
    sheet.gv.clearContents();
    sheet.select(cell(1, 0), cell(1, 0));
    try sheet.gv.pasteOwn(false);
    try expectEqualStrings("old", try sheet.book.textAt(cell(1, 0)));
}

test "a cut and paste moves the cells in one undo step" {
    var sheet: Sheet = undefined;
    try sheet.init();
    defer sheet.deinit();
    try sheet.book.put(cell(0, 0), "left");
    try sheet.book.put(cell(0, 1), "=A1");
    sheet.select(cell(0, 0), cell(0, 1));
    try sheet.gv.snapshotSelection(true);
    sheet.select(cell(3, 1), cell(3, 1));
    try sheet.gv.pasteOwn(false);
    try expectEqualStrings("", try sheet.book.textAt(cell(0, 0)));
    try expectEqualStrings("", try sheet.book.textAt(cell(0, 1)));
    try expectEqualStrings("left", try sheet.book.textAt(cell(3, 1)));
    try expectEqualStrings("=B4", try sheet.book.textAt(cell(3, 2)));
    try expect(!sheet.gv.hasPendingCut());
    try expectEqual(cell(3, 1), sheet.gv.viewport.selection.range(.first).first);
    try expectEqual(cell(3, 2), sheet.gv.viewport.selection.range(.first).last);

    const undone = (try sheet.book.doc().undo()).?.delta;
    try expectEqual(4, undone.changes.len);
    try expectEqualStrings("left", try sheet.book.textAt(cell(0, 0)));
    try expectEqualStrings("", try sheet.book.textAt(cell(3, 1)));
}

// A cut is a move, and a move changes no formula's meaning

test "a cut formula keeps its references when it is pasted somewhere else" {
    var sheet: Sheet = undefined;
    try sheet.init();
    defer sheet.deinit();
    try sheet.book.put(cell(0, 0), "21");
    try sheet.book.put(cell(0, 1), "=A1");
    try sheet.book.put(cell(1, 1), "=$A1+A$1");
    try sheet.move(cell(0, 1), cell(1, 1), cell(4, 3));
    // A copy would have made these =C5 and =$A6+C$1.
    try expectEqualStrings("=A1", try sheet.book.textAt(cell(4, 3)));
    try expectEqualStrings("=$A1+A$1", try sheet.book.textAt(cell(5, 3)));
    try expectEqual(21, try sheet.book.numberAt(cell(4, 3)));
    try expectEqual(42, try sheet.book.numberAt(cell(5, 3)));
    try expectEqualStrings("", try sheet.book.textAt(cell(0, 1)));

    _ = (try sheet.book.doc().undo()).?;
    try expectEqualStrings("=A1", try sheet.book.textAt(cell(0, 1)));
    try expectEqualStrings("=$A1+A$1", try sheet.book.textAt(cell(1, 1)));
    try expectEqualStrings("", try sheet.book.textAt(cell(4, 3)));
}

test "moving an input retargets every formula that read it, and one undo puts it all back" {
    var sheet: Sheet = undefined;
    try sheet.init();
    defer sheet.deinit();
    try sheet.book.put(cell(0, 0), "21");
    try sheet.book.put(cell(0, 2), "=A1*2");
    try sheet.book.put(cell(1, 2), "=$A$1+B1");
    try sheet.book.put(cell(2, 2), "=\"A1\"&A2");
    try expectEqual(42, try sheet.book.numberAt(cell(0, 2)));

    try sheet.move(cell(0, 0), cell(0, 0), cell(8, 1));
    try expectEqualStrings("", try sheet.book.textAt(cell(0, 0)));
    try expectEqual(21, (try sheet.book.grid.read(sheet.book.at(cell(8, 1)))).content.literal.number);
    try expectEqualStrings("=B9*2", try sheet.book.textAt(cell(0, 2)));
    // A dollar sign locks a reference against copying. The cell it means still moved.
    try expectEqualStrings("=$B$9+B1", try sheet.book.textAt(cell(1, 2)));
    // Quoted text that looks like a cell, and a reference to a cell that stayed, are left alone.
    try expectEqualStrings("=\"A1\"&A2", try sheet.book.textAt(cell(2, 2)));
    try expectEqual(42, try sheet.book.numberAt(cell(0, 2)));
    try expectEqual(21, try sheet.book.numberAt(cell(1, 2)));

    // The paste, the emptied source and both rewritten formulas are one step.
    const undone = (try sheet.book.doc().undo()).?.delta;
    try expectEqual(4, undone.changes.len);
    try expectEqual(21, (try sheet.book.grid.read(sheet.book.at(cell(0, 0)))).content.literal.number);
    try expectEqualStrings("", try sheet.book.textAt(cell(8, 1)));
    try expectEqualStrings("=A1*2", try sheet.book.textAt(cell(0, 2)));
    try expectEqualStrings("=$A$1+B1", try sheet.book.textAt(cell(1, 2)));
    try expectEqual(42, try sheet.book.numberAt(cell(0, 2)));

    _ = (try sheet.book.doc().redo()).?;
    try expectEqualStrings("=B9*2", try sheet.book.textAt(cell(0, 2)));
    try expectEqual(42, try sheet.book.numberAt(cell(0, 2)));
}

test "a range follows a move only when all of it moved" {
    var sheet: Sheet = undefined;
    try sheet.init();
    defer sheet.deinit();
    for (0..5) |row| try sheet.book.put(cell(@intCast(row), 0), "10");
    try sheet.book.put(cell(0, 4), "=SUM(A1:A3)");
    try sheet.book.put(cell(1, 4), "=SUM(A1:A5)");
    try sheet.book.put(cell(2, 4), "=SUM(a3:A1)+A2");
    // Inside the moved block, a formula that reads its own block moves with it.
    try sheet.book.put(cell(2, 0), "=A1+A2");

    try sheet.move(cell(0, 0), cell(2, 0), cell(0, 2));
    try expectEqualStrings("=SUM(C1:C3)", try sheet.book.textAt(cell(0, 4)));
    // Only part of this range moved, so it still names the cells it named.
    try expectEqualStrings("=SUM(A1:A5)", try sheet.book.textAt(cell(1, 4)));
    try expectEqualStrings("=SUM(C3:C1)+C2", try sheet.book.textAt(cell(2, 4)));
    try expectEqualStrings("=C1+C2", try sheet.book.textAt(cell(2, 2)));
    try expectEqual(40, try sheet.book.numberAt(cell(0, 4)));
    try expectEqual(20, try sheet.book.numberAt(cell(1, 4)));

    _ = (try sheet.book.doc().undo()).?;
    try expectEqualStrings("=SUM(A1:A3)", try sheet.book.textAt(cell(0, 4)));
    try expectEqualStrings("=SUM(a3:A1)+A2", try sheet.book.textAt(cell(2, 4)));
    try expectEqualStrings("=A1+A2", try sheet.book.textAt(cell(2, 0)));
    try expectEqualStrings("", try sheet.book.textAt(cell(0, 2)));
}

test "a move on one sheet leaves references to other sheets alone and is followed from them" {
    var sheet: Sheet = undefined;
    try sheet.init();
    defer sheet.deinit();
    const other = try sheet.book.grid.addSheetNamed("Other Data");
    try sheet.book.put(cell(0, 0), "5");
    try sheet.book.put(cell(0, 3), "='Other Data'!A1+A1");
    try sheet.book.putOn(other, cell(0, 0), "7");
    // The other sheet's own A1, which did not move.
    try sheet.book.putOn(other, cell(0, 1), "=A1+1");
    try sheet.book.putOn(other, cell(1, 1), "=Sheet1!A1+A1");
    try sheet.book.putOn(other, cell(2, 1), "=SUM(sheet1!A1:A1)");

    try sheet.move(cell(0, 0), cell(0, 0), cell(8, 1));
    try expectEqualStrings("='Other Data'!A1+B9", try sheet.book.textAt(cell(0, 3)));
    try expectEqualStrings("=A1+1", try sheet.book.textOn(other, cell(0, 1)));
    try expectEqualStrings("=Sheet1!B9+A1", try sheet.book.textOn(other, cell(1, 1)));
    try expectEqualStrings("=SUM(sheet1!B9:B9)", try sheet.book.textOn(other, cell(2, 1)));
    try expectEqual(12, try sheet.book.numberAt(cell(0, 3)));
    try expectEqual(12, (try sheet.book.engine.value(.{ .sheet = other, .cell = cell(1, 1) })).number);

    _ = (try sheet.book.doc().undo()).?;
    try expectEqualStrings("='Other Data'!A1+A1", try sheet.book.textAt(cell(0, 3)));
    try expectEqualStrings("=Sheet1!A1+A1", try sheet.book.textOn(other, cell(1, 1)));
    try expectEqualStrings("=SUM(sheet1!A1:A1)", try sheet.book.textOn(other, cell(2, 1)));
    try expectEqual(12, (try sheet.book.engine.value(.{ .sheet = other, .cell = cell(1, 1) })).number);
}

test "a move is refused whole when it would rebind a sheet name that now means something else" {
    var sheet: Sheet = undefined;
    try sheet.init();
    defer sheet.deinit();
    const data = try sheet.book.grid.addSheetNamed("Data");
    try sheet.book.putOn(data, cell(0, 0), "100");
    try sheet.book.put(cell(0, 0), "5");
    try sheet.book.put(cell(0, 2), "=A1+Data!A1");
    try sheet.book.put(cell(5, 5), "=Later!A1+1");
    try expectEqual(105, try sheet.book.numberAt(cell(0, 2)));

    // While every name still means the sheet it was bound to, the move goes through.
    try sheet.move(cell(0, 0), cell(0, 0), cell(8, 1));
    try expectEqualStrings("=B9+Data!A1", try sheet.book.textAt(cell(0, 2)));
    _ = (try sheet.book.doc().undo()).?;
    try expectEqual(105, try sheet.book.numberAt(cell(0, 2)));

    // The sheet is renamed and another takes its old name. C1 still reads the first one.
    try sheet.book.grid.renameSheet(data, "Archive");
    const impostor = try sheet.book.grid.addSheetNamed("Data");
    try sheet.book.putOn(impostor, cell(0, 0), "-1");
    try expectEqual(105, try sheet.book.numberAt(cell(0, 2)));

    // Rewriting C1 would store it again and bind "Data" to the newcomer. Refused, with nothing changed.
    sheet.select(cell(0, 0), cell(0, 0));
    try sheet.gv.snapshotSelection(true);
    sheet.select(cell(8, 1), cell(8, 1));
    try std.testing.expectError(error.StaleSheetName, sheet.gv.pasteOwn(false));
    try expectEqualStrings("=A1+Data!A1", try sheet.book.textAt(cell(0, 2)));
    try expectEqualStrings("", try sheet.book.textAt(cell(8, 1)));
    try expectEqual(105, try sheet.book.numberAt(cell(0, 2)));
    try expect(sheet.gv.hasPendingCut());
    // So is moving the formula itself, and pasting a cut over it.
    try std.testing.expectError(error.StaleSheetName, sheet.move(cell(0, 2), cell(0, 2), cell(3, 3)));
    try std.testing.expectError(error.StaleSheetName, sheet.move(cell(9, 9), cell(9, 9), cell(0, 2)));
    try expectEqual(105, try sheet.book.numberAt(cell(0, 2)));
    var buf: [240]u8 = undefined;
    try expect(std.mem.indexOf(u8, ed.refusal(&buf, "Paste", error.StaleSheetName), "names a sheet by a name that now means something else") != null);

    // A name that found no sheet when it was typed must not start to resolve because the formula moved.
    _ = try sheet.book.grid.addSheetNamed("Later");
    try std.testing.expectError(error.StaleSheetName, sheet.move(cell(5, 5), cell(5, 5), cell(6, 6)));
    try expectEqualStrings("=Later!A1+1", try sheet.book.textAt(cell(5, 5)));
    // A move that touches none of those formulas is unaffected.
    try sheet.book.put(cell(20, 0), "x");
    try sheet.move(cell(20, 0), cell(20, 0), cell(21, 0));
    try expectEqualStrings("x", try sheet.book.textAt(cell(21, 0)));
}

test "a formula is retargeted by reference, never by a function or sheet name that looks like one" {
    var book: Workbook = undefined;
    try book.init();
    defer book.deinit();
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const ab1 = try book.grid.addSheetNamed("AB1");
    const move: ed.Move = .{ .from = t.Range.init(.first, cell(0, 0), cell(1, 1)), .d_row = 10, .d_col = 2 };
    const cases = [_][2][]const u8{
        .{ "=A1", "=C11" },
        .{ "=a1+$B$2*B$1", "=C11+$D$12*D$11" },
        .{ "=SUM(A1:B2,A1:C2,C1)", "=SUM(C11:D12,A1:C2,C1)" },
        // LOG10 is a function here and AB1 a sheet: neither is the cell of that name.
        .{ "=LOG10(A2)", "=LOG10(C12)" },
        .{ "=AB1!A1+A1", "=AB1!A1+C11" },
        .{ "=Sheet1!A1+'Sheet1'!B2", "=Sheet1!C11+'Sheet1'!D12" },
        .{ "=\"A1\"&A1", "=\"A1\"&C11" },
        .{ "=C3+1", "=C3+1" },
        // What cannot be read is still followed where a reference is plain.
        .{ "=SUM(A1,", "=SUM(C11," },
    };
    for (cases) |case| {
        try expectEqualStrings(case[1], try ed.retargetFormula(arena, case[0], .first, &.{}, &book.grid, move));
    }
    // The same text on another sheet means that sheet's own cells.
    try expectEqualStrings("=A1+Sheet1!C11", try ed.retargetFormula(arena, "=A1+Sheet1!A1", ab1, &.{}, &book.grid, move));
    // A name bound when the formula was stored wins over what the name means now.
    try expectEqualStrings("=Gone!C11", try ed.retargetFormula(arena, "=Gone!A1", ab1, &.{.first}, &book.grid, move));
    try expectEqualStrings("=Gone!A1", try ed.retargetFormula(arena, "=Gone!A1", ab1, &.{}, &book.grid, move));
    // A name that found no sheet when the formula was stored stays unbound, whatever is called that now.
    try expectEqualStrings("=Sheet1!A1+A1", try ed.retargetFormula(arena, "=Sheet1!A1+A1", ab1, &.{@fromBackingInt(0)}, &book.grid, move));
    // Leading zeros name the same cell, as the formula parser reads them.
    try expectEqualStrings("=C11*2+D12", try ed.retargetFormula(arena, "=A00000001*2+B0000000000002", .first, &.{}, &book.grid, move));
    try expectEqualStrings("=A00000004", try ed.retargetFormula(arena, "=A00000004", .first, &.{}, &book.grid, move));
    // Untouched text comes back as the same slice, so a caller can tell nothing changed.
    const same = "=C3+1";
    try expect((try ed.retargetFormula(arena, same, .first, &.{}, &book.grid, move)).ptr == same.ptr);
    // A copy leaves a sheet's name alone too, even one spelled like a cell.
    try expectEqualStrings("=AB1!B2+B2", try ed.shiftFormula(arena, "=AB1!A1+A1", 1, 1));
}

test "a copy pasted over a larger selection fills it with whole copies and shifts each formula" {
    var sheet: Sheet = undefined;
    try sheet.init();
    defer sheet.deinit();
    try sheet.book.put(cell(0, 0), "=B1*$C$1");
    sheet.select(cell(0, 0), cell(0, 0));
    try sheet.gv.snapshotSelection(false);
    sheet.select(cell(1, 0), cell(3, 1));
    try sheet.gv.pasteOwn(false);
    try expectEqualStrings("=B2*$C$1", try sheet.book.textAt(cell(1, 0)));
    try expectEqualStrings("=C4*$C$1", try sheet.book.textAt(cell(3, 1)));
    try expectEqualStrings("=B1*$C$1", try sheet.book.textAt(cell(0, 0)));
}

test "text from another application lands where the paste was asked for and never as a formula" {
    var sheet: Sheet = undefined;
    try sheet.init();
    defer sheet.deinit();
    try sheet.book.put(cell(9, 9), "probe");
    // The selection has moved on by the time the text arrives.
    sheet.select(cell(20, 20), cell(20, 20));
    const asked = t.Range.init(.first, cell(2, 2), cell(2, 2));
    try sheet.gv.pasteForeign("=SUM(A1:A3)\t007\r\n12.5%\t\r\n", asked);
    try expectEqualStrings("=SUM(A1:A3)", (try sheet.book.grid.read(sheet.book.at(cell(2, 2)))).content.literal.text);
    try expectEqualStrings("007", try sheet.book.textAt(cell(2, 3)));
    const percent = try sheet.book.grid.read(sheet.book.at(cell(3, 2)));
    try expectEqual(0.125, percent.content.literal.number);
    try expectEqual(t.NumberFormat.percent, percent.format.number);
    try expectEqualStrings("", try sheet.book.textAt(cell(20, 20)));
    try expectEqual(cell(2, 2), sheet.gv.viewport.selection.range(.first).first);
    try expectEqual(cell(3, 3), sheet.gv.viewport.selection.range(.first).last);

    // A paste that would run off the sheet is refused whole.
    const corner = t.Range.init(.first, cell(999_999, 16_383), cell(999_999, 16_383));
    try std.testing.expectError(error.OutOfBounds, sheet.gv.pasteForeign("a\tb\n", corner));
}

// What a cell shows

test "values display by their number format without changing the stored number" {
    var buf: [view.display_max]u8 = undefined;
    const number: t.Value = .{ .number = 1234567.891 };
    try expectEqualStrings("1234567.891", view.displayText(&buf, number, .{}));
    try expectEqualStrings("1234567.89", view.displayText(&buf, number, .{ .number = .decimal }));
    try expectEqualStrings("1,234,567.89", view.displayText(&buf, number, .{ .number = .thousands }));
    try expectEqualStrings("1,234,568", view.displayText(&buf, number, .{ .number = .thousands, .decimals = 0 }));
    try expectEqualStrings("$1,234,567.89", view.displayText(&buf, number, .{ .number = .currency }));
    try expectEqualStrings("-$5.50", view.displayText(&buf, .{ .number = -5.5 }, .{ .number = .currency }));
    try expectEqualStrings("EUR 5.50", view.displayText(&buf, .{ .number = 5.5 }, .{ .number = .currency, .currency = "EUR".* }));
    try expectEqualStrings("12.5%", view.displayText(&buf, .{ .number = 0.125 }, .{ .number = .percent }));
    try expectEqualStrings("7%", view.displayText(&buf, .{ .number = 0.07 }, .{ .number = .percent }));
    try expectEqualStrings("7.00%", view.displayText(&buf, .{ .number = 0.07 }, .{ .number = .percent, .decimals = 2 }));
    try expectEqualStrings("2026-03-01", view.displayText(&buf, .{ .number = 46082 }, .{ .number = .date }));
    try expectEqualStrings("1900-01-01", view.displayText(&buf, .{ .number = 2 }, .{ .number = .date }));
    try expectEqualStrings("18:00:00", view.displayText(&buf, .{ .number = 0.75 }, .{ .number = .time }));
    try expectEqualStrings("-0.01", view.displayText(&buf, .{ .number = -0.005 }, .{ .number = .decimal }));
    try expectEqualStrings("0.00", view.displayText(&buf, .{ .number = -0.001 }, .{ .number = .decimal }));
    try expectEqualStrings("999.00", view.displayText(&buf, .{ .number = 999 }, .{ .number = .thousands }));
    try expectEqualStrings("-1,000.00", view.displayText(&buf, .{ .number = -1000 }, .{ .number = .thousands }));

    try expectEqualStrings("TRUE", view.displayText(&buf, .{ .boolean = true }, .{}));
    try expectEqualStrings("2026-03-01", view.displayText(&buf, .{ .date = .{ .year = 2026, .month = 3, .day = 1 } }, .{}));
    try expectEqualStrings("#DIV/0!", view.displayText(&buf, .{ .err = .{ .code = .div_zero } }, .{}));
    try expectEqualStrings("007", view.displayText(&buf, .{ .text = "007" }, .{ .number = .currency }));
    try expectEqualStrings("", view.displayText(&buf, .blank, .{ .number = .percent }));
    // A number too large for the format falls back to the general form rather than being cut.
    try expectEqualStrings("1E+300", view.displayText(&buf, .{ .number = 1e300 }, .{ .number = .thousands }));
}

test "a whole column and the whole sheet are totalled exactly, with no limit on their size" {
    var sheet: Sheet = undefined;
    try sheet.init();
    defer sheet.deinit();
    try sheet.book.put(cell(0, 1), "1");
    try sheet.book.put(cell(1, 1), "2.5");
    try sheet.book.put(cell(2, 1), "label");
    try sheet.book.put(cell(3, 1), "TRUE");
    try sheet.book.put(cell(999_999, 1), "=B1+B2");
    try sheet.book.put(cell(500_000, 7), "100");

    // Clicking the header of column B.
    sheet.gv.viewport.select(.columns(1, 1));
    var totals = sheet.gv.selectionTotals();
    try expectEqual(1_000_000, totals.cells);
    try expectEqual(7, totals.sum);
    // Count in the status bar is the cells that hold a number.
    try expectEqual(3, totals.numbers);
    try expectEqual(5, totals.filled);
    try expectEqual(7.0 / 3.0, totals.average.?);
    try expect(totals.failed == null and !totals.has_error);

    // Ctrl+A.
    sheet.gv.viewport.select(.all(cell(0, 0)));
    totals = sheet.gv.selectionTotals();
    try expectEqual(16_384_000_000, totals.cells);
    try expectEqual(107, totals.sum);
    try expectEqual(4, totals.numbers);

    // An empty column has a size and nothing to average.
    sheet.gv.viewport.select(.columns(3, 3));
    totals = sheet.gv.selectionTotals();
    try expectEqual(0, totals.numbers);
    try expect(totals.average == null);

    // A cell showing an error is counted, left out of the sum, and flagged.
    try sheet.book.put(cell(5, 1), "=1/0");
    sheet.gv.viewport.select(.columns(1, 1));
    totals = sheet.gv.selectionTotals();
    try expect(totals.has_error);
    try expectEqual(7, totals.sum);
    try expectEqual(6, totals.filled);
}

test "delete and formatting on a whole column touch only the cells that hold something" {
    var sheet: Sheet = undefined;
    try sheet.init();
    defer sheet.deinit();
    try sheet.book.put(cell(0, 1), "1");
    try sheet.book.put(cell(700_000, 1), "far");
    try sheet.book.put(cell(3, 2), "beside");

    // A million-cell column: the two filled cells go bold, and the notice says only they did.
    sheet.gv.viewport.select(.columns(1, 1));
    sheet.gv.setStyle(.bold, true);
    try expect((try sheet.book.grid.read(sheet.book.at(cell(0, 1)))).format.style.bold);
    try expect((try sheet.book.grid.read(sheet.book.at(cell(700_000, 1)))).format.style.bold);
    try expect(!(try sheet.book.grid.read(sheet.book.at(cell(3, 2)))).format.style.bold);
    try expectEqual(3, sheet.book.grid.cellCount());
    try expect(std.mem.indexOf(u8, sheet.notice(), "Formatted the 2 filled cells") != null);

    // Delete empties them in one step and keeps the format.
    sheet.gv.clearContents();
    try expectEqualStrings("", try sheet.book.textAt(cell(0, 1)));
    try expectEqualStrings("", try sheet.book.textAt(cell(700_000, 1)));
    try expect((try sheet.book.grid.read(sheet.book.at(cell(700_000, 1)))).format.style.bold);
    try expectEqualStrings("beside", try sheet.book.textAt(cell(3, 2)));
    try expectEqualStrings("", sheet.notice());
    try expectEqual(2, (try sheet.book.doc().undo()).?.delta.changes.len);
    try expectEqualStrings("far", try sheet.book.textAt(cell(700_000, 1)));

    // The whole sheet takes Delete too.
    sheet.gv.viewport.select(.all(cell(0, 0)));
    sheet.gv.clearContents();
    try expectEqualStrings("", try sheet.book.textAt(cell(3, 2)));
    try expectEqualStrings("", try sheet.book.textAt(cell(0, 1)));

    // A whole row, by its header or typed as A6:XFD6, is formatted the same sparse way:
    // no empty cell is given a format of its own.
    try sheet.book.put(cell(5, 0), "row");
    const held = sheet.book.grid.cellCount();
    sheet.gv.viewport.select(.rows(5, 5));
    sheet.gv.setStyle(.underline, true);
    sheet.select(cell(5, 0), cell(5, 16_383));
    sheet.gv.setStyle(.bold, true);
    try expectEqual(held, sheet.book.grid.cellCount());
    const row = (try sheet.book.grid.read(sheet.book.at(cell(5, 0)))).format.style;
    try expect(row.underline and row.bold);
    try expect(std.mem.indexOf(u8, sheet.notice(), "Formatted the 1 filled cells") != null);
    // So is a column typed as F1:F1000000 rather than picked by its header.
    try sheet.book.put(cell(0, 5), "col");
    sheet.select(cell(0, 5), cell(999_999, 5));
    sheet.gv.setStyle(.italic, true);
    try expectEqual(held + 1, sheet.book.grid.cellCount());
    try expect((try sheet.book.grid.read(sheet.book.at(cell(0, 5)))).format.style.italic);
    try expect(!(try sheet.book.grid.read(sheet.book.at(cell(5, 0)))).format.style.italic);

    // A selection small enough to format cell by cell still formats its empty cells.
    sheet.select(cell(10, 0), cell(11, 1));
    sheet.gv.setStyle(.italic, true);
    try expect((try sheet.book.grid.read(sheet.book.at(cell(11, 1)))).format.style.italic);
    try expectEqualStrings("", sheet.notice());
}

test "a large paste does not stay in memory once it is done" {
    var sheet: Sheet = undefined;
    try sheet.init();
    defer sheet.deinit();
    // 60,000 one-digit rows: megabytes of changes while the paste is being put together.
    const text = try std.testing.allocator.alloc(u8, 120_000);
    defer std.testing.allocator.free(text);
    for (0..60_000) |i| text[2 * i ..][0..2].* = "7\n".*;
    try sheet.gv.pasteForeign(text, t.Range.init(.first, cell(0, 0), cell(0, 0)));
    try expectEqual(60_000, sheet.book.grid.cellCount());
    try expect(sheet.gv.scratch.queryCapacity() <= 64 * 1024);

    sheet.gv.viewport.select(.columns(0, 0));
    sheet.gv.clearContents();
    try expectEqual(0, sheet.book.grid.cellCount());
    try expect(sheet.gv.scratch.queryCapacity() <= 64 * 1024);
}

// Saying what really happened

test "a formula that cannot be read says so, and is never called a value of the wrong type" {
    var sheet: Sheet = undefined;
    try sheet.init();
    defer sheet.deinit();
    try sheet.book.put(cell(0, 0), "=SUM(1,");
    try sheet.book.put(cell(1, 0), "=(1+2");
    try sheet.book.put(cell(2, 0), "=\"text\"*2");
    try sheet.book.put(cell(3, 0), "=1/0");
    try sheet.book.put(cell(4, 0), "=A4+1");
    try sheet.book.put(cell(5, 0), "plain");

    var buf: [320]u8 = undefined;
    var note = sheet.gv.errorNote(&buf, cell(0, 0)).?;
    try expectEqualStrings("#VALUE!  This formula could not be read: a value, cell or function is missing.", note);
    try expect(std.mem.indexOf(u8, note, "wrong type") == null);
    note = sheet.gv.errorNote(&buf, cell(1, 0)).?;
    try expectEqualStrings("#VALUE!  This formula could not be read: a closing parenthesis is missing.", note);
    // A formula that reads fine and then meets the wrong type is still told so.
    note = sheet.gv.errorNote(&buf, cell(2, 0)).?;
    try expectEqualStrings("#VALUE!  A value has the wrong type for this calculation.", note);
    note = sheet.gv.errorNote(&buf, cell(3, 0)).?;
    try expect(std.mem.startsWith(u8, note, "#DIV/0!  The divisor is zero"));
    // An error carried in from another cell names where it began.
    note = sheet.gv.errorNote(&buf, cell(4, 0)).?;
    try expect(std.mem.endsWith(u8, note, "It starts in cell A4."));
    try expect(sheet.gv.errorNote(&buf, cell(5, 0)) == null);
    try expect(sheet.gv.errorNote(&buf, cell(9, 9)) == null);

    // Every way the parser can refuse has plain words, not an error's name.
    for ([_]anyerror{
        error.ExpectedClosingParen, error.ExpectedExpression, error.UnexpectedToken,        error.InvalidToken,
        error.InvalidNumber,        error.NumberOutOfRange,   error.UnterminatedQuote,      error.BareDate,
        error.NestingLimit,         error.FormulaTooDeep,     error.ExpectedSheetSeparator, error.ExpectedSheetName,
        error.InvalidReference,     error.ExpectedReference,  error.OutOfBounds,            error.InvalidUtf8,
        error.Unsupported,
    }) |err| {
        try expect(std.mem.indexOfScalar(u8, ed.syntaxMessage(err), ' ') != null);
    }
}

test "the view says when history dropped old steps to make room for a new one" {
    var sheet: Sheet = undefined;
    try sheet.init();
    defer sheet.deinit();
    const a1 = t.Range.init(.first, cell(0, 0), cell(0, 0));
    try sheet.gv.pasteForeign("first", a1);
    try expectEqualStrings("", sheet.notice());
    // Room for one such step and a half, so the next one pushes this one out.
    const one = sheet.book.history.retainedBytes();
    sheet.book.history.deinit();
    sheet.book.history = try History.init(std.testing.allocator, one + one / 2);
    try sheet.gv.pasteForeign("again", a1);
    try expectEqualStrings("", sheet.notice());

    try sheet.gv.pasteForeign("third", a1);
    try expectEqual(1, sheet.book.history.droppedSteps());
    try expectEqualStrings("Undo history is full: the oldest 1 step was dropped to make room and can no longer be undone.", sheet.notice());
    try expectEqualStrings("third", try sheet.book.textAt(cell(0, 0)));
    // Said once. A step that drops nothing more is quiet again.
    sheet.select(cell(0, 0), cell(0, 0));
    sheet.gv.setStyle(.bold, true);
    try expectEqual(2, sheet.book.history.droppedSteps());
    try expect(std.mem.startsWith(u8, sheet.notice(), "Undo history is full: the oldest 1 step was"));
    sheet.gv.setStyle(.bold, true);
    try expectEqualStrings("", sheet.notice());
}

const Watcher = struct {
    book: *Workbook,
    fail: bool = false,
    runs: usize = 0,

    fn watch(self: *Watcher) anyerror!void {
        _ = try self.book.engine.value(self.book.at(cell(0, 0)));
        self.runs += 1;
        if (self.fail) return error.WatcherFailed;
    }
};

test "a step that is in but whose readers failed is reported as applied, not as refused" {
    var sheet: Sheet = undefined;
    try sheet.init();
    defer sheet.deinit();
    // The view logs each such failure. This test causes them on purpose.
    std.testing.log_level = .err;
    defer std.testing.log_level = .warn;
    var watcher: Watcher = .{ .book = &sheet.book };
    _ = try g.ImmediateEffect.new(sheet.book.owner, &watcher, Watcher.watch);
    try sheet.book.put(cell(0, 0), "1");
    const runs = watcher.runs;
    try expect(runs > 0);

    // Something watching the cell fails as it reacts to the edit. The edit itself is in.
    watcher.fail = true;
    const range = t.Range.init(.first, cell(0, 0), cell(0, 0));
    const before = try sheet.book.grid.read(sheet.book.at(cell(0, 0)));
    const landed = try sheet.book.doc().submit(.{
        .changes = &.{.{ .address = sheet.book.at(cell(0, 0)), .before = before, .after = .{ .content = .{ .literal = .{ .number = 2 } } } }},
        .selection_before = range,
        .selection_after = range,
    });
    try expectEqual(error.WatcherFailed, landed.failure.?);
    try expect(watcher.runs > runs);
    try expectEqual(2, (try sheet.book.grid.read(sheet.book.at(cell(0, 0)))).content.literal.number);

    // Through the view the notice says applied, and never "nothing was changed".
    try sheet.gv.pasteForeign("3", range);
    try expectEqual(3, (try sheet.book.grid.read(sheet.book.at(cell(0, 0)))).content.literal.number);
    try expect(std.mem.startsWith(u8, sheet.notice(), "Paste was applied, but the sheet could not finish updating (WatcherFailed)."));
    try expect(std.mem.indexOf(u8, sheet.notice(), "Nothing was changed") == null);

    // An edit commits and closes rather than staying open as if it had been refused.
    var editor: ed.Editor = .{};
    try editor.begin(sheet.book.at(cell(0, 0)));
    const done = try editor.commit(sheet.book.doc(), "4", null, range, range);
    try expect(done.changed);
    try expectEqual(error.WatcherFailed, done.failure.?);
    try expectEqual(ed.Mode.navigating, editor.mode());

    // Undo reports the same way, and the step really was undone.
    const undone = (try sheet.book.doc().undo()).?;
    try expectEqual(error.WatcherFailed, undone.failure.?);
    try expectEqual(3, (try sheet.book.grid.read(sheet.book.at(cell(0, 0)))).content.literal.number);

    // A refusal before the step is still an error, with nothing changed.
    watcher.fail = false;
    sheet.book.history.deinit();
    sheet.book.history = try History.init(std.testing.allocator, 0);
    try sheet.gv.pasteForeign("5", range);
    try expectEqualStrings("Paste was not applied: it is too large to undo. Nothing was changed.", sheet.notice());
    try expectEqual(3, (try sheet.book.grid.read(sheet.book.at(cell(0, 0)))).content.literal.number);
}

test "undo and redo are on offer exactly when there is a step to take" {
    var book: Workbook = undefined;
    try book.init();
    defer book.deinit();
    try expect(!book.doc().canUndo() and !book.doc().canRedo());
    try book.put(cell(0, 0), "one");
    try book.put(cell(0, 0), "two");
    try expect(book.doc().canUndo() and !book.doc().canRedo());
    _ = try book.doc().undo();
    try expect(book.doc().canUndo() and book.doc().canRedo());
    _ = try book.doc().undo();
    try expect(!book.doc().canUndo() and book.doc().canRedo());
    _ = try book.doc().redo();
    try expect(book.doc().canUndo() and book.doc().canRedo());
    // A new edit ends the redo branch.
    try book.put(cell(0, 0), "three");
    try expect(book.doc().canUndo() and !book.doc().canRedo());
}

// Pointing a formula at cells

test "a click is a reference only where the formula being typed can take one" {
    const yes = [_]struct { []const u8, usize }{
        .{ "=", 1 },       .{ "=SUM(", 5 },      .{ "=SUM(A1,", 8 }, .{ "=A1+", 4 },
        .{ "=A1 * ", 6 },  .{ "=SUM()", 5 },     .{ "=A1&", 4 },     .{ "=A1:", 4 },
        .{ "=IF(A1>", 7 }, .{ "=SUM( ,B2)", 5 }, .{ "=-", 2 },
    };
    for (yes) |case| try expect(ed.takesReference(case[0], case[1]));
    const no = [_]struct { []const u8, usize }{
        // Not a formula, a finished reference, the middle of a word, or inside quoted text.
        .{ "", 0 },         .{ "hello", 5 },    .{ "=A1", 3 },    .{ "=SUM(A1)", 8 },
        .{ "=SUM(A1)", 7 }, .{ "=SUM(A1)", 5 }, .{ "=SU", 3 },    .{ "=\"a,", 4 },
        .{ "=12", 3 },      .{ "=", 0 },        .{ "'=SUM(", 6 },
    };
    for (no) |case| try expect(!ed.takesReference(case[0], case[1]));
}

test "pointing puts a reference at the caret, and a drag or second click replaces it" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // Click D2 after "=SUM(".
    const first = (try ed.pointAt(arena, "=SUM(", 5, null, "D2")).?;
    try expectEqualStrings("=SUM(D2", first.text);
    try expectEqual(ed.Pointed{ .start = 5, .len = 2 }, first.span);
    // Drag on to D5: the same reference grows instead of a second one being added.
    const dragged = (try ed.pointAt(arena, first.text, first.span.end(), first.span, "D2:D5")).?;
    try expectEqualStrings("=SUM(D2:D5", dragged.text);
    // A second click elsewhere corrects it.
    const again = (try ed.pointAt(arena, dragged.text, dragged.span.end(), dragged.span, "F9")).?;
    try expectEqualStrings("=SUM(F9", again.text);
    // In the middle of a formula the rest of the text stays where it is.
    const middle = (try ed.pointAt(arena, "=SUM(,B2)", 5, null, "A1:A3")).?;
    try expectEqualStrings("=SUM(A1:A3,B2)", middle.text);
    // After a comma the next click starts a new reference.
    const second = (try ed.pointAt(arena, "=SUM(D2:D5,", 11, null, "E1")).?;
    try expectEqualStrings("=SUM(D2:D5,E1", second.text);
    // A finished formula, or one the caret has moved away in, takes no reference: the click ends the edit.
    try expect(try ed.pointAt(arena, "=SUM(D2:D5)", 11, null, "E1") == null);
    try expect(try ed.pointAt(arena, "=SUM(D2", 4, .{ .start = 5, .len = 2 }, "E1") == null);
    try expect(try ed.pointAt(arena, "total", 5, null, "E1") == null);
}

// Filling a series

fn literal(value: t.Value) t.Cell {
    return .{ .content = .{ .literal = value } };
}

test "numbers a constant step apart and text ending in a number carry on, and anything else repeats" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const up = ed.seriesOf(&.{ literal(.{ .number = 1 }), literal(.{ .number = 2 }) });
    try expectEqual(3, (try ed.seriesContent(arena, up, 2)).?.literal.number);
    try expectEqual(5, (try ed.seriesContent(arena, up, 4)).?.literal.number);
    // Filling up or left runs the same series backwards.
    try expectEqual(-1, (try ed.seriesContent(arena, up, -2)).?.literal.number);
    const tens = ed.seriesOf(&.{ literal(.{ .number = 30 }), literal(.{ .number = 20 }), literal(.{ .number = 10 }) });
    try expectEqual(-10, (try ed.seriesContent(arena, tens, 4)).?.literal.number);
    const halves = ed.seriesOf(&.{ literal(.{ .number = 0.5 }), literal(.{ .number = 1 }) });
    try expectEqual(1.5, (try ed.seriesContent(arena, halves, 2)).?.literal.number);

    const week = ed.seriesOf(&.{literal(.{ .text = "Week 1" })});
    try expectEqualStrings("Week 2", (try ed.seriesContent(arena, week, 1)).?.literal.text);
    try expectEqualStrings("Week 10", (try ed.seriesContent(arena, week, 9)).?.literal.text);
    const odd = ed.seriesOf(&.{ literal(.{ .text = "Q1" }), literal(.{ .text = "Q3" }) });
    try expectEqualStrings("Q5", (try ed.seriesContent(arena, odd, 2)).?.literal.text);
    const padded = ed.seriesOf(&.{literal(.{ .text = "INV-0099" })});
    try expectEqualStrings("INV-0100", (try ed.seriesContent(arena, padded, 1)).?.literal.text);

    // One number alone, uneven steps, mixed kinds, bare digits kept as text and formulas all repeat.
    const repeats = [_][]const t.Cell{
        &.{literal(.{ .number = 7 })},
        &.{ literal(.{ .number = 1 }), literal(.{ .number = 2 }), literal(.{ .number = 4 }) },
        &.{ literal(.{ .number = 1 }), literal(.{ .text = "Week 2" }) },
        &.{ literal(.{ .text = "Week 1" }), literal(.{ .text = "Day 2" }) },
        &.{literal(.{ .text = "007" })},
        &.{literal(.{ .text = "plain" })},
        &.{literal(.{ .boolean = true })},
        &.{.{ .content = .{ .formula = "=A1" } }},
        &.{ literal(.{ .number = 1 }), .{ .content = .{ .formula = "=A1+1" } } },
        &.{},
    };
    for (repeats) |cells| {
        try expectEqual(ed.Series.repeat, ed.seriesOf(cells));
    }
    try expect(try ed.seriesContent(arena, .repeat, 3) == null);
}

test "the fill handle continues 1, 2 as 3, 4, 5 and Week 1 as Week 2, and still shifts a formula" {
    var sheet: Sheet = undefined;
    try sheet.init();
    defer sheet.deinit();
    try sheet.book.put(cell(0, 0), "1");
    try sheet.book.put(cell(1, 0), "2");
    try sheet.book.put(cell(0, 1), "Week 1");
    try sheet.book.put(cell(1, 1), "Week 2");
    try sheet.book.put(cell(0, 2), "=A1*10");
    try sheet.book.put(cell(1, 2), "=A2*10");
    try sheet.book.put(cell(0, 3), "x");
    try sheet.book.put(cell(1, 3), "y");

    // Dragged down three rows, each column carries on in its own way.
    const source = t.Range.init(.first, cell(0, 0), cell(1, 3));
    sheet.select(source.first, source.last);
    sheet.gv.fill(source, t.Range.init(.first, cell(0, 0), cell(4, 3)));
    for ([_]f64{ 3, 4, 5 }, 2..) |want, row| {
        try expectEqual(want, (try sheet.book.grid.read(sheet.book.at(cell(@intCast(row), 0)))).content.literal.number);
        try expectEqual(want * 10, try sheet.book.numberAt(cell(@intCast(row), 2)));
    }
    try expectEqualStrings("Week 3", try sheet.book.textAt(cell(2, 1)));
    try expectEqualStrings("Week 5", try sheet.book.textAt(cell(4, 1)));
    try expectEqualStrings("=A5*10", try sheet.book.textAt(cell(4, 2)));
    try expectEqualStrings("x", try sheet.book.textAt(cell(2, 3)));
    try expectEqualStrings("y", try sheet.book.textAt(cell(3, 3)));
    try expectEqual(cell(4, 3), sheet.gv.viewport.selection.range(.first).last);
    // One step: undo takes the whole fill back.
    try expectEqual(12, (try sheet.book.doc().undo()).?.delta.changes.len);
    try expectEqualStrings("", try sheet.book.textAt(cell(2, 1)));

    // A single label counts up; a single number and a single formula are copied, the formula shifting.
    try sheet.book.put(cell(9, 0), "Week 1");
    sheet.select(cell(9, 0), cell(9, 0));
    sheet.gv.fill(t.Range.init(.first, cell(9, 0), cell(9, 0)), t.Range.init(.first, cell(9, 0), cell(9, 2)));
    try expectEqualStrings("Week 2", try sheet.book.textAt(cell(9, 1)));
    try expectEqualStrings("Week 3", try sheet.book.textAt(cell(9, 2)));
    try sheet.book.put(cell(11, 0), "5");
    try sheet.book.put(cell(11, 1), "=A12+1");
    sheet.select(cell(11, 0), cell(11, 1));
    sheet.gv.fill(t.Range.init(.first, cell(11, 0), cell(11, 1)), t.Range.init(.first, cell(11, 0), cell(13, 1)));
    try expectEqual(5, (try sheet.book.grid.read(sheet.book.at(cell(13, 0)))).content.literal.number);
    try expectEqualStrings("=A14+1", try sheet.book.textAt(cell(13, 1)));

    // Across a row, and backwards up a column.
    try sheet.book.put(cell(20, 4), "10");
    try sheet.book.put(cell(20, 5), "20");
    sheet.select(cell(20, 4), cell(20, 5));
    sheet.gv.fill(t.Range.init(.first, cell(20, 4), cell(20, 5)), t.Range.init(.first, cell(20, 4), cell(20, 7)));
    try expectEqual(40, (try sheet.book.grid.read(sheet.book.at(cell(20, 7)))).content.literal.number);
    try sheet.book.put(cell(30, 0), "5");
    try sheet.book.put(cell(31, 0), "6");
    sheet.select(cell(30, 0), cell(31, 0));
    sheet.gv.fill(t.Range.init(.first, cell(30, 0), cell(31, 0)), t.Range.init(.first, cell(28, 0), cell(31, 0)));
    try expectEqual(3, (try sheet.book.grid.read(sheet.book.at(cell(28, 0)))).content.literal.number);
    try expectEqual(4, (try sheet.book.grid.read(sheet.book.at(cell(29, 0)))).content.literal.number);
}

// The widget tree

var gtk_state: enum { unknown, ready, absent } = .unknown;

/// GTK is asked once. A second `gtk_init_check` can report success with no
/// display behind it, so the answer is kept and a real display is required.
fn gtkReady() bool {
    const c = @import("c");
    if (gtk_state == .unknown) {
        gtk_state = if (c.gtk_init_check() != 0 and c.gdk_display_get_default() != null) .ready else .absent;
    }
    return gtk_state == .ready;
}

test "the whole widget tree mounts and tears down with no live reactive state" {
    const c = @import("c");
    if (!gtkReady()) return error.SkipZigTest;
    var book: Workbook = undefined;
    try book.init();
    defer book.deinit();
    const before = book.rt.stats;
    {
        var grid_view = try view.GridView.init(book.owner, &book.grid, &book.history, &book.engine);
        defer grid_view.deinit();
        const window: *c.GtkWindow = @ptrCast(c.gtk_window_new());
        defer c.gtk_window_destroy(window);
        grid_view.mount(window);
        try book.rt.executor.runUntilIdle();
        try expect(c.gtk_window_get_child(window) != null);
        try expectEqual(ed.Mode.navigating, grid_view.editor.mode());
    }
    try book.rt.executor.runUntilIdle();
    // The view's own scopes, effects and guards are gone; the engine may still hold nodes for cells the view read.
    try expectEqual(before.owners, book.rt.stats.owners);
    try expectEqual(before.effects, book.rt.stats.effects);
    try expectEqual(before.guards, book.rt.stats.guards);
    try expectEqual(before.tasks, book.rt.stats.tasks);
    try book.close();
}

test "a cell too long for the edit field is not opened, and an untouched edit changes nothing" {
    const c = @import("c");
    if (!gtkReady()) return error.SkipZigTest;
    var book: Workbook = undefined;
    try book.init();
    defer book.deinit();
    const long = try std.testing.allocator.alloc(u8, 70_000);
    defer std.testing.allocator.free(long);
    @memset(long, 'x');
    try book.put(cell(0, 0), long);
    try book.set(cell(1, 0), .{ .content = .{ .literal = .{ .number = 1234567890123456 } } });
    const before = book.rt.stats;
    {
        var grid_view = try view.GridView.init(book.owner, &book.grid, &book.history, &book.engine);
        defer grid_view.deinit();
        const window: *c.GtkWindow = @ptrCast(c.gtk_window_new());
        defer c.gtk_window_destroy(window);
        grid_view.mount(window);
        try book.rt.executor.runUntilIdle();

        // F2 on the long cell: refused, with the reason on the status bar and every byte still there.
        grid_view.editInPlace();
        try expectEqual(ed.Mode.navigating, grid_view.editor.mode());
        try expect(std.mem.indexOf(u8, grid_view.notice.buf[0..grid_view.notice.len], "too long to edit") != null);
        try expectEqual(70_000, (try book.textAt(cell(0, 0))).len);

        // F2 then Enter on a number that would read back as text: still that number, and no undo step.
        grid_view.viewport.select(.single(cell(1, 0)));
        grid_view.editInPlace();
        try expectEqual(ed.Mode.editing, grid_view.editor.mode());
        try expect(grid_view.commitEdit());
        try expectEqual(ed.Mode.navigating, grid_view.editor.mode());
        try expectEqual(1234567890123456, (try book.grid.read(book.at(cell(1, 0)))).content.literal.number);

        // The fields count bytes. 40,000 two-byte letters would be cut short, so none of them go in.
        const field: *c.GtkEditable = @ptrCast(grid_view.widgets.?.cell_text);
        const wide = try std.testing.allocator.alloc(u8, 80_000);
        defer std.testing.allocator.free(wide);
        for (0..40_000) |i| wide[2 * i ..][0..2].* = "é".*;
        grid_view.viewport.select(.single(cell(2, 0)));
        grid_view.editInPlace();
        try expectEqual(ed.Mode.editing, grid_view.editor.mode());
        var position: c_int = 0;
        c.gtk_editable_insert_text(field, wide.ptr, 80_000, &position);
        try expectEqual(0, std.mem.len(@as([*:0]const u8, c.gtk_editable_get_text(field))));
        try expect(std.mem.indexOf(u8, grid_view.notice.buf[0..grid_view.notice.len], "at most") != null);
        // 30,000 of them fit, and every byte reaches the cell.
        position = 0;
        c.gtk_editable_insert_text(field, wide.ptr, 60_000, &position);
        try expect(grid_view.commitEdit());
        try expectEqualStrings(wide[0..60_000], try book.textAt(cell(2, 0)));
        // A length of -1 means "to the terminator" and is measured the same way.
        const tail = try std.testing.allocator.dupeSentinel(u8, wide[0..10_000], 0);
        defer std.testing.allocator.free(tail);
        grid_view.editInPlace();
        position = -1;
        c.gtk_editable_insert_text(field, tail.ptr, -1, &position);
        try expectEqual(60_000, std.mem.len(@as([*:0]const u8, c.gtk_editable_get_text(field))));
        try expect(grid_view.commitEdit());
        try expectEqual(60_000, (try book.textAt(cell(2, 0))).len);
        try book.rt.executor.runUntilIdle();
    }
    try book.rt.executor.runUntilIdle();
    // The view's own scopes, effects and guards are gone; the engine may still hold nodes for cells the view read.
    try expectEqual(before.owners, book.rt.stats.owners);
    try expectEqual(before.effects, book.rt.stats.effects);
    try expectEqual(before.guards, book.rt.stats.guards);
    try expectEqual(before.tasks, book.rt.stats.tasks);
    try book.close();
}

/// A mounted view over a workbook, torn down in the order the app uses.
const Mounted = struct {
    book: Workbook,
    gv: view.GridView,
    window: *@import("c").GtkWindow,
    open: bool,

    fn init(self: *Mounted) !void {
        const c = @import("c");
        try self.book.init();
        self.gv = try view.GridView.init(self.book.owner, &self.book.grid, &self.book.history, &self.book.engine);
        self.window = @ptrCast(c.gtk_window_new());
        self.open = true;
        self.gv.mount(self.window);
        // The size a shown window would give the canvas.
        self.gv.viewport.setSize(1000, 700);
        try self.gv.layout.notify();
        try self.settle();
    }

    fn settle(self: *Mounted) !void {
        try self.book.rt.executor.runUntilIdle();
    }

    /// Closes the window, the view and then the workbook, which proves that
    /// nothing reactive is left once the engine has gone too.
    fn close(self: *Mounted) !void {
        const c = @import("c");
        if (!self.open) return;
        self.open = false;
        self.settle() catch {};
        c.gtk_window_destroy(self.window);
        self.gv.deinit();
        try self.settle();
        try self.book.close();
    }

    fn deinit(self: *Mounted) void {
        self.close() catch {};
        self.book.deinit();
    }

    fn fieldText(self: *Mounted) []const u8 {
        const c = @import("c");
        return std.mem.span(@as([*:0]const u8, c.gtk_editable_get_text(@ptrCast(self.gv.widgets.?.cell_text))));
    }

    /// Types at the end of the in-cell editor, as the keyboard would.
    fn typeText(self: *Mounted, text: [:0]const u8) void {
        const c = @import("c");
        const field: *c.GtkEditable = @ptrCast(self.gv.widgets.?.cell_text);
        var position: c_int = -1;
        c.gtk_editable_insert_text(field, text.ptr, -1, &position);
        c.gtk_editable_set_position(field, -1);
    }

    fn middle(self: *Mounted, at: t.CellCoord) struct { x: f64, y: f64 } {
        const rect = self.gv.viewport.cellRect(at);
        return .{ .x = rect.x + rect.w / 2, .y = rect.y + rect.h / 2 };
    }
};

test "clicking and dragging cells while a formula is typed names them in it and moves nothing" {
    const c = @import("c");
    if (!gtkReady()) return error.SkipZigTest;
    var m: Mounted = undefined;
    try m.init();
    defer m.deinit();
    try m.book.put(cell(0, 2), "keep");
    const d2 = cell(1, 3);
    const d5 = cell(4, 3);

    m.gv.viewport.select(.single(cell(0, 1)));
    m.gv.editInPlace();
    m.typeText("=SUM(");
    // The click on D2, then the drag down to D5 with the reference growing under it.
    try expect(m.gv.pointAt(d2, d2));
    try expectEqualStrings("=SUM(D2", m.fieldText());
    try expect(m.gv.pointAt(d2, cell(2, 3)));
    try expectEqualStrings("=SUM(D2:D3", m.fieldText());
    try expect(m.gv.pointAt(d2, d5));
    try expectEqualStrings("=SUM(D2:D5", m.fieldText());
    // The formula bar shows the same text, the cells pointed at are marked, and nothing else moved.
    try expectEqualStrings("=SUM(D2:D5", std.mem.span(@as([*:0]const u8, c.gtk_editable_get_text(@ptrCast(m.gv.widgets.?.formula)))));
    try expectEqual(t.Range.init(.first, d2, d5), m.gv.point_range.?);
    try expectEqual(ed.Mode.editing, m.gv.editor.mode());
    try expectEqual(cell(0, 1), m.gv.viewport.selection.active);
    try expect(m.gv.viewport.selection.isSingle());
    try expectEqualStrings("", try m.book.textAt(cell(0, 1)));

    // Typing ends the pointing, a comma takes the next click as a second reference, and Enter commits.
    m.typeText(",");
    try expect(m.gv.point_range == null);
    try expect(m.gv.pointAt(cell(0, 5), cell(0, 5)));
    m.typeText(")");
    try expectEqualStrings("=SUM(D2:D5,F1)", m.fieldText());
    // A finished formula takes no reference: that click ends the edit as it always did.
    try expect(!m.gv.pointAt(cell(7, 7), cell(7, 7)));
    try expectEqualStrings("=SUM(D2:D5,F1)", m.fieldText());
    try expect(m.gv.commitEdit());
    try expectEqualStrings("=SUM(D2:D5,F1)", try m.book.textAt(cell(0, 1)));
    try expectEqual(ed.Mode.navigating, m.gv.editor.mode());

    // Esc after pointing leaves the cell exactly as it was.
    m.gv.viewport.select(.single(cell(0, 2)));
    m.gv.editInPlace();
    try expect(!m.gv.pointAt(d2, d2));
    c.gtk_editable_set_text(@ptrCast(m.gv.widgets.?.cell_text), "=");
    c.gtk_editable_set_position(@ptrCast(m.gv.widgets.?.cell_text), -1);
    try expect(m.gv.pointAt(d2, d5));
    try expectEqualStrings("=D2:D5", m.fieldText());
    m.gv.cancelEdit();
    try expectEqual(ed.Mode.navigating, m.gv.editor.mode());
    try expect(m.gv.point_range == null);
    try expectEqualStrings("keep", try m.book.textAt(cell(0, 2)));
    // With no edit open a click is just a click.
    try expect(!m.gv.pointAt(d2, d2));
    try m.close();
}

test "the toolbar, name box and context menu each say and do what they show" {
    const c = @import("c");
    if (!gtkReady()) return error.SkipZigTest;
    var m: Mounted = undefined;
    try m.init();
    defer m.deinit();
    const w = m.gv.widgets.?;

    // Undo and Redo are greyed out until there is a step to take.
    try expect(c.gtk_widget_get_sensitive(w.undo) == 0 and c.gtk_widget_get_sensitive(w.redo) == 0);
    try m.gv.pasteForeign("a rather long piece of text for one column\t2", t.Range.init(.first, cell(0, 0), cell(0, 0)));
    try m.settle();
    try expect(c.gtk_widget_get_sensitive(w.undo) != 0 and c.gtk_widget_get_sensitive(w.redo) == 0);
    c.g_signal_emit_by_name(@ptrCast(w.undo), "clicked");
    try m.settle();
    try expect(c.gtk_widget_get_sensitive(w.undo) == 0 and c.gtk_widget_get_sensitive(w.redo) != 0);
    c.g_signal_emit_by_name(@ptrCast(w.redo), "clicked");
    try m.settle();
    try expect(c.gtk_widget_get_sensitive(w.undo) != 0 and c.gtk_widget_get_sensitive(w.redo) == 0);

    // The theme button names the look that is on, and its tooltip says what a click does.
    const dark = try m.gv.dark.getUntracked();
    const label = std.mem.span(@as([*:0]const u8, c.gtk_button_get_label(@ptrCast(w.theme))));
    try expect(std.mem.endsWith(u8, label, if (dark) "Dark theme" else "Light theme"));
    const tip = std.mem.span(@as([*:0]const u8, c.gtk_widget_get_tooltip_text(w.theme)));
    try expect(std.mem.endsWith(u8, tip, if (dark) "switch to the light theme." else "switch to the dark theme."));

    // The whole sheet's name fits the name box from its first character.
    m.gv.viewport.select(.all(cell(0, 0)));
    try m.gv.selected.notify();
    try m.settle();
    try expectEqualStrings("A1:XFD1000000", std.mem.span(@as([*:0]const u8, c.gtk_editable_get_text(@ptrCast(w.name)))));
    try expectEqual(0, c.gtk_editable_get_position(@ptrCast(w.name)));
    try expect(c.gtk_editable_get_width_chars(@ptrCast(w.name)) >= "A1:XFD1000000".len);

    // A right-click outside the selection selects the cell under it. Inside, the selection stays.
    m.gv.viewport.select(.span(cell(0, 0), cell(1, 1)));
    const outside = m.middle(cell(3, 3));
    try expect(m.gv.aim(outside.x, outside.y));
    try expectEqual(cell(3, 3), m.gv.viewport.selection.active);
    try expect(m.gv.viewport.selection.isSingle());
    m.gv.viewport.select(.span(cell(0, 0), cell(4, 4)));
    const within = m.middle(cell(2, 2));
    try expect(m.gv.aim(within.x, within.y));
    try expectEqual(t.Range.init(.first, cell(0, 0), cell(4, 4)), m.gv.viewport.selection.range(.first));
    // On a column header it selects that column, and off the sheet there is nothing to open.
    try expect(m.gv.aim(m.middle(cell(0, 6)).x, 5));
    try expectEqual(vp.Selection.Kind.columns, m.gv.viewport.selection.kind);
    try expect(m.gv.viewport.selection.hasCol(6) and !m.gv.viewport.selection.hasCol(5));
    try expect(!m.gv.aim(-5, -5));

    // Each menu entry does what the same key does.
    m.gv.viewport.select(.single(cell(0, 0)));
    const narrow = m.gv.viewport.cols.size(0);
    m.gv.choose(.fit);
    try expect(m.gv.viewport.cols.size(0) > narrow + 100);
    try expectEqual(narrow, m.gv.viewport.cols.size(1));
    m.gv.viewport.select(.single(cell(0, 1)));
    m.gv.choose(.cut);
    try expect(m.gv.hasPendingCut());
    m.gv.choose(.clear);
    try expect((try m.book.grid.read(m.book.at(cell(0, 1)))).content.literal == .blank);
    try expect(!m.gv.hasPendingCut());

    // An edit finished by a right-click keeps what it had to say about the cell just left,
    // and the next action with nothing to say clears it.
    m.gv.viewport.select(.single(cell(9, 0)));
    m.gv.editInPlace();
    m.typeText("=SUM(1,");
    const elsewhere = m.middle(cell(3, 3));
    try expect(m.gv.aim(elsewhere.x, elsewhere.y));
    try expectEqual(ed.Mode.navigating, m.gv.editor.mode());
    try expectEqual(cell(3, 3), m.gv.viewport.selection.active);
    try expect(std.mem.startsWith(u8, m.gv.notice.buf[0..m.gv.notice.len], "This formula could not be read: a value, cell or function is missing."));
    m.gv.choose(.clear);
    try expectEqual(0, m.gv.notice.len);
    try m.close();
}

test "the window fits a 500 pixel column with any number format and the longest totals on show" {
    const c = @import("c");
    if (!gtkReady()) return error.SkipZigTest;
    var m: Mounted = undefined;
    try m.init();
    defer m.deinit();
    const w = m.gv.widgets.?;
    try m.gv.pasteForeign("123456789012\n234567890123.25", t.Range.init(.first, cell(0, 0), cell(0, 0)));
    m.gv.viewport.select(.columns(0, 0));
    try m.gv.selected.notify();
    try m.settle();
    try expect(c.gtk_widget_get_visible(w.sum) != 0 and c.gtk_widget_get_visible(w.size) != 0);
    const root = c.gtk_widget_get_ancestor(w.number_format, c.gtk_window_get_type());
    for (0..c.g_list_model_get_n_items(c.gtk_drop_down_get_model(@ptrCast(w.number_format)))) |i| {
        c.gtk_drop_down_set_selected(@ptrCast(w.number_format), @intCast(i));
        try m.settle();
        var least: c_int = 0;
        c.gtk_widget_measure(c.gtk_window_get_child(@ptrCast(root)), c.GTK_ORIENTATION_HORIZONTAL, -1, &least, null, null, null);
        if (least > 500) {
            std.debug.print("format {d} needs {d} pixels\n", .{ i, least });
            return error.TooWide;
        }
    }
    try m.close();
}

// Files

/// A view without widgets over a folder of its own. Files are reached by absolute path, as the choosers give them.
const Desk = struct {
    sheet: Sheet,
    tmp: std.testing.TmpDir,
    folder: [:0]u8,
    arena: std.heap.ArenaAllocator,

    fn init(self: *Desk) !void {
        self.tmp = std.testing.tmpDir(.{ .iterate = true });
        self.folder = try self.tmp.dir.realPathFileAlloc(std.testing.io, ".", std.testing.allocator);
        self.arena = .init(std.testing.allocator);
        try self.sheet.init();
        // The size a shown window would give the canvas.
        self.sheet.gv.viewport.setSize(1000, 700);
    }

    fn deinit(self: *Desk) void {
        self.sheet.deinit();
        self.arena.deinit();
        std.testing.allocator.free(self.folder);
        self.tmp.cleanup();
    }

    /// The path of a file here. Lives as long as the desk.
    fn path(self: *Desk, name: []const u8) ![]const u8 {
        return std.fs.path.join(self.arena.allocator(), &.{ self.folder, name });
    }

    fn read(self: *Desk, name: []const u8) ![]const u8 {
        return self.tmp.dir.readFileAlloc(std.testing.io, name, self.arena.allocator(), .unlimited);
    }

    fn write(self: *Desk, name: []const u8, bytes: []const u8) !void {
        try self.tmp.dir.writeFile(std.testing.io, .{ .sub_path = name, .data = bytes });
    }

    fn save(self: *Desk, name: []const u8) !void {
        self.sheet.gv.saveTo(try self.path(name));
        try self.sheet.book.finish();
    }

    fn open(self: *Desk, name: []const u8) !void {
        self.sheet.gv.openPath(try self.path(name));
        try self.sheet.book.finish();
    }

    fn says(self: *Desk, text: []const u8) !void {
        if (std.mem.indexOf(u8, self.sheet.notice(), text) != null) return;
        std.debug.print("the notice says \"{s}\", not \"{s}\"\n", .{ self.sheet.notice(), text });
        return error.WrongNotice;
    }
};

test "a workbook saved and opened again keeps its values, formulas, formats, sizes and place" {
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    const book = &desk.sheet.book;
    const gv = &desk.sheet.gv;
    try expect(!gv.isDirty() and gv.path == null);
    try book.put(cell(0, 0), "007");
    try book.put(cell(1, 0), "41.5");
    try book.put(cell(2, 0), "=A2*2");
    try book.set(cell(3, 0), .{
        .content = .{ .literal = .{ .number = 0.25 } },
        .format = .{ .number = .percent, .decimals = 1, .style = .{ .bold = true, .fill_rgb = 0xffeeaa } },
    });
    const other = try book.grid.addSheetNamed("Other");
    try book.putOn(other, cell(5, 5), "elsewhere");
    try gv.viewport.resizeCol(std.testing.allocator, 1, 222);
    try gv.viewport.resizeRow(std.testing.allocator, 4, 55);
    gv.viewport.select(.span(cell(300, 40), cell(301, 41)));
    gv.viewport.ensureVisible(cell(300, 40));
    const place = .{ gv.viewport.selection, gv.viewport.scroll_x, gv.viewport.scroll_y };
    try expect(gv.isDirty());

    try desk.save("book.zksheet");
    try desk.says("Saved book.zksheet.");
    try expect(!gv.isDirty());
    try expectEqualStrings(try desk.path("book.zksheet"), gv.path.?);

    // Everything on screen changes, so what is found afterwards came from the file.
    try book.put(cell(1, 0), "1");
    try book.put(cell(9, 9), "gone");
    try gv.viewport.resizeCol(std.testing.allocator, 1, 50);
    gv.viewport.goTo(cell(0, 0));
    try gv.snapshotSelection(true);
    try expect(gv.isDirty());
    try desk.open("book.zksheet");
    try desk.says("Opened book.zksheet.");
    try expect(!gv.isDirty() and !gv.hasPendingCut());
    try expect(!book.doc().canUndo() and !book.doc().canRedo());
    try expectEqualStrings("007", try book.textAt(cell(0, 0)));
    try expectEqualStrings("=A2*2", try book.textAt(cell(2, 0)));
    try expectEqual(83, try book.numberAt(cell(2, 0)));
    try expectEqualStrings("", try book.textAt(cell(9, 9)));
    try expectEqualStrings("elsewhere", try book.textOn(other, cell(5, 5)));
    const styled = try book.grid.read(book.at(cell(3, 0)));
    try expectEqual(0.25, styled.content.literal.number);
    try expectEqual(t.Format{ .number = .percent, .decimals = 1, .style = .{ .bold = true, .fill_rgb = 0xffeeaa } }, styled.format);
    try expectEqual(222, gv.viewport.cols.size(1));
    try expectEqual(55, gv.viewport.rows.size(4));
    try expectEqual(place, .{ gv.viewport.selection, gv.viewport.scroll_x, gv.viewport.scroll_y });

    // The opened workbook is a working one: it calculates, undoes and saves back to its file.
    try book.put(cell(1, 0), "10");
    try expectEqual(20, try book.numberAt(cell(2, 0)));
    try expect(gv.isDirty());
    _ = try book.doc().undo();
    try expectEqual(83, try book.numberAt(cell(2, 0)));
    try expect(!gv.isDirty());
    const before = try desk.read("book.zksheet");
    gv.save();
    try book.finish();
    try expectEqualStrings(before, try desk.read("book.zksheet"));
}

test "what is edited while a save is being written stays unsaved" {
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    const book = &desk.sheet.book;
    const gv = &desk.sheet.gv;
    try book.put(cell(0, 0), "in the file");
    gv.saveTo(try desk.path("book.zksheet"));
    try book.put(cell(0, 0), "typed meanwhile");
    // Another file task has to wait, and is told so.
    gv.exportTo(try desk.path("no.csv"));
    try desk.says("still being saved");
    try book.finish();
    try desk.says("not in it yet");
    try expect(gv.isDirty());
    // Undoing back to what was saved leaves nothing unsaved.
    _ = try book.doc().undo();
    try expect(!gv.isDirty());
    _ = try book.doc().redo();
    try expect(gv.isDirty());

    // So does a column resized meanwhile, which undo knows nothing of.
    gv.save();
    gv.sizes += 1;
    try book.finish();
    try expect(gv.isDirty());

    // An edit made while a file is being read is not thrown away by opening it.
    gv.save();
    try book.finish();
    try expect(!gv.isDirty());
    gv.openPath(try desk.path("book.zksheet"));
    try book.put(cell(0, 0), "just in time");
    try book.finish();
    try desk.says("was not opened, because this workbook was changed meanwhile");
    try expectEqualStrings("just in time", try book.textAt(cell(0, 0)));
}

test "a failed save or open keeps the old file, the unsaved edits and the workbook" {
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    const book = &desk.sheet.book;
    const gv = &desk.sheet.gv;
    const io = std.testing.io;
    try book.put(cell(0, 0), "first");
    try desk.save("book.zksheet");
    const saved = try desk.read("book.zksheet");
    try book.put(cell(0, 0), "second");

    // The file has become read-only.
    try desk.tmp.dir.setFilePermissions(io, "book.zksheet", .fromMode(0o444), .{});
    gv.save();
    try book.finish();
    try desk.says("book.zksheet was not saved");
    try expect(gv.notice.bad and gv.isDirty() and gv.task == .none);
    try expectEqualStrings(saved, try desk.read("book.zksheet"));
    try expectEqualStrings("second", try book.textAt(cell(0, 0)));
    // A failed Save As does not move the workbook to the file it could not write.
    try desk.save("absent/book.zksheet");
    try desk.says("there is no such file or folder (FileNotFound)");
    try expectEqualStrings(try desk.path("book.zksheet"), gv.path.?);
    try expect(gv.isDirty());

    // Damaged, foreign and missing files leave everything here alone.
    try desk.write("cut.zksheet", saved[0 .. saved.len - 1]);
    try desk.write("other.zksheet", "not a workbook");
    for ([_][]const u8{ "cut.zksheet", "other.zksheet", "none.zksheet", "." }, [_][]const u8{ "Truncated", "NotWorkbook", "FileNotFound", "NotRegularFile" }) |name, reason| {
        try desk.open(name);
        try desk.says(reason);
        try expectEqualStrings("second", try book.textAt(cell(0, 0)));
        try expect(gv.isDirty() and book.doc().canUndo());
        try expectEqualStrings(try desk.path("book.zksheet"), gv.path.?);
    }
}

test "closing asks about unsaved changes, and goes ahead only once they are saved or given up" {
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    const book = &desk.sheet.book;
    const gv = &desk.sheet.gv;
    try expect(gv.requestClose());
    try book.put(cell(0, 0), "x");
    try expect(!gv.requestClose());
    try expectEqual(.close, gv.next);
    gv.resolve(.cancel);
    try expect(gv.next == .none and !gv.may_close and gv.isDirty());

    // Save that fails: still open, still unsaved, and nothing left waiting to close it later.
    gv.path = try std.testing.allocator.dupe(u8, try desk.path("absent/book.zksheet"));
    try expect(!gv.requestClose());
    gv.resolve(.save);
    try book.finish();
    try expect(gv.next == .none and !gv.may_close and gv.isDirty());
    try expect(!gv.requestClose());
    gv.resolve(.cancel);

    // Save that is overtaken by an edit: asked again rather than closed.
    try desk.save("book.zksheet");
    try book.put(cell(0, 0), "y");
    try expect(!gv.requestClose());
    gv.resolve(.save);
    try book.put(cell(0, 0), "z");
    try book.finish();
    try expect(!gv.may_close);
    try expectEqual(.close, gv.next);
    // Save that succeeds.
    gv.resolve(.save);
    try expect(!gv.requestClose());
    try desk.says("Closing as soon as the file is written.");
    try book.finish();
    try expect(gv.may_close and gv.requestClose() and !gv.isDirty());

    // Discard.
    gv.may_close = false;
    try book.put(cell(0, 0), "unwanted");
    try expect(!gv.requestClose());
    gv.resolve(.discard);
    try expect(gv.may_close and gv.requestClose());
}

test "an imported CSV arrives as text in one undo step, and nothing in it becomes a formula" {
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    const book = &desk.sheet.book;
    const gv = &desk.sheet.gv;
    try desk.write("in.csv", "id,amount,note\r\n007,1.50,=1+1\r\n+45,1e5,\r\n");
    try book.put(cell(1, 1), "=6*7");
    try book.put(cell(3, 3), "old");
    try book.set(cell(4, 1), .{ .content = .{ .literal = .{ .number = 9 } }, .format = .{ .style = .{ .bold = true } } });
    try book.put(cell(9, 9), "outside");
    const steps = book.history.state();
    gv.viewport.goTo(cell(1, 1));

    gv.openPath(try desk.path("in.csv"));
    try expect(!gv.acceptImport());
    try book.finish();
    // The preview alone changes nothing.
    try expectEqual(steps, book.history.state());
    try expectEqual(.text, gv.import.?.parsed.?.options.mode);
    try expect(gv.acceptImport());
    try desk.says("Imported 3 rows and 3 columns from in.csv as text.");
    try expect(gv.import == null and gv.task == .none and gv.isDirty() and gv.path == null);
    const expected = [_][3][]const u8{ .{ "id", "amount", "note" }, .{ "007", "1.50", "=1+1" }, .{ "+45", "1e5", "" } };
    for (expected, 0..) |row, r| for (row, 0..) |text, col| {
        const got = (try book.grid.read(book.at(cell(@intCast(1 + r), @intCast(1 + col))))).content.literal;
        if (text.len == 0) try expect(got == .blank) else try expectEqualStrings(text, got.text);
    };
    try expectEqualStrings("outside", try book.textAt(cell(9, 9)));

    // One undo brings back all that was there.
    _ = try book.doc().undo();
    try expectEqual(steps, book.history.state());
    try expectEqual(42, try book.numberAt(cell(1, 1)));
    try expectEqualStrings("old", try book.textAt(cell(3, 3)));
    try expectEqualStrings("", try book.textAt(cell(2, 1)));

    // An empty field empties the cell under it and leaves its format.
    try desk.write("gap.csv", "a\n\nb\n");
    gv.viewport.goTo(cell(3, 1));
    try desk.open("gap.csv");
    try expect(gv.acceptImport());
    const emptied = try book.grid.read(book.at(cell(4, 1)));
    try expect(emptied.content.literal == .blank and emptied.format.style.bold);
}

test "a semicolon file with comma decimals is recognized, and its numbers convert when asked to" {
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    const book = &desk.sheet.book;
    const gv = &desk.sheet.gv;
    try desk.write("eu.csv", "name;price;when\nA;1,5;2026-03-01\nB;2,25;=A1\n");
    try book.put(cell(5, 0), "=SUM(B2:B3)");
    try desk.open("eu.csv");
    var options = gv.import.?.parsed.?.options;
    try expectEqual(';', options.delimiter);
    try expectEqual(',', options.decimal_separator);
    try expectEqual(.text, options.mode);
    options.mode = .infer;
    // Only the last of several quick choices counts, and nothing goes in until it has been read.
    options.delimiter = ',';
    gv.reparse(options);
    options.delimiter = ';';
    gv.reparse(options);
    try expect(!gv.acceptImport());
    try book.finish();
    try expect(gv.acceptImport());
    try expectEqual(3.75, try book.numberAt(cell(5, 0)));
    try expectEqual(2026, (try book.grid.read(book.at(cell(1, 2)))).content.literal.date.year);
    try expectEqualStrings("=A1", (try book.grid.read(book.at(cell(2, 2)))).content.literal.text);
    _ = try book.doc().undo();

    // A header left out does not take a row.
    try desk.open("eu.csv");
    options.header = true;
    gv.reparse(options);
    try book.finish();
    try expect(gv.acceptImport());
    try expectEqualStrings("A", try book.textAt(cell(0, 0)));
}

test "a CSV that cannot be imported says where it goes wrong and leaves the workbook alone" {
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    const book = &desk.sheet.book;
    const gv = &desk.sheet.gv;
    try book.put(cell(0, 0), "kept");
    const state = book.history.state();
    try desk.write("quote.csv", "a,b\nc,d\"e\n");
    try desk.write("bytes.csv", "a,b\n\xff,c\n");
    try desk.write("empty.csv", "");
    const big = try std.testing.allocator.alloc(u8, book.grid.limits.max_import_bytes + 1);
    defer std.testing.allocator.free(big);
    @memset(big, 'x');
    // The newline is followed by nine bytes within the limit and one past it.
    big[big.len - 11] = '\n';
    try desk.write("big.csv", big);
    for ([_][]const u8{ "quote.csv", "bytes.csv", "empty.csv", "big.csv", "none.csv" }, [_][]const u8{
        "line 2, column 4 (MalformedQuote)", "line 2, column 1 (InvalidUtf8)", "no rows", "it is too large, at line 2, column 10 (ImportLimit)", "FileNotFound",
    }) |name, reason| {
        try desk.open(name);
        try desk.says(reason);
        try expect(!gv.acceptImport());
        gv.dropImport();
        try expect(gv.task == .none);
        try expectEqual(state, book.history.state());
        try expectEqualStrings("kept", try book.textAt(cell(0, 0)));
    }
    // Off the edge of the sheet, seen before anything is imported.
    try desk.write("two.csv", "a,b\n");
    gv.viewport.goTo(cell(0, 16_383));
    try desk.open("two.csv");
    try desk.says("run off the edge of the sheet");
    // Closing the view with a preview open, or a file still being read, leaks nothing.
    gv.dropImport();
    gv.openPath(try desk.path("two.csv"));
}

test "an export holds values only and leaves the workbook unsaved" {
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    const book = &desk.sheet.book;
    const gv = &desk.sheet.gv;
    gv.exportTo(try desk.path("none.csv"));
    try desk.says("this sheet is empty (NothingToExport)");

    try book.put(cell(0, 0), "1.5");
    try book.put(cell(0, 1), "=A1*2");
    try book.put(cell(1, 0), "a \"b\", c");
    try book.put(cell(2, 1), "=1/0");
    // A formatted blank further out is not part of the values.
    try book.set(cell(7, 7), .{ .format = .{ .style = .{ .bold = true } } });
    try desk.write("out.csv", "earlier");
    gv.exportTo(try desk.path("out.csv"));
    try book.finish();
    try desk.says("still has unsaved changes");
    try expectEqualStrings("1.5,3\r\n\"a \"\"b\"\", c\",\r\n,#DIV/0!", try desk.read("out.csv"));
    try expect(gv.isDirty() and gv.path == null);
    gv.exportTo(try desk.path("out.tsv"));
    try book.finish();
    try expect(std.mem.startsWith(u8, try desk.read("out.tsv"), "1.5\t3\r\n"));

    // A failed export leaves the earlier file whole.
    try desk.tmp.dir.setFilePermissions(std.testing.io, "out.csv", .fromMode(0o444), .{});
    const earlier = try desk.read("out.csv");
    try book.put(cell(0, 0), "8");
    gv.exportTo(try desk.path("out.csv"));
    try book.finish();
    try desk.says("out.csv was not exported");
    try expectEqualStrings(earlier, try desk.read("out.csv"));

    // One far cell would make billions of empty fields.
    try book.put(cell(999_999, 16_383), "far");
    gv.exportTo(try desk.path("far.csv"));
    try desk.says("too far apart (TooLarge)");
}

test "the title follows the file and its unsaved changes, and the import window opens and closes cleanly" {
    const c = @import("c");
    if (!gtkReady()) return error.SkipZigTest;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const folder = try tmp.dir.realPathFileAlloc(std.testing.io, ".", std.testing.allocator);
    defer std.testing.allocator.free(folder);
    var m: Mounted = undefined;
    try m.init();
    defer m.deinit();
    const title = struct {
        fn of(window: *c.GtkWindow) []const u8 {
            return std.mem.span(@as([*:0]const u8, c.gtk_window_get_title(window)));
        }
    }.of;
    try expectEqualStrings("Untitled - Z-Kit Sheets", title(m.window));
    try m.gv.pasteForeign("1", t.Range.init(.first, cell(0, 0), cell(0, 0)));
    try m.settle();
    try expectEqualStrings("• Untitled - Z-Kit Sheets", title(m.window));
    const path = try std.fs.path.join(std.testing.allocator, &.{ folder, "book.zksheet" });
    defer std.testing.allocator.free(path);
    m.gv.saveTo(path);
    try m.book.finish();
    try expectEqualStrings("book.zksheet - Z-Kit Sheets", title(m.window));
    // Fitting a column changes what the file would hold.
    try m.gv.pasteForeign("a rather long piece of text for one column", t.Range.init(.first, cell(0, 0), cell(0, 0)));
    m.gv.save();
    try m.book.finish();
    m.gv.choose(.fit);
    try m.settle();
    try expectEqualStrings("• book.zksheet - Z-Kit Sheets", title(m.window));

    // Opening replaces the workbook under the mounted view, which goes on showing and editing it.
    m.gv.openPath(path);
    try m.book.finish();
    try expectEqualStrings("book.zksheet - Z-Kit Sheets", title(m.window));
    try expectEqual(104, m.gv.viewport.cols.size(0));
    try expectEqual(1, m.gv.frame.cells.len);
    try m.gv.pasteForeign("2", t.Range.init(.first, cell(1, 0), cell(1, 0)));
    try m.settle();
    try expectEqual(2, m.gv.frame.cells.len);

    const csv_path = try std.fs.path.join(std.testing.allocator, &.{ folder, "in.csv" });
    defer std.testing.allocator.free(csv_path);
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "in.csv", .data = "a;1,5\nb;2,5\n" });
    m.gv.viewport.goTo(cell(0, 0));
    m.gv.openPath(csv_path);
    try m.book.finish();
    const dialog = m.gv.import.?.dialog.?;
    // Kept past the dialog, as GTK itself may, to prove nothing on them still points at it.
    const kept = [_]*c.GObject{ @ptrCast(@alignCast(c.g_object_ref(dialog.cancel))), @ptrCast(@alignCast(c.g_object_ref(dialog.keys))) };
    defer for (kept) |object| c.g_object_unref(object);
    const dialog_data = dialog;
    try expectEqual(2, c.gtk_drop_down_get_selected(@ptrCast(dialog.delimiter)));
    try expectEqual(0, c.gtk_drop_down_get_selected(@ptrCast(dialog.convert)));
    try expect(c.gtk_widget_get_sensitive(dialog.accept) != 0);
    // A choice reads the file again, and Import waits for it.
    c.gtk_drop_down_set_selected(@ptrCast(dialog.convert), 1);
    try expect(c.gtk_widget_get_sensitive(dialog.accept) == 0);
    try m.book.finish();
    try expect(c.gtk_widget_get_sensitive(dialog.accept) != 0);
    c.g_signal_emit_by_name(@ptrCast(dialog.accept), "clicked");
    try m.settle();
    try expect(m.gv.import == null);
    for (kept) |object| try expectEqual(0, c.g_signal_handler_find(object, c.G_SIGNAL_MATCH_DATA, 0, 0, null, null, dialog_data));
    try expectEqual(1.5, try m.book.numberAt(cell(0, 1)));
    // The window's own close button turns the import down.
    m.gv.openPath(csv_path);
    try m.book.finish();
    var handled: c.gboolean = 0;
    c.g_signal_emit_by_name(@ptrCast(m.gv.import.?.dialog.?.window), "close-request", &handled);
    try expect(handled != 0);
    try expect(m.gv.import == null and m.gv.task == .none);
    // And one still open goes with the main window.
    m.gv.openPath(csv_path);
    try m.book.finish();
    try expect(m.gv.import != null);
    try m.close();
}

test "a workbook still being opened never replaces the one a close is asking about" {
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    const book = &desk.sheet.book;
    const gv = &desk.sheet.gv;
    try book.put(cell(0, 0), "other");
    try desk.save("other.zksheet");
    try book.put(cell(0, 0), "mine");
    try desk.save("mine.zksheet");
    try book.put(cell(0, 0), "mine, changed");

    gv.openPath(try desk.path("other.zksheet"));
    try expect(!gv.requestClose());
    try desk.says("other.zksheet was not opened.");
    try book.finish();
    try expectEqualStrings("mine, changed", try book.textAt(cell(0, 0)));
    try expectEqualStrings(try desk.path("mine.zksheet"), gv.path.?);
    // Save goes ahead at once, and to the right file.
    const other = try desk.read("other.zksheet");
    gv.resolve(.save);
    try book.finish();
    try expect(gv.may_close and !gv.isDirty());
    try expectEqualStrings(other, try desk.read("other.zksheet"));
    try desk.open("mine.zksheet");
    try expectEqualStrings("mine, changed", try book.textAt(cell(0, 0)));
}

test "text still being typed when a save or export finishes is not lost to a waiting close" {
    if (!gtkReady()) return error.SkipZigTest;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const folder = try tmp.dir.realPathFileAlloc(std.testing.io, ".", std.testing.allocator);
    defer std.testing.allocator.free(folder);
    const path = try std.fs.path.join(std.testing.allocator, &.{ folder, "book.zksheet" });
    defer std.testing.allocator.free(path);
    const csv_path = try std.fs.path.join(std.testing.allocator, &.{ folder, "out.csv" });
    defer std.testing.allocator.free(csv_path);
    var m: Mounted = undefined;
    try m.init();
    defer m.deinit();
    const gv = &m.gv;
    try m.book.put(cell(0, 0), "saved");

    // Close, Save, and then a new edit left open while the file is written.
    gv.next = .close;
    gv.saveTo(path);
    gv.viewport.goTo(cell(1, 0));
    gv.editInPlace();
    m.typeText("draft");
    try m.book.finish();
    try expect(!gv.may_close and gv.isDirty());
    try expectEqualStrings("draft", try m.book.textAt(cell(1, 0)));
    // It was asked about again rather than closed over.
    try expectEqual(.close, gv.next);
    gv.resolve(.cancel);

    // The same for a close that waited on an export of a saved workbook.
    gv.save();
    try m.book.finish();
    try expect(!gv.isDirty());
    gv.exportTo(csv_path);
    try expect(!gv.requestClose());
    gv.viewport.goTo(cell(2, 0));
    gv.editInPlace();
    m.typeText("second draft");
    try m.book.finish();
    try expect(!gv.may_close and gv.isDirty());
    try expectEqualStrings("second draft", try m.book.textAt(cell(2, 0)));
    gv.resolve(.cancel);

    // An edit the workbook refuses keeps the window open, with its text.
    gv.save();
    try m.book.finish();
    gv.next = .close;
    gv.saveTo(path);
    gv.viewport.goTo(cell(3, 0));
    gv.editInPlace();
    m.typeText("refused");
    const room = m.book.grid.limits.max_content_bytes;
    m.book.grid.limits.max_content_bytes = 0;
    try m.book.finish();
    m.book.grid.limits.max_content_bytes = room;
    try expect(!gv.may_close and gv.next == .none);
    try expectEqual(ed.Mode.editing, gv.editor.mode());
    try expectEqualStrings("refused", m.fieldText());
    gv.cancelEdit();
    try m.close();
}
