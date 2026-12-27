//! Proves that spreadsheet files, delimited text and saved workbooks, import safely and round-trip.
const std = @import("std");
const csv = @import("csv.zig");
const workbook = @import("workbook.zig");
const g = @import("reactive_graph");
const t = @import("../types.zig");
const Grid = @import("../model/grid.zig").Grid;

const limits: t.WorkbookLimits = .{
    .max_cells = 128,
    .max_cell_bytes = 1024,
    .max_content_bytes = 8192,
    .max_history_bytes = 0,
    .max_import_bytes = 8192,
};

fn expectText(table: csv.Table, expected: []const []const []const u8) !void {
    try std.testing.expectEqual(expected.len, table.len);
    for (expected, table) |expected_row, row| {
        try std.testing.expectEqual(expected_row.len, row.len);
        for (expected_row, row) |expected_cell, cell| {
            try std.testing.expect(cell == .text);
            try std.testing.expectEqualStrings(expected_cell, cell.text);
        }
    }
}

test "CSV preserves RFC-4180 escapes, multiline fields, ragged records and trailing empties" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const input = "\"a,b\",\"say \"\"hi\"\"\",\"CR\rLF\nCRLF\r\nend\",\r\n\nshort\na,b,\n,,\r\n";
    const table = try csv.decode(arena.allocator(), input, .{}, limits);
    try expectText(table, &.{
        &.{ "a,b", "say \"hi\"", "CR\rLF\nCRLF\r\nend", "" },
        &.{""},
        &.{"short"},
        &.{ "a", "b", "" },
        &.{ "", "", "" },
    });
    try expectText(try csv.decode(arena.allocator(), "", .{}, limits), &.{});
    try expectText(try csv.decode(arena.allocator(), "\r\n", .{}, limits), &.{&.{""}});
    try expectText(try csv.decode(arena.allocator(), "a,b,", .{}, limits), &.{&.{ "a", "b", "" }});
    try expectText(try csv.decode(arena.allocator(), "a,\"\"\"\"", .{}, limits), &.{&.{ "a", "\"" }});
}

test "CSV text mode keeps formula-like values, numeric spellings and whitespace literal" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var input = "007,01234,1234567890123456789,+1 (415) 555-0100,=SUM(A1:A5),+1+1,-1+1,@cmd,=1+2,  text  ,FALSE,2024-02-29,".*;
    const table = try csv.decode(arena.allocator(), &input, .{}, limits);
    @memset(&input, 'x');
    try expectText(table, &.{&.{
        "007",  "01234", "1234567890123456789", "+1 (415) 555-0100", "=SUM(A1:A5)", "+1+1", "-1+1",
        "@cmd", "=1+2",  "  text  ",            "FALSE",             "2024-02-29",  "",
    }});
}

test "CSV accepts Unicode and strips only the initial UTF-8 BOM" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const input = "\xef\xbb\xbf\"名,🙂\",café\n\xef\xbb\xbfkept";
    try expectText(try csv.decode(arena.allocator(), input, .{}, limits), &.{
        &.{ "名,🙂", "café" },
        &.{"\xef\xbb\xbfkept"},
    });
    try expectText(try csv.decode(arena.allocator(), "\xef\xbb\xbf", .{}, limits), &.{});
}

fn expectDiagnostic(
    expected_error: anyerror,
    input: []const u8,
    options: csv.Options,
    import_limits: t.WorkbookLimits,
    expected_position: csv.Diagnostic,
) !void {
    var diagnostic: ?csv.Diagnostic = null;
    try std.testing.expectError(expected_error, csv.decodeWithDiagnostics(
        std.testing.allocator,
        input,
        options,
        import_limits,
        &diagnostic,
    ));
    try std.testing.expectEqual(expected_position, diagnostic.?);
}

test "CSV locates bad UTF-8, quote syntax and record endings" {
    try expectDiagnostic(error.InvalidUtf8, "\xef\xbb\xbfx\r\na,\xc3(", .{}, limits, .{
        .line = 2,
        .column = 3,
        .byte_offset = 8,
    });
    try expectDiagnostic(error.InvalidUtf8, "🙂,\xf0\x9f", .{}, limits, .{
        .line = 1,
        .column = 6,
        .byte_offset = 5,
    });
    try expectDiagnostic(error.MalformedQuote, "valid\r\na,b\"c\n", .{}, limits, .{
        .line = 2,
        .column = 4,
        .byte_offset = 10,
    });
    try expectDiagnostic(error.MalformedQuote, "\"x\r\ny\" z", .{}, limits, .{
        .line = 2,
        .column = 3,
        .byte_offset = 6,
    });
    try expectDiagnostic(error.MalformedQuote, "\"abc\r\n", .{}, limits, .{
        .line = 2,
        .column = 1,
        .byte_offset = 6,
    });
    try expectDiagnostic(error.InvalidLineEnding, "one\rtwo", .{}, limits, .{
        .line = 1,
        .column = 4,
        .byte_offset = 3,
    });
    try std.testing.expectError(error.InvalidUtf8, csv.decode(std.testing.allocator, "\xff", .{}, limits));
}

test "CSV detects comma, tabs and semicolon comma-decimal dialects outside quotes" {
    const tsv = csv.detect("\xef\xbb\xbfkey\t\"a,b;c\"\tlast\nrow\t\"line\nnext\"\t");
    try std.testing.expectEqual(@as(u8, '\t'), tsv.delimiter);
    try std.testing.expectEqual(@as(u8, '.'), tsv.decimal_separator);
    const plain_csv = csv.detect("key,value\nred; blue,1.25\n");
    try std.testing.expectEqual(@as(u8, ','), plain_csv.delimiter);
    const csv_like_numbers = csv.detect("1,2;3,4\n5,6;7,8");
    try std.testing.expectEqual(@as(u8, ';'), csv_like_numbers.delimiter);
    try std.testing.expectEqual(@as(u8, ','), csv_like_numbers.decimal_separator);
    const plain_semicolon = csv.detect("name;value\nfoo;1.25");
    try std.testing.expectEqual(@as(u8, ';'), plain_semicolon.delimiter);
    try std.testing.expectEqual(@as(u8, '.'), plain_semicolon.decimal_separator);
    const no_separator = csv.detect("\"only, ;\t one\"");
    try std.testing.expectEqual(@as(u8, ','), no_separator.delimiter);
    try std.testing.expectEqual(csv.Options{}, csv.detect(""));
}

test "CSV infer converts localized scalars while preserving IDs and formula-like text" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const input = "number;negative;enabled;disabled;date;leading;long;formula;at;plus;phone\r\n" ++
        "3,125;-0,25e+2;TRUE;false;2024-02-29;007;1234567890123456;=1+1;@foo;+1+1;+14155550100";
    var options = csv.detect(input);
    try std.testing.expectEqual(@as(u8, ';'), options.delimiter);
    try std.testing.expectEqual(@as(u8, ','), options.decimal_separator);
    try std.testing.expectEqual(.text, options.mode);
    options.header = true;
    options.mode = .infer;
    const table = try csv.decode(arena.allocator(), input, options, limits);
    try std.testing.expectEqual(1, table.len);
    const row = table[0];
    try std.testing.expectEqual(3.125, row[0].number);
    try std.testing.expectEqual(-25, row[1].number);
    try std.testing.expectEqual(true, row[2].boolean);
    try std.testing.expectEqual(false, row[3].boolean);
    try std.testing.expectEqual(t.Value{ .date = .{ .year = 2024, .month = 2, .day = 29 } }, row[4]);
    try expectText(&.{row[5..]}, &.{&.{ "007", "1234567890123456", "=1+1", "@foo", "+1+1", "+14155550100" }});
}

test "CSV infer leaves ambiguous and unrepresentable text intact" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const input = "01234,2023-02-29,1900-02-29,0000-01-01,+1,-1+1,1_000,0x10,1e999,1e-999,NaN, 1,00.5,";
    try expectText(try csv.decode(arena.allocator(), input, .{ .mode = .infer }, limits), &.{&.{
        "01234", "2023-02-29", "1900-02-29", "0000-01-01", "+1", "-1+1", "1_000", "0x10", "1e999", "1e-999", "NaN", " 1", "00.5", "",
    }});
    const converted = try csv.decode(arena.allocator(), "-.5,1.23,2000-02-29,999999999999999,0e-999", .{ .mode = .infer }, limits);
    try std.testing.expectEqual(-0.5, converted[0][0].number);
    try std.testing.expectEqual(1.23, converted[0][1].number);
    try std.testing.expectEqual(@as(i32, 2000), converted[0][2].date.year);
    try std.testing.expectEqual(999999999999999, converted[0][3].number);
    try std.testing.expectEqual(0, converted[0][4].number);
    const comma_decimal = try csv.decode(arena.allocator(), "\"1,25\",1.25", .{ .mode = .infer, .decimal_separator = ',' }, limits);
    try std.testing.expectEqual(1.25, comma_decimal[0][0].number);
    try std.testing.expectEqualStrings("1.25", comma_decimal[0][1].text);
}

test "CSV header skips one logical record after validating and counting it" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const options: csv.Options = .{ .header = true };
    const input = "\"column\nname\",amount\r\nfirst,007\r\n";
    try expectText(try csv.decode(arena.allocator(), input, options, limits), &.{&.{ "first", "007" }});
    try expectText(try csv.decode(arena.allocator(), "header", options, limits), &.{});
    try expectText(try csv.decode(arena.allocator(), "\nfirst", options, limits), &.{&.{"first"}});
    try expectDiagnostic(error.MalformedQuote, "first,he\"ader\n", options, limits, .{
        .line = 1,
        .column = 9,
        .byte_offset = 8,
    });
}

test "CSV limits cover original bytes, decoded cell bytes and every field" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var small = limits;
    small.max_import_bytes = 4;
    try expectText(try csv.decode(arena.allocator(), "=1+2", .{}, small), &.{&.{"=1+2"}});
    try expectDiagnostic(error.ImportLimit, "abc\nZ", .{}, small, .{
        .line = 2,
        .column = 1,
        .byte_offset = 4,
    });
    try expectDiagnostic(error.ImportLimit, "\xef\xbb\xbfhi", .{}, small, .{
        .line = 1,
        .column = 2,
        .byte_offset = 4,
    });

    small = limits;
    small.max_cell_bytes = 3;
    try expectText(try csv.decode(arena.allocator(), "\"a\"\"b\",é", .{}, small), &.{&.{ "a\"b", "é" }});
    try expectDiagnostic(error.CellLimit, "ok,\"a\"\"bc\"", .{}, small, .{
        .line = 1,
        .column = 9,
        .byte_offset = 8,
    });
    try expectDiagnostic(error.CellLimit, "long heading,ok\n", .{ .header = true }, small, .{
        .line = 1,
        .column = 4,
        .byte_offset = 3,
    });
    small.max_cell_bytes = 1;
    try expectDiagnostic(error.CellLimit, "é", .{}, small, .{
        .line = 1,
        .column = 2,
        .byte_offset = 1,
    });

    small = limits;
    small.max_cells = 4;
    try expectText(try csv.decode(arena.allocator(), "a,b,\n\n", .{}, small), &.{
        &.{ "a", "b", "" }, &.{""},
    });
    try expectDiagnostic(error.CellLimit, "a,b,\n\nx", .{ .header = true }, small, .{
        .line = 3,
        .column = 1,
        .byte_offset = 6,
    });
    small.max_cells = 2;
    try expectDiagnostic(error.CellLimit, "a,b,", .{}, small, .{
        .line = 1,
        .column = 5,
        .byte_offset = 4,
    });
    small.max_cells = 0;
    small.max_cell_bytes = 0;
    try expectText(try csv.decode(arena.allocator(), "", .{}, small), &.{});
    try expectDiagnostic(error.CellLimit, "\n", .{}, small, .{
        .line = 1,
        .column = 1,
        .byte_offset = 0,
    });
}

test "CSV export quotes exact text and round-trips Unicode, BOM, newlines and ragged rows" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const table: csv.Table = &.{
        &.{ .{ .text = "\xef\xbb\xbfliteral" }, .{ .text = "a,b" }, .{ .text = "say \"hi\"" }, .blank },
        &.{ .{ .text = "CR\rLF\nCRLF\r\n終" }, .{ .text = "" } },
        &.{.{ .text = "=1+2" }},
        &.{.blank},
    };
    var buffer: [1024]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    try csv.encode(&writer, table, .{});
    try std.testing.expectEqualStrings(
        "\"\xef\xbb\xbfliteral\",\"a,b\",\"say \"\"hi\"\"\",\r\n\"CR\rLF\nCRLF\r\n終\",\r\n=1+2\r\n\"\"",
        writer.buffered(),
    );
    try expectText(try csv.decode(arena.allocator(), writer.buffered(), .{}, limits), &.{
        &.{ "\xef\xbb\xbfliteral", "a,b", "say \"hi\"", "" },
        &.{ "CR\rLF\nCRLF\r\n終", "" },
        &.{"=1+2"},
        &.{""},
    });

    writer = .fixed(&buffer);
    try csv.encode(&writer, &.{&.{ .{ .text = "col" }, .{ .text = "with\ttab" }, .{ .text = "with,comma" }, .blank }}, .{
        .delimiter = '\t',
        .header = true,
    });
    try std.testing.expectEqualStrings("col\t\"with\ttab\"\twith,comma\t", writer.buffered());
    try expectText(try csv.decode(arena.allocator(), writer.buffered(), .{ .delimiter = '\t' }, limits), &.{
        &.{ "col", "with\ttab", "with,comma", "" },
    });
    writer = .fixed(&buffer);
    try csv.encode(&writer, &.{}, .{});
    try std.testing.expectEqualStrings("", writer.buffered());
    try std.testing.expectError(error.EmptyRow, csv.encode(&writer, &.{&.{}}, .{}));
}

test "CSV export formats scalars using the selected locale and round-trips f64 precision" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const values = [_]t.Value{
        .{ .number = 12.5 },                               .{ .boolean = true },               .{ .boolean = false },
        .{ .date = .{ .year = 7, .month = 2, .day = 3 } }, .{ .err = .{ .code = .div_zero } }, .blank,
    };
    var buffer: [1024]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    try csv.encode(&writer, &.{&values}, .{ .delimiter = ';', .decimal_separator = ',' });
    try std.testing.expectEqualStrings("12,5;TRUE;FALSE;0007-02-03;#DIV/0!;", writer.buffered());
    writer = .fixed(&buffer);
    try csv.encode(&writer, &.{&values}, .{ .decimal_separator = ',' });
    try std.testing.expectEqualStrings("\"12,5\",TRUE,FALSE,0007-02-03,#DIV/0!,", writer.buffered());

    const numbers = [_]f64{ 1.0000000000000002, -0.0, std.math.floatTrueMin(f64), std.math.floatMin(f64), std.math.floatMax(f64) };
    var row: [numbers.len]t.Value = undefined;
    for (numbers, &row) |number, *cell| cell.* = .{ .number = number };
    for ([_]u8{ '.', ',' }) |decimal_separator| {
        const options: csv.Options = .{ .delimiter = ';', .decimal_separator = decimal_separator, .mode = .infer };
        writer = .fixed(&buffer);
        try csv.encode(&writer, &.{&row}, options);
        const decoded = try csv.decode(arena.allocator(), writer.buffered(), options, limits);
        try std.testing.expectEqual(1, decoded.len);
        try std.testing.expectEqual(numbers.len, decoded[0].len);
        for (numbers, decoded[0]) |number, actual| {
            try std.testing.expect(actual == .number);
            try std.testing.expectEqual(@as(u64, @bitCast(number)), @as(u64, @bitCast(actual.number)));
        }
    }
}

test "CSV rejects invalid options and clears an old diagnostic on success" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diagnostic: ?csv.Diagnostic = .{ .line = 1, .column = 1, .byte_offset = 0 };
    _ = try csv.decodeWithDiagnostics(arena.allocator(), "", .{}, limits, &diagnostic);
    try std.testing.expectEqual(null, diagnostic);
    try std.testing.expectError(error.InvalidDelimiter, csv.decode(arena.allocator(), "a", .{ .delimiter = '"' }, limits));
    try std.testing.expectError(error.InvalidDecimalSeparator, csv.decode(arena.allocator(), "a", .{ .decimal_separator = '/' }, limits));
}

fn allocationCase(allocator: std.mem.Allocator) !void {
    const table = try csv.decode(
        allocator,
        "title;value\r\n\"quoted\"\" field\";1,25;\r\nother;007",
        .{ .delimiter = ';', .decimal_separator = ',', .mode = .infer, .header = true },
        limits,
    );
    defer {
        for (table) |row| {
            for (row) |cell| if (cell == .text) allocator.free(cell.text);
            allocator.free(row);
        }
        allocator.free(table);
    }
    try std.testing.expectEqual(2, table.len);
    try std.testing.expectEqualStrings("quoted\" field", table[0][0].text);
    try std.testing.expectEqual(1.25, table[0][1].number);
    try expectText(&.{table[1]}, &.{&.{ "other", "007" }});
}

test "CSV releases partially decoded records at every allocation failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, allocationCase, .{});
}

test "CSV charges only retained decoded text against the workbook budget" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var small = limits;
    small.max_cell_bytes = 4;
    small.max_content_bytes = 5;
    const options: csv.Options = .{ .mode = .infer, .header = true };
    const table = try csv.decode(arena.allocator(), "head\n1234,\"a\"\"b\",é", options, small);
    try std.testing.expectEqual(1234, table[0][0].number);
    try std.testing.expectEqualStrings("a\"b", table[0][1].text);
    try expectDiagnostic(error.CellLimit, "head\n1234,abc\nxyz", options, small, .{ .line = 3, .column = 1, .byte_offset = 14 });
}

test "CSV locates the first column or output row outside the sheet" {
    var large = limits;
    large.max_cells = t.WorkbookLimits.rows + 2;
    large.max_import_bytes = large.max_cells;
    const columns = t.WorkbookLimits.columns;
    const wide: [columns]u8 = @splat(',');
    try expectDiagnostic(error.OutOfBounds, &wide, .{ .header = true }, large, .{
        .line = 1,
        .column = columns + 1,
        .byte_offset = columns,
    });
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const lines = try arena.allocator().alloc(u8, large.max_import_bytes);
    @memset(lines, '\n');
    var diagnostic: ?csv.Diagnostic = null;
    try std.testing.expectError(error.OutOfBounds, csv.decodeWithDiagnostics(arena.allocator(), lines, .{ .header = true }, large, &diagnostic));
    try std.testing.expectEqual(csv.Diagnostic{ .line = lines.len, .column = 1, .byte_offset = lines.len - 1 }, diagnostic.?);
}

// Workbook files

const wide_limits: t.WorkbookLimits = .{
    .max_cells = 128,
    .max_cell_bytes = 1024,
    .max_content_bytes = 8192,
    .max_history_bytes = 0,
    .max_import_bytes = 1 << 16,
};

/// A reactive graph and a view arena, enough to hold grids without an engine.
const Session = struct {
    rt: g.Runtime,
    owner: g.Owner,
    arena: std.heap.ArenaAllocator,

    fn init(self: *Session, gpa: std.mem.Allocator) !void {
        self.rt = .init(gpa);
        errdefer self.rt.deinit();
        self.owner = try .new(&self.rt);
        self.arena = .init(gpa);
    }

    fn deinit(self: *Session) void {
        self.arena.deinit();
        self.owner.deinit();
        std.testing.expectEqual(g.Stats{}, self.rt.stats) catch @panic("live reactive state after close");
        self.rt.deinit();
    }

    fn decode(self: *Session, bytes: []const u8, budget: t.WorkbookLimits) !workbook.Opened {
        return workbook.decode(self.arena.allocator(), bytes, self.owner, budget);
    }

    fn refuse(self: *Session, expected: anyerror, bytes: []const u8) !void {
        try self.refuseUnder(expected, bytes, wide_limits);
    }

    fn refuseUnder(self: *Session, expected: anyerror, bytes: []const u8, budget: t.WorkbookLimits) !void {
        const owners = self.rt.stats.owners;
        try std.testing.expectError(expected, self.decode(bytes, budget));
        try std.testing.expectEqual(owners, self.rt.stats.owners);
    }
};

fn cellAt(sheet: u32, row: u32, col: u16) t.Address {
    return .{ .sheet = @fromBackingInt(sheet), .cell = .{ .row = row, .col = col } };
}

fn put(grid: *Grid, at: t.Address, content: t.CellContent, format: t.Format) !void {
    try grid.apply(&.{.{ .address = at, .before = .{}, .after = .{ .content = content, .format = format } }});
}

fn literal(value: t.Value) t.CellContent {
    return .{ .literal = value };
}

fn expectSameCell(expected: t.Cell, actual: t.Cell) !void {
    try std.testing.expectEqualDeep(expected, actual);
    // Equal floats can differ in bits, and a NaN never equals itself.
    if (expected.content == .literal and expected.content.literal == .number) try std.testing.expectEqual(
        @as(u64, @bitCast(expected.content.literal.number)),
        @as(u64, @bitCast(actual.content.literal.number)),
    );
}

fn expectSameGrid(expected: *const Grid, actual: *const Grid) !void {
    try std.testing.expectEqual(expected.sheets().len, actual.sheets().len);
    for (expected.sheets(), actual.sheets()) |a, b| {
        try std.testing.expectEqual(a.id, b.id);
        try std.testing.expectEqualStrings(a.name, b.name);
        try std.testing.expectEqual(a.bounds, b.bounds);
    }
    try std.testing.expectEqual(expected.cellCount(), actual.cellCount());
    try std.testing.expectEqual(expected.contentByteCount(), actual.contentByteCount());
    for (expected.populatedAddresses()) |at| {
        try expectSameCell(try expected.read(at), try actual.read(at));
        try std.testing.expectEqualSlices(t.SheetId, expected.sheetBindings(at), actual.sheetBindings(at));
    }
}

/// Encoding is deterministic, so equal bytes prove an equal workbook.
fn expectRoundTrip(session: *Session, grid: *const Grid, view: workbook.View) !void {
    const gpa = std.testing.allocator;
    const bytes = try workbook.encode(gpa, grid, view);
    defer gpa.free(bytes);
    var opened = try session.decode(bytes, wide_limits);
    defer opened.grid.deinit();
    try expectSameGrid(grid, &opened.grid);
    try std.testing.expectEqualDeep(view, opened.view);
    const again = try workbook.encode(gpa, &opened.grid, opened.view);
    defer gpa.free(again);
    try std.testing.expectEqualSlices(u8, bytes, again);
}

const sample_view: workbook.View = .{ .active_sheet = @fromBackingInt(2), .sheets = &.{
    .{
        .sheet = .first,
        .column_widths = &.{ .{ .index = 0, .size = 12 }, .{ .index = 16_383, .size = 1600 } },
        .row_heights = &.{.{ .index = 999_999, .size = 65_535 }},
        .frozen_rows = 1,
        .frozen_cols = 2,
        .selection = .{
            .kind = .rows,
            .anchor = .{ .row = 9, .col = 0 },
            .cursor = .{ .row = 4, .col = 16_383 },
            .active = .{ .row = 9, .col = 0 },
        },
        .scroll_x = 104,
        .scroll_y = 25_999_000,
    },
    .{ .sheet = @fromBackingInt(3), .selection = .{ .kind = .all, .cursor = .{ .row = 999_999, .col = 16_383 } } },
} };

/// Every kind of content and format, on three sheets.
fn fillSample(grid: *Grid) !void {
    try grid.renameSheet(.first, "Données 表");
    const second = try grid.addSheetNamed("Sheet1");
    _ = try grid.addSheetNamed("it's");
    try put(grid, cellAt(1, 999_999, 16_383), literal(.{ .number = 1.5 }), .{});
    try put(grid, cellAt(1, 0, 1), literal(.{ .text = "" }), .{});
    try put(grid, cellAt(1, 0, 0), literal(.{ .text = "naïve 🙂\r\n\t\x00終" }), .{ .style = .{ .wrap = true } });
    try put(grid, cellAt(1, 1, 0), .{ .formula = "=SUM(Sheet1!A1:B2)+Absent!C3*'it''s'!A1" }, .{ .number = .percent });
    try put(grid, cellAt(1, 2, 0), .{ .formula = "=1+(" }, .{});
    try put(grid, cellAt(2, 0, 0), literal(.{ .boolean = true }), .{});
    try put(grid, cellAt(2, 0, 1), literal(.{ .boolean = false }), .{});
    try put(grid, cellAt(2, 1, 0), literal(.{ .date = .{ .year = 2024, .month = 2, .day = 29 } }), .{ .number = .date });
    try put(grid, cellAt(2, 1, 1), literal(.{ .err = .{ .code = .na } }), .{});
    try put(grid, cellAt(3, 5, 5), literal(.blank), .{ .style = .{ .fill_rgb = 0 } });
    // The formula above keeps meaning the second sheet, under any name.
    try grid.renameSheet(second, "Renamed");
    _ = try grid.addSheetNamed("Sheet1");
}

/// Makes a damaged body pass the envelope checks.
fn reseal(bytes: []u8) void {
    std.mem.writeInt(u64, bytes[12..20], bytes.len - workbook.header_len, .little);
    var crc: std.hash.Crc32 = .init();
    crc.update(bytes[0..20]);
    crc.update(bytes[24..]);
    std.mem.writeInt(u32, bytes[20..24], crc.final(), .little);
}

test "a workbook keeps every sheet, cell, binding and view setting" {
    var s: Session = undefined;
    try s.init(std.testing.allocator);
    defer s.deinit();
    var grid = try Grid.init(s.owner, wide_limits);
    defer grid.deinit();
    try expectRoundTrip(&s, &grid, .{});
    try fillSample(&grid);
    try expectRoundTrip(&s, &grid, .{});
    try expectRoundTrip(&s, &grid, sample_view);
}

test "a workbook keeps the exact bits of every number" {
    var s: Session = undefined;
    try s.init(std.testing.allocator);
    defer s.deinit();
    var grid = try Grid.init(s.owner, wide_limits);
    defer grid.deinit();
    const numbers = [_]f64{
        0,                  -0.0,                       1e300,                   -1e300,                 0.1,
        1.0000000000000002, std.math.floatTrueMin(f64), -std.math.floatMin(f64), std.math.floatMax(f64), 9007199254740991,
        std.math.inf(f64),  -std.math.inf(f64),         0x0.fffffffffffffp-1022,
    };
    for (numbers, 0..) |number, i| try put(&grid, cellAt(1, @intCast(i), 0), literal(.{ .number = number }), .{});
    try expectRoundTrip(&s, &grid, .{});

    const nan: f64 = @bitCast(@as(u64, 0x7ff8_0000_dead_beef));
    try put(&grid, cellAt(1, 0, 0), literal(.{ .number = nan }), .{});
    const bytes = try workbook.encode(std.testing.allocator, &grid, .{});
    defer std.testing.allocator.free(bytes);
    var opened = try s.decode(bytes, wide_limits);
    defer opened.grid.deinit();
    const actual = (try opened.grid.read(cellAt(1, 0, 0))).content.literal.number;
    try std.testing.expectEqual(@as(u64, @bitCast(nan)), @as(u64, @bitCast(actual)));
}

test "a workbook keeps each format field on its own and all of them together" {
    var s: Session = undefined;
    try s.init(std.testing.allocator);
    defer s.deinit();
    var grid = try Grid.init(s.owner, wide_limits);
    defer grid.deinit();
    var row: u32 = 0;
    const formats = [_]t.Format{
        .{ .decimals = 0 },
        .{ .decimals = 255 },
        .{ .currency = "EUR".* },
        .{ .currency = "€".* },
        .{ .style = .{ .bold = true } },
        .{ .style = .{ .italic = true } },
        .{ .style = .{ .underline = true } },
        .{ .style = .{ .wrap = true } },
        .{ .style = .{ .text_rgb = 0 } },
        .{ .style = .{ .fill_rgb = 0xffffff } },
        .{ .style = .{ .borders = .{ .top = true } } },
        .{ .style = .{ .borders = .{ .right = true } } },
        .{ .style = .{ .borders = .{ .bottom = true } } },
        .{ .style = .{ .borders = .{ .left = true } } },
        .{ .number = .currency, .decimals = 3, .currency = "JPY".*, .style = .{
            .bold = true,
            .italic = true,
            .underline = true,
            .text_rgb = 0x123456,
            .fill_rgb = 0xabcdef,
            .alignment = .right,
            .wrap = true,
            .borders = .{ .top = true, .right = true, .bottom = true, .left = true },
        } },
    };
    for (formats) |format| {
        try put(&grid, cellAt(1, row, 0), literal(.blank), format);
        try put(&grid, cellAt(1, row, 1), literal(.{ .number = 1 }), format);
        row += 1;
    }
    for (std.enums.values(t.NumberFormat)) |number| {
        try put(&grid, cellAt(1, row, 0), literal(.{ .number = 2 }), .{ .number = number });
        row += 1;
    }
    for (std.enums.values(@FieldType(t.Style, "alignment"))) |alignment| {
        try put(&grid, cellAt(1, row, 0), .{ .formula = "=1" }, .{ .style = .{ .alignment = alignment } });
        row += 1;
    }
    for (std.enums.values(t.ErrorCode)) |code| {
        try put(&grid, cellAt(1, row, 0), literal(.{ .err = .{ .code = code } }), .{});
        try put(&grid, cellAt(1, row, 1), literal(.{ .err = .{ .code = code, .origin = cellAt(7, 999_999, 16_383) } }), .{});
        row += 1;
    }
    try expectRoundTrip(&s, &grid, .{});
}

test "a renamed sheet's formulas still point at it after reopening" {
    var s: Session = undefined;
    try s.init(std.testing.allocator);
    defer s.deinit();
    var grid = try Grid.init(s.owner, wide_limits);
    defer grid.deinit();
    const old = try grid.addSheetNamed("Old");
    const missing: t.SheetId = @fromBackingInt(0);
    const at = cellAt(1, 0, 0);
    try put(&grid, at, .{ .formula = "=Old!A1+Absent!A1" }, .{});
    try grid.renameSheet(old, "New");
    _ = try grid.addSheetNamed("Old");
    _ = try grid.addSheetNamed("Absent");
    try std.testing.expectEqualSlices(t.SheetId, &.{ old, missing }, grid.sheetBindings(at));
    const bytes = try workbook.encode(std.testing.allocator, &grid, .{});
    defer std.testing.allocator.free(bytes);
    var opened = try s.decode(bytes, wide_limits);
    defer opened.grid.deinit();
    try std.testing.expectEqualSlices(t.SheetId, &.{ old, missing }, opened.grid.sheetBindings(at));
}

test "a workbook larger than one load batch keeps its bindings and order" {
    var s: Session = undefined;
    try s.init(std.testing.allocator);
    defer s.deinit();
    var large = wide_limits;
    large.max_cells = 2000;
    large.max_content_bytes = 1 << 16;
    var grid = try Grid.init(s.owner, large);
    defer grid.deinit();
    const old = try grid.addSheetNamed("Old");
    // Entered backwards, so the saved order is not the entry order.
    for (0..1000) |i| {
        const row: u32 = @intCast(999 - i);
        try put(&grid, cellAt(1, row, 1), .{ .formula = "=Old!A1" }, .{});
        try put(&grid, cellAt(2, row, 0), literal(.{ .number = @floatFromInt(row) }), .{});
    }
    try grid.renameSheet(old, "New");
    const bytes = try workbook.encode(std.testing.allocator, &grid, .{});
    defer std.testing.allocator.free(bytes);
    var opened = try s.decode(bytes, large);
    defer opened.grid.deinit();
    try expectSameGrid(&grid, &opened.grid);
}

test "version 1 workbook bytes never change" {
    var s: Session = undefined;
    try s.init(std.testing.allocator);
    defer s.deinit();
    var grid = try Grid.init(s.owner, wide_limits);
    defer grid.deinit();
    try put(&grid, cellAt(1, 1, 2), .{ .formula = "=Sheet1!A1" }, .{
        .number = .currency,
        .decimals = 2,
        .currency = "EUR".*,
        .style = .{ .bold = true, .fill_rgb = 0x010203, .alignment = .center, .borders = .{ .bottom = true } },
    });
    try put(&grid, cellAt(1, 0, 0), literal(.{ .number = 1 }), .{});
    try put(&grid, cellAt(1, 0, 1), literal(.{ .err = .{ .code = .cycle, .origin = cellAt(1, 3, 4) } }), .{});
    try put(&grid, cellAt(1, 0, 2), literal(.{ .date = .{ .year = 2024, .month = 2, .day = 29 } }), .{});
    try put(&grid, cellAt(1, 0, 3), literal(.{ .text = "é" }), .{});
    try put(&grid, cellAt(1, 0, 4), literal(.{ .boolean = true }), .{});
    const view: workbook.View = .{ .sheets = &.{.{
        .sheet = .first,
        .column_widths = &.{.{ .index = 3, .size = 200 }},
        .frozen_rows = 1,
        .selection = .{ .kind = .columns, .cursor = .{ .row = 999_999, .col = 0 } },
        .scroll_y = 26,
    }} };
    const body = "\x01\x00\x00\x00" ++ "\x01\x00\x00\x00" ++ // active sheet, sheet count
        "\x01\x00\x00\x00" ++ "\x06\x00\x00\x00Sheet1" ++ "\x01" ++ // ID, name, has a view
        "\x01\x00\x00\x00" ++ "\x03\x00\x00\x00\xc8\x00" ++ "\x00\x00\x00\x00" ++ // widths, heights
        "\x01\x00\x00\x00" ++ "\x00\x00" ++ // frozen
        "\x02" ++ "\x00\x00\x00\x00\x00\x00" ++ "\x3f\x42\x0f\x00\x00\x00" ++ "\x00\x00\x00\x00\x00\x00" ++ // selection
        "\x00\x00\x00\x00\x00\x00\x00\x00" ++ "\x00\x00\x00\x00\x00\x00\x3a\x40" ++ // scroll
        "\x06\x00\x00\x00\x00\x00\x00\x00" ++ // cell count
        "\x00\x00\x00\x00\x00\x00" ++ "\x01" ++ "\x00\x00\x00\x00\x00\x00\xf0\x3f" ++
        "\x00\x00\x00\x00\x01\x00" ++ "\x05" ++ "\x06\x01" ++ "\x01\x00\x00\x00" ++ "\x03\x00\x00\x00\x04\x00" ++
        "\x00\x00\x00\x00\x02\x00" ++ "\x04" ++ "\xe8\x07\x00\x00\x02\x1d" ++
        "\x00\x00\x00\x00\x03\x00" ++ "\x02" ++ "\x02\x00\x00\x00é" ++
        "\x00\x00\x00\x00\x04\x00" ++ "\x03" ++ "\x01" ++
        "\x01\x00\x00\x00\x02\x00" ++ "\x86" ++ "\x03\x02\x04\xb1" ++ "\x02EUR\x03\x02\x01" ++
        "\x0a\x00\x00\x00=Sheet1!A1" ++ "\x01\x00\x00\x00" ++ "\x01\x00\x00\x00";
    var expected = (workbook.magic ++ "\x01\x00\x00\x00" ++ @as([12]u8, @splat(0)) ++ body).*;
    reseal(&expected);
    const bytes = try workbook.encode(std.testing.allocator, &grid, view);
    defer std.testing.allocator.free(bytes);
    try std.testing.expectEqualSlices(u8, &expected, bytes);
}

test "a damaged workbook file is refused at every byte" {
    var s: Session = undefined;
    try s.init(std.testing.allocator);
    defer s.deinit();
    var grid = try Grid.init(s.owner, wide_limits);
    defer grid.deinit();
    try fillSample(&grid);
    const bytes = try workbook.encode(std.testing.allocator, &grid, sample_view);
    defer std.testing.allocator.free(bytes);

    for (0..bytes.len) |len| try s.refuse(error.Truncated, bytes[0..len]);
    for (0..bytes.len) |i| {
        bytes[i] ^= 0x10;
        defer bytes[i] ^= 0x10;
        // A changed length can claim more or less than the file holds.
        const failure = if (s.decode(bytes, wide_limits)) |_| return error.TestUnexpectedResult else |err| err;
        const expected: anyerror = switch (i) {
            0...7 => error.NotWorkbook,
            8...11 => error.UnsupportedVersion,
            12...19 => if (failure == error.Truncated) failure else error.ChecksumMismatch,
            else => error.ChecksumMismatch,
        };
        try std.testing.expectEqual(expected, failure);
    }
    const longer = try std.mem.concat(std.testing.allocator, u8, &.{ bytes, "x" });
    defer std.testing.allocator.free(longer);
    try s.refuse(error.ChecksumMismatch, longer);
    reseal(longer);
    try s.refuse(error.Malformed, longer);

    std.mem.writeInt(u32, bytes[8..12], 2, .little);
    reseal(bytes);
    try s.refuse(error.UnsupportedVersion, bytes);
    try s.refuse(error.UnsupportedVersion, bytes[0..12]);
    try s.refuse(error.NotWorkbook, "a,b,c\r\n1,2,3\r\n");
}

test "a workbook body with a valid checksum but impossible contents never crashes or leaks" {
    var s: Session = undefined;
    try s.init(std.testing.allocator);
    defer s.deinit();
    var grid = try Grid.init(s.owner, wide_limits);
    defer grid.deinit();
    try fillSample(&grid);
    const bytes = try workbook.encode(std.testing.allocator, &grid, sample_view);
    defer std.testing.allocator.free(bytes);
    var refused: usize = 0;
    for (workbook.header_len..bytes.len) |i| {
        const saved = bytes[i];
        for ([_]u8{ 0, 1, 0x7f, 0x80, 0xff, saved +% 1, saved -% 1 }) |byte| {
            bytes[i] = byte;
            reseal(bytes);
            if (s.decode(bytes, wide_limits)) |opened| {
                var changed = opened;
                defer changed.grid.deinit();
                // Whatever it accepts is a workbook it writes back unchanged.
                const again = try workbook.encode(std.testing.allocator, &changed.grid, changed.view);
                defer std.testing.allocator.free(again);
                try std.testing.expectEqualSlices(u8, bytes, again);
            } else |_| refused += 1;
        }
        bytes[i] = saved;
    }
    try std.testing.expect(refused > 1000);
    for (workbook.header_len..bytes.len) |len| {
        const short = try std.testing.allocator.dupe(u8, bytes[0..len]);
        defer std.testing.allocator.free(short);
        reseal(short);
        try s.refuse(error.Malformed, short);
    }
}

test "workbook limits hold on load, at the exact boundary" {
    var s: Session = undefined;
    try s.init(std.testing.allocator);
    defer s.deinit();
    var grid = try Grid.init(s.owner, wide_limits);
    defer grid.deinit();
    _ = try grid.addSheet();
    try put(&grid, cellAt(1, 0, 0), literal(.{ .text = "12345" }), .{});
    try put(&grid, cellAt(2, 0, 0), .{ .formula = "=1+2" }, .{});
    try put(&grid, cellAt(2, 1, 0), literal(.{ .boolean = true }), .{});
    const bytes = try workbook.encode(std.testing.allocator, &grid, .{});
    defer std.testing.allocator.free(bytes);
    const exact: t.WorkbookLimits = .{
        .max_cells = 3,
        .max_cell_bytes = 5,
        .max_content_bytes = 9,
        .max_history_bytes = 0,
        .max_import_bytes = bytes.len,
    };
    var opened = try s.decode(bytes, exact);
    opened.grid.deinit();
    inline for (.{
        .{ "max_cells", error.CellLimit },         .{ "max_cell_bytes", error.CellLimit },
        .{ "max_content_bytes", error.CellLimit }, .{ "max_import_bytes", error.ImportLimit },
    }) |case| {
        var small = exact;
        @field(small, case[0]) -= 1;
        try s.refuseUnder(case[1], bytes, small);
    }

    // The last cell's record is the final 8 bytes: row, column, tag, value.
    const last = bytes.len - 8;
    std.mem.writeInt(u32, bytes[last..][0..4], t.WorkbookLimits.rows, .little);
    reseal(bytes);
    try s.refuse(error.OutOfBounds, bytes);
    std.mem.writeInt(u32, bytes[last..][0..4], t.WorkbookLimits.rows - 1, .little);
    std.mem.writeInt(u16, bytes[last + 4 ..][0..2], t.WorkbookLimits.columns, .little);
    reseal(bytes);
    try s.refuse(error.OutOfBounds, bytes);
    // The same address twice.
    std.mem.writeInt(u48, bytes[last..][0..6], 0, .little);
    reseal(bytes);
    try s.refuse(error.Malformed, bytes);
}

test "a workbook with unusable sheet names, IDs or count is refused" {
    var s: Session = undefined;
    try s.init(std.testing.allocator);
    defer s.deinit();
    var grid = try Grid.init(s.owner, wide_limits);
    defer grid.deinit();
    _ = try grid.addSheet();
    const bytes = try workbook.encode(std.testing.allocator, &grid, .{});
    defer std.testing.allocator.free(bytes);
    const count = bytes[workbook.header_len + 4 ..][0..4];
    const id = bytes[workbook.header_len + 8 ..][0..4];
    const name = bytes[workbook.header_len + 16 ..][0..6];
    try std.testing.expectEqualStrings("Sheet1", name);
    name.* = "sHEET2".*;
    reseal(bytes);
    try s.refuse(error.DuplicateSheetName, bytes);
    name.* = "      ".*;
    reseal(bytes);
    try s.refuse(error.InvalidSheetName, bytes);
    name.* = "Sheet1".*;
    std.mem.writeInt(u32, id, 2, .little);
    reseal(bytes);
    try s.refuse(error.Malformed, bytes);
    std.mem.writeInt(u32, count, workbook.max_sheets + 1, .little);
    reseal(bytes);
    try s.refuse(error.SheetLimit, bytes);
}

test "saving refuses a workbook that could not be opened again" {
    var s: Session = undefined;
    try s.init(std.testing.allocator);
    defer s.deinit();
    const gpa = std.testing.allocator;
    var small = wide_limits;
    small.max_import_bytes = 64;
    var grid = try Grid.init(s.owner, small);
    defer grid.deinit();
    const at = cellAt(1, 0, 0);
    try put(&grid, at, literal(.{ .text = &@as([64]u8, @splat('a')) }), .{});
    try std.testing.expectError(error.ImportLimit, workbook.encode(gpa, &grid, .{}));
    try put(&grid, at, literal(.{ .text = "\xff" }), .{});
    try std.testing.expectError(error.InvalidUtf8, workbook.encode(gpa, &grid, .{}));
    try put(&grid, at, literal(.{ .date = .{ .year = 2023, .month = 2, .day = 29 } }), .{});
    try std.testing.expectError(error.InvalidDate, workbook.encode(gpa, &grid, .{}));
    try put(&grid, at, literal(.blank), .{});

    const second: t.SheetId = @fromBackingInt(2);
    const outside: t.CellCoord = .{ .row = 1, .col = 0 };
    const refused = [_]workbook.View{
        .{ .active_sheet = second },
        .{ .active_sheet = @fromBackingInt(0) },
        .{ .sheets = &.{.{ .sheet = second }} },
        .{ .sheets = &.{ .{ .sheet = .first }, .{ .sheet = .first } } },
        .{ .sheets = &.{.{ .sheet = .first, .frozen_rows = t.WorkbookLimits.rows }} },
        .{ .sheets = &.{.{ .sheet = .first, .frozen_cols = t.WorkbookLimits.columns }} },
        .{ .sheets = &.{.{ .sheet = .first, .column_widths = &.{.{ .index = 0, .size = 0 }} }} },
        .{ .sheets = &.{.{ .sheet = .first, .column_widths = &.{.{ .index = t.WorkbookLimits.columns, .size = 9 }} }} },
        .{ .sheets = &.{.{ .sheet = .first, .row_heights = &.{ .{ .index = 4, .size = 9 }, .{ .index = 4, .size = 9 } } }} },
        .{ .sheets = &.{.{ .sheet = .first, .selection = .{ .active = outside } }} },
        .{ .sheets = &.{.{ .sheet = .first, .scroll_x = -1 }} },
        .{ .sheets = &.{.{ .sheet = .first, .scroll_y = std.math.nan(f64) }} },
    };
    for (refused) |view| try std.testing.expectError(error.InvalidView, workbook.encode(gpa, &grid, view));
}

/// The real file system, except that one operation fails.
const FailingIo = struct {
    vtable: std.Io.VTable,

    const Step = enum { write, sync, rename };

    fn init(self: *FailingIo, step: Step) std.Io {
        self.vtable = std.testing.io.vtable.*;
        switch (step) {
            .write => self.vtable.operate = struct {
                fn fail(userdata: ?*anyopaque, operation: std.Io.Operation) std.Io.Cancelable!std.Io.Operation.Result {
                    if (operation == .file_write_streaming) return .{ .file_write_streaming = error.NoSpaceLeft };
                    return std.testing.io.vtable.operate(userdata, operation);
                }
            }.fail,
            .sync => self.vtable.fileSync = struct {
                fn fail(_: ?*anyopaque, _: std.Io.File) std.Io.File.SyncError!void {
                    return error.InputOutput;
                }
            }.fail,
            .rename => self.vtable.dirRename = struct {
                fn fail(_: ?*anyopaque, _: std.Io.Dir, _: []const u8, _: std.Io.Dir, _: []const u8) std.Io.Dir.RenameError!void {
                    return error.AccessDenied;
                }
            }.fail,
        }
        return .{ .userdata = std.testing.io.userdata, .vtable = &self.vtable };
    }
};

fn expectOnlyFile(dir: std.Io.Dir, name: []const u8, contents: []const u8) !void {
    const io = std.testing.io;
    const found = try dir.readFileAlloc(io, name, std.testing.allocator, .unlimited);
    defer std.testing.allocator.free(found);
    try std.testing.expectEqualStrings(contents, found);
    var it = dir.iterate();
    while (try it.next(io)) |entry| try std.testing.expectEqualStrings(name, entry.name);
}

test "a failed save leaves the previous file whole and no temporary file" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try workbook.saveFileAtomic(io, tmp.dir, "book.zksheet", "first version");
    try workbook.saveFileAtomic(io, tmp.dir, "book.zksheet", "second");
    try expectOnlyFile(tmp.dir, "book.zksheet", "second");

    for ([_]FailingIo.Step{ .write, .sync, .rename }, [_]anyerror{ error.NoSpaceLeft, error.InputOutput, error.AccessDenied }) |step, expected| {
        var failing: FailingIo = undefined;
        const broken = failing.init(step);
        try std.testing.expectError(expected, workbook.saveFileAtomic(broken, tmp.dir, "book.zksheet", "third"));
        try expectOnlyFile(tmp.dir, "book.zksheet", "second");
        try std.testing.expectError(expected, workbook.saveFileAtomic(broken, tmp.dir, "new.zksheet", "third"));
        try expectOnlyFile(tmp.dir, "book.zksheet", "second");
    }
    try std.testing.expectError(error.FileNotFound, workbook.saveFileAtomic(io, tmp.dir, "absent/book.zksheet", "x"));

    try tmp.dir.createDir(io, "folder", .default_dir);
    try std.testing.expectError(error.NotRegularFile, workbook.saveFileAtomic(io, tmp.dir, "folder", "x"));
}

test "saving through a link keeps the link and the file's permissions" {
    if (!std.Io.File.Permissions.has_executable_bit) return error.SkipZigTest;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "real", .default_dir);
    try workbook.saveFileAtomic(io, tmp.dir, "real/book.zksheet", "old");
    try tmp.dir.setFilePermissions(io, "real/book.zksheet", .fromMode(0o600), .{});
    try tmp.dir.symLink(io, "real/book.zksheet", "link.zksheet", .{});
    try workbook.saveFileAtomic(io, tmp.dir, "link.zksheet", "new");
    try std.testing.expectEqual(.sym_link, (try tmp.dir.statFile(io, "link.zksheet", .{ .follow_symlinks = false })).kind);
    const real = try tmp.dir.statFile(io, "real/book.zksheet", .{});
    try std.testing.expectEqual(0o600, real.permissions.toMode() & 0o777);
    try std.testing.expectEqual(3, real.size);

    try tmp.dir.symLink(io, "real/gone.zksheet", "dangling.zksheet", .{});
    try std.testing.expectError(error.UnresolvedLink, workbook.saveFileAtomic(io, tmp.dir, "dangling.zksheet", "new"));
    try std.testing.expectEqual(.sym_link, (try tmp.dir.statFile(io, "dangling.zksheet", .{ .follow_symlinks = false })).kind);
}

test "saving does not replace a read-only file" {
    if (!std.Io.File.Permissions.has_executable_bit) return error.SkipZigTest;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try workbook.saveFileAtomic(io, tmp.dir, "book.zksheet", "kept");
    try tmp.dir.setFilePermissions(io, "book.zksheet", .fromMode(0o444), .{});
    // The superuser may write to any file.
    if (tmp.dir.access(io, "book.zksheet", .{ .write = true })) |_| return error.SkipZigTest else |_| {}
    try std.testing.expectError(error.AccessDenied, workbook.saveFileAtomic(io, tmp.dir, "book.zksheet", "lost"));
    try expectOnlyFile(tmp.dir, "book.zksheet", "kept");
}

test "a workbook saves to disk and reopens, and a refused file leaves the open one alone" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var s: Session = undefined;
    try s.init(std.testing.allocator);
    defer s.deinit();
    var grid = try Grid.init(s.owner, wide_limits);
    defer grid.deinit();
    try fillSample(&grid);
    const before = try workbook.encode(std.testing.allocator, &grid, sample_view);
    defer std.testing.allocator.free(before);
    try workbook.save(io, tmp.dir, "book.zksheet", &grid, sample_view);
    var exact = wide_limits;
    exact.max_import_bytes = before.len;
    var opened = try workbook.load(s.arena.allocator(), io, tmp.dir, "book.zksheet", s.owner, exact);
    defer opened.grid.deinit();
    try expectSameGrid(&grid, &opened.grid);
    try std.testing.expectEqualDeep(sample_view, opened.view);
    exact.max_import_bytes -= 1;
    try std.testing.expectError(error.ImportLimit, workbook.load(s.arena.allocator(), io, tmp.dir, "book.zksheet", s.owner, exact));

    try workbook.saveFileAtomic(io, tmp.dir, "bad.zksheet", before[0 .. before.len - 1]);
    try std.testing.expectError(error.Truncated, workbook.load(s.arena.allocator(), io, tmp.dir, "bad.zksheet", s.owner, wide_limits));
    try std.testing.expectError(error.FileNotFound, workbook.load(s.arena.allocator(), io, tmp.dir, "none.zksheet", s.owner, wide_limits));
    const after = try workbook.encode(std.testing.allocator, &grid, sample_view);
    defer std.testing.allocator.free(after);
    try std.testing.expectEqualSlices(u8, before, after);
}

fn workbookAllocationCase(gpa: std.mem.Allocator) !void {
    var s: Session = undefined;
    try s.init(gpa);
    defer s.deinit();
    var grid = try Grid.init(s.owner, wide_limits);
    defer grid.deinit();
    try fillSample(&grid);
    const bytes = try workbook.encode(gpa, &grid, sample_view);
    defer gpa.free(bytes);
    var opened = try s.decode(bytes, wide_limits);
    defer opened.grid.deinit();
    try expectSameGrid(&grid, &opened.grid);
}

test "saving and loading release everything at every allocation failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, workbookAllocationCase, .{});
}
