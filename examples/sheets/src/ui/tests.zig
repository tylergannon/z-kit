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

    /// Stores typed text in a cell. A model that cannot store yet skips the test.
    fn put(self: *Workbook, coord: t.CellCoord, text: []const u8) !void {
        try self.set(coord, .{ .content = ed.recognize(text).content });
    }

    fn set(self: *Workbook, coord: t.CellCoord, after: t.Cell) !void {
        const range = t.Range.init(.first, coord, coord);
        self.doc().submit(.{
            .changes = &.{.{ .address = self.at(coord), .before = try self.grid.read(self.at(coord)), .after = after }},
            .selection_before = range,
            .selection_after = range,
        }) catch |err| return if (err == error.Unsupported) error.SkipZigTest else err;
    }

    fn textAt(self: *Workbook, coord: t.CellCoord) ![]const u8 {
        return switch ((try self.grid.read(self.at(coord))).content) {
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
    const nothing: ?t.EditDelta = try book.doc().undo();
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
    const nothing: ?t.EditDelta = try book.doc().undo();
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

    const undone = (try sheet.book.doc().undo()).?;
    try expectEqual(4, undone.changes.len);
    try expectEqualStrings("left", try sheet.book.textAt(cell(0, 0)));
    try expectEqualStrings("", try sheet.book.textAt(cell(3, 1)));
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

test "the status bar totals count numbers only and average what they counted" {
    var totals: view.Totals = .{};
    for ([_]t.Value{ .{ .number = 1 }, .{ .number = 2.5 }, .{ .text = "x" }, .blank, .{ .boolean = true }, .{ .number = 1e16 }, .{ .number = -1e16 } }) |value| {
        totals.add(value);
    }
    try expectEqual(3.5, totals.sum());
    // Count in the status bar is this: the cells that hold a number.
    try expectEqual(4, totals.numbers);
    try expectEqual(6, totals.filled);
    try expectEqual(0.875, totals.average().?);
    const none: view.Totals = .{};
    try expect(none.average() == null);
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
