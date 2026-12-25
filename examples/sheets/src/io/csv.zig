//! Owns the delimited-text grammar for Sheets import and export.
const std = @import("std");
const t = @import("../types.zig");

const bom = "\xef\xbb\xbf";

pub const Options = struct {
    delimiter: u8 = ',',
    decimal_separator: u8 = '.',
    /// Decode validates and counts the first record against limits, then skips it.
    /// Encode writes every supplied row, including any caller-supplied header.
    header: bool = false,
    mode: enum { text, infer } = .text,
};

/// Rows retain their individual widths. A blank record has one empty field.
/// Decoded rows and text live in the import arena. Only values cross this boundary.
pub const Table = []const []const t.Value;

pub const Diagnostic = struct {
    line: usize,
    column: usize,
    byte_offset: usize,
};

pub fn decode(arena: std.mem.Allocator, bytes: []const u8, options: Options, limits: t.WorkbookLimits) !Table {
    return decodeImpl(arena, bytes, options, limits, null);
}

/// On a data error, reports a 1-based physical line and byte column (excluding
/// an initial BOM) and a 0-based offset into the original input. End-of-input
/// errors point one byte past the input. Other errors leave diagnostic null.
pub fn decodeWithDiagnostics(
    arena: std.mem.Allocator,
    bytes: []const u8,
    options: Options,
    limits: t.WorkbookLimits,
    diagnostic: *?Diagnostic,
) !Table {
    diagnostic.* = null;
    return decodeImpl(arena, bytes, options, limits, diagnostic);
}

fn validateOptions(options: Options) !void {
    switch (options.delimiter) {
        '\t', ' '...'!', '#'...'~' => {},
        else => return error.InvalidDelimiter,
    }
    if (options.decimal_separator != '.' and options.decimal_separator != ',') return error.InvalidDecimalSeparator;
}

fn decodeImpl(
    arena: std.mem.Allocator,
    bytes: []const u8,
    options: Options,
    limits: t.WorkbookLimits,
    diagnostic: ?*?Diagnostic,
) !Table {
    try validateOptions(options);
    var parser: Parser = .init(bytes, options.delimiter, diagnostic);
    if (bytes.len > limits.max_import_bytes) return parser.fail(error.ImportLimit, limits.max_import_bytes);
    if (!std.unicode.utf8ValidateSlice(bytes)) return parser.fail(error.InvalidUtf8, invalidUtf8Offset(bytes));

    var rows: std.ArrayList([]const t.Value) = .empty;
    defer rows.deinit(arena);
    errdefer for (rows.items) |row| {
        freeText(arena, row);
        arena.free(row);
    };
    var row: std.ArrayList(t.Value) = .empty;
    defer row.deinit(arena);
    errdefer freeText(arena, row.items);

    var cells_left = limits.max_cells;
    var content_left = limits.max_content_bytes;
    var skip_row = options.header;
    while (parser.offset < bytes.len) {
        if (rows.items.len == t.WorkbookLimits.rows) return parser.fail(error.OutOfBounds, parser.offset);
        var column: usize = 0;
        while (true) {
            if (column == t.WorkbookLimits.columns) return parser.fail(error.OutOfBounds, parser.offset);
            column += 1;
            if (cells_left == 0) return parser.fail(error.CellLimit, parser.offset);
            cells_left -= 1;
            const start = parser.offset;
            const field = try parser.readField(limits.max_cell_bytes);
            if (!skip_row) {
                try row.ensureUnusedCapacity(arena, 1);
                const value = try field.value(arena, options);
                row.appendAssumeCapacity(value);
                if (value == .text) {
                    if (value.text.len > content_left) return parser.fail(error.CellLimit, start);
                    content_left -= value.text.len;
                }
            }
            if (field.end != .delimiter) break;
        }
        if (!skip_row) {
            try rows.ensureUnusedCapacity(arena, 1);
            rows.appendAssumeCapacity(try arena.dupe(t.Value, row.items));
            row.clearRetainingCapacity();
        }
        skip_row = false;
    }
    return rows.toOwnedSlice(arena);
}

fn freeText(allocator: std.mem.Allocator, row: []const t.Value) void {
    for (row) |value| if (value == .text) allocator.free(value.text);
}

const Field = struct {
    const End = enum { delimiter, record, input };

    spelling: []const u8,
    escapes: usize,
    end: End,

    fn value(field: Field, allocator: std.mem.Allocator, options: Options) !t.Value {
        if (field.escapes == 0) {
            if (options.mode == .infer) {
                if (try infer(allocator, field.spelling, options.decimal_separator)) |inferred| return inferred;
            }
            return .{ .text = try allocator.dupe(u8, field.spelling) };
        }

        // A field containing a literal quote cannot be an inferred scalar.
        const decoded = try allocator.alloc(u8, field.spelling.len - field.escapes);
        var source: usize = 0;
        for (decoded) |*out| {
            out.* = field.spelling[source];
            source += if (out.* == '"') @as(usize, 2) else 1;
        }
        return .{ .text = decoded };
    }
};

const Parser = struct {
    bytes: []const u8,
    offset: usize,
    delimiter: u8,
    diagnostic: ?*?Diagnostic,

    fn init(bytes: []const u8, delimiter: u8, diagnostic: ?*?Diagnostic) Parser {
        return .{
            .bytes = bytes,
            .offset = bomLength(bytes),
            .delimiter = delimiter,
            .diagnostic = diagnostic,
        };
    }

    fn readField(self: *Parser, max_bytes: usize) !Field {
        const quoted = self.consume('"');
        const start = self.offset;
        var escapes: usize = 0;
        while (self.offset < self.bytes.len) {
            const byte = self.bytes[self.offset];
            const escaped_quote = byte == '"';
            if (escaped_quote) {
                if (!quoted) return self.fail(error.MalformedQuote, self.offset);
                if (self.offset + 1 == self.bytes.len or self.bytes[self.offset + 1] != '"') break;
            } else if (!quoted and (byte == self.delimiter or byte == '\r' or byte == '\n')) break;
            if (self.offset - start - escapes == max_bytes) return self.fail(error.CellLimit, self.offset);
            escapes += @intFromBool(escaped_quote);
            self.offset += if (escaped_quote) @as(usize, 2) else 1;
        }
        const spelling = self.bytes[start..self.offset];
        if (quoted and !self.consume('"')) return self.fail(error.MalformedQuote, self.offset);

        const end: Field.End = if (self.offset == self.bytes.len)
            .input
        else if (self.consume(self.delimiter))
            .delimiter
        else if (self.consume('\n'))
            .record
        else if (self.consume('\r')) end: {
            if (!self.consume('\n')) return self.fail(error.InvalidLineEnding, self.offset - 1);
            break :end .record;
        } else return self.fail(error.MalformedQuote, self.offset);

        return .{ .spelling = spelling, .escapes = escapes, .end = end };
    }

    fn consume(self: *Parser, byte: u8) bool {
        if (self.offset == self.bytes.len or self.bytes[self.offset] != byte) return false;
        self.offset += 1;
        return true;
    }

    fn fail(self: Parser, err: anytype, offset: usize) @TypeOf(err) {
        if (self.diagnostic) |out| {
            var line: usize = 1;
            var column: usize = 1;
            var i = @min(offset, bomLength(self.bytes));
            while (i < offset) : (i += 1) {
                switch (self.bytes[i]) {
                    '\r', '\n' => {
                        if (self.bytes[i] == '\r' and i + 1 < self.bytes.len and self.bytes[i + 1] == '\n') {
                            if (i + 1 == offset) {
                                column += 1;
                                break;
                            }
                            i += 1;
                        }
                        line += 1;
                        column = 1;
                    },
                    else => column += 1,
                }
            }
            out.* = .{ .line = line, .column = column, .byte_offset = offset };
        }
        return err;
    }
};

fn bomLength(bytes: []const u8) usize {
    return if (std.mem.startsWith(u8, bytes, bom)) bom.len else 0;
}

/// Called after UTF-8 validation fails. Points to the start of the bad sequence.
fn invalidUtf8Offset(bytes: []const u8) usize {
    var offset: usize = 0;
    while (offset < bytes.len) {
        const length = std.unicode.utf8ByteSequenceLength(bytes[offset]) catch return offset;
        if (length > bytes.len - offset) return offset;
        _ = std.unicode.utf8Decode(bytes[offset..][0..length]) catch return offset;
        offset += length;
    }
    unreachable;
}

fn infer(allocator: std.mem.Allocator, text: []const u8, decimal_separator: u8) !?t.Value {
    if (std.ascii.eqlIgnoreCase(text, "TRUE")) return .{ .boolean = true };
    if (std.ascii.eqlIgnoreCase(text, "FALSE")) return .{ .boolean = false };
    if (isoDate(text)) |date| return date;

    const shape = numberShape(text, decimal_separator) orelse return null;
    const number = if (decimal_separator == ',' and shape.decimal != null) number: {
        const normalized = try allocator.dupe(u8, text);
        defer allocator.free(normalized);
        normalized[shape.decimal.?] = '.';
        break :number std.fmt.parseFloat(f64, normalized) catch return null;
    } else std.fmt.parseFloat(f64, text) catch return null;
    if (!std.math.isFinite(number) or (number == 0 and shape.nonzero)) return null;
    return .{ .number = number };
}

const NumberShape = struct {
    decimal: ?usize = null,
    nonzero: bool = false,
};

/// Accept plain decimal numbers and signed exponents. A leading plus (such
/// as a phone prefix), leading-zero integer part, or long integer stays text.
fn numberShape(text: []const u8, decimal_separator: u8) ?NumberShape {
    var shape: NumberShape = .{};
    const start: usize = if (text.len != 0 and text[0] == '-') 1 else 0;
    var i = start;
    while (i < text.len and std.ascii.isDigit(text[i])) : (i += 1) shape.nonzero = shape.nonzero or text[i] != '0';
    const integer_digits = i - start;
    if (integer_digits > 1 and text[start] == '0') return null;

    var fractional_digits: usize = 0;
    if (i < text.len and text[i] == decimal_separator) {
        shape.decimal = i;
        i += 1;
        const fraction_start = i;
        while (i < text.len and std.ascii.isDigit(text[i])) : (i += 1) shape.nonzero = shape.nonzero or text[i] != '0';
        fractional_digits = i - fraction_start;
    }
    if (integer_digits == 0 and fractional_digits == 0) return null;
    if (i == text.len) return if (integer_digits > 15 and shape.decimal == null) null else shape;

    if (text[i] != 'e' and text[i] != 'E') return null;
    i += 1;
    if (i < text.len and (text[i] == '+' or text[i] == '-')) i += 1;
    if (i == text.len) return null;
    for (text[i..]) |byte| if (!std.ascii.isDigit(byte)) return null;
    return shape;
}

fn isoDate(text: []const u8) ?t.Value {
    if (text.len != 10 or text[4] != '-' or text[7] != '-') return null;
    for (text, 0..) |byte, i| {
        if (i != 4 and i != 7 and !std.ascii.isDigit(byte)) return null;
    }
    const year = std.fmt.parseInt(i32, text[0..4], 10) catch unreachable;
    const month = std.fmt.parseInt(u8, text[5..7], 10) catch unreachable;
    const day = std.fmt.parseInt(u8, text[8..10], 10) catch unreachable;
    if (!validDate(year, month, day)) return null;
    return .{ .date = .{ .year = year, .month = month, .day = day } };
}

fn validDate(year: i32, month: u8, day: u8) bool {
    if (year < 1 or year > 9999 or month < 1 or month > 12 or day < 1) return false;
    return day <= std.time.epoch.getDaysInMonth(@intCast(year), @fromBackingInt(@intCast(month)));
}

const Dialect = struct {
    delimiter: u8,
    separated_records: usize = 0,
    separators: usize = 0,
    first_width: usize = 0,
    width_changes: usize = 0,
    comma_decimal: bool = false,

    fn scan(bytes: []const u8, delimiter: u8) ?Dialect {
        var dialect: Dialect = .{ .delimiter = delimiter };
        var parser: Parser = .init(bytes, delimiter, null);
        while (parser.offset < bytes.len) {
            const start = parser.offset;
            var width: usize = 1;
            while (true) {
                const field = parser.readField(std.math.maxInt(usize)) catch return null;
                if (delimiter == ';' and !dialect.comma_decimal and field.escapes == 0) {
                    if (numberShape(field.spelling, ',')) |shape| dialect.comma_decimal = shape.decimal != null;
                }
                if (field.end != .delimiter) {
                    // Standalone blank lines provide no evidence about width.
                    if (width == 1 and (parser.bytes[start] == '\n' or parser.bytes[start] == '\r')) break;
                    if (dialect.first_width == 0) dialect.first_width = width;
                    if (width != dialect.first_width) dialect.width_changes += 1;
                    if (width > 1) dialect.separated_records += 1;
                    dialect.separators += width - 1;
                    break;
                }
                width += 1;
            }
        }
        return dialect;
    }

    fn preferredOver(candidate: Dialect, current: Dialect) bool {
        if (candidate.separated_records != current.separated_records) return candidate.separated_records > current.separated_records;
        if (candidate.width_changes != current.width_changes) return candidate.width_changes < current.width_changes;
        if (candidate.comma_decimal != current.comma_decimal) return candidate.comma_decimal;
        return candidate.separators > current.separators;
    }
};

/// Suggests a dialect for preview based on unquoted separators and row widths.
/// Comma wins ties. Semicolon with decimal-shaped comma fields is preferred
/// over an equally consistent comma parse. The caller can override either choice.
pub fn detect(bytes: []const u8) Options {
    var best: Dialect = .{ .delimiter = ',' };
    for ([_]u8{ ',', '\t', ';' }) |delimiter| {
        if (Dialect.scan(bytes, delimiter)) |candidate| {
            if (candidate.separated_records != 0 and candidate.preferredOver(best)) best = candidate;
        }
    }
    return .{
        .delimiter = best.delimiter,
        .decimal_separator = if (best.comma_decimal) ',' else '.',
    };
}

/// Writes CRLF between records. A sole empty field is quoted so it remains
/// distinguishable from an empty file, including at the end of a ragged table.
/// Rows with zero fields cannot be represented.
pub fn encode(writer: *std.Io.Writer, table: Table, options: Options) !void {
    try validateOptions(options);
    for (table, 0..) |row, row_index| {
        if (row.len == 0) return error.EmptyRow;
        if (row_index != 0) try writer.writeAll("\r\n");
        for (row, 0..) |value, column| {
            if (column != 0) try writer.writeByte(options.delimiter);
            var buffer: [std.fmt.float.bufferSize(.decimal, f64)]u8 = undefined;
            const text = switch (value) {
                .blank => "",
                .text => |text| text: {
                    if (!std.unicode.utf8ValidateSlice(text)) return error.InvalidUtf8;
                    break :text text;
                },
                .boolean => |boolean| if (boolean) "TRUE" else "FALSE",
                .number => |number| formatNumber(&buffer, number, options.decimal_separator),
                .date => |date| date: {
                    if (!validDate(date.year, date.month, date.day)) return error.InvalidDate;
                    break :date std.fmt.bufPrint(&buffer, "{d:0>4}-{d:0>2}-{d:0>2}", .{
                        @as(u32, @intCast(date.year)), date.month, date.day,
                    }) catch unreachable;
                },
                .err => |err| err.code.label(),
            };
            const force_quote = (row.len == 1 and text.len == 0) or
                (row_index == 0 and column == 0 and bomLength(text) != 0);
            try writeField(writer, text, options.delimiter, force_quote);
        }
    }
}

fn formatNumber(buffer: []u8, number: f64, decimal_separator: u8) []const u8 {
    var scientific_buffer: [std.fmt.float.bufferSize(.scientific, f64)]u8 = undefined;
    const scientific = std.fmt.float.render(&scientific_buffer, number, .{}) catch unreachable;
    var text = std.fmt.float.render(buffer, number, .{ .mode = .decimal }) catch unreachable;
    if (scientific.len < text.len) {
        @memcpy(buffer[0..scientific.len], scientific);
        text = buffer[0..scientific.len];
    }
    if (decimal_separator != '.') {
        if (std.mem.indexOfScalar(u8, text, '.')) |index| buffer[index] = decimal_separator;
    }
    return text;
}

fn writeField(writer: *std.Io.Writer, text: []const u8, delimiter: u8, force_quote: bool) !void {
    if (!force_quote and std.mem.indexOfAny(u8, text, &.{ delimiter, '"', '\r', '\n' }) == null) {
        return writer.writeAll(text);
    }
    try writer.writeByte('"');
    var rest = text;
    while (std.mem.indexOfScalar(u8, rest, '"')) |quote| {
        try writer.writeAll(rest[0..quote]);
        try writer.writeAll("\"\"");
        rest = rest[quote + 1 ..];
    }
    try writer.writeAll(rest);
    try writer.writeByte('"');
}
