//! Proves the delimited-text wire format and safe import behavior.
const std = @import("std");
const csv = @import("csv.zig");
const t = @import("../types.zig");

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
