//! Owns the passage between text and cell content when the user types, edits in place or pastes.
//!
//! No GTK here. The view hands over text and gets back cell content, a
//! committed edit, or a plain reason why nothing was changed.
const std = @import("std");
const t = @import("../types.zig");
const Grid = @import("../model/grid.zig").Grid;
const History = @import("../model/history.zig").History;
const Engine = @import("../recalc/engine.zig").Engine;
const Lexer = @import("../formula/lexer.zig").Lexer;

pub const Mode = enum { navigating, editing };

/// How an edit began decides what the arrow keys do while it lasts.
pub const Entry = enum {
    /// Typed over the cell. Arrows commit and move, as on a fresh cell.
    replace,
    /// F2, double-click or the formula bar. Arrows move the caret in the text.
    in_place,
};

/// The three workbook parts one committed step passes through, in order.
pub const Document = struct {
    grid: *Grid,
    history: *History,
    engine: *Engine,

    /// One undo step. A refusal from history or the grid leaves everything as it was.
    pub fn submit(self: Document, delta: t.EditDelta) !void {
        if (delta.changes.len == 0) return;
        try self.history.commit(self.grid, delta);
        try self.engine.invalidate(delta.changes);
    }

    /// The returned delta borrows history storage until the next edit.
    pub fn undo(self: Document) !?t.EditDelta {
        const delta = try self.history.undo(self.grid) orelse return null;
        try self.engine.invalidate(delta.changes);
        return delta;
    }

    pub fn redo(self: Document) !?t.EditDelta {
        const delta = try self.history.redo(self.grid) orelse return null;
        try self.engine.invalidate(delta.changes);
        return delta;
    }
};

/// Says in plain words why an action was refused. Nothing was changed in any of these cases.
pub fn refusal(buf: []u8, action: []const u8, err: anyerror) []const u8 {
    const reason: []const u8 = switch (err) {
        error.Unsupported => "this build cannot store it yet",
        error.HistoryLimit => "it is too large to undo",
        error.CellLimit => "the workbook is full",
        error.OutOfMemory => "there is not enough memory",
        error.OutOfBounds => "it would run off the edge of the sheet",
        error.TooLarge => "the selection is too large",
        error.CutChanged => "the cut cells have changed since they were cut",
        error.NothingCopied => "nothing has been copied here",
        else => @errorName(err),
    };
    return std.fmt.bufPrint(buf, "{s} was not applied: {s}. Nothing was changed.", .{ action, reason }) catch buf[0..0];
}

// Recognizing typed text

/// Why text that looks like a number was kept exactly as typed.
pub const Kept = enum {
    leading_zero,
    long_number,
    plus_sign,
    grouping,
    exponent,

    pub fn message(self: Kept) []const u8 {
        return switch (self) {
            .leading_zero => "Kept as text so the leading zeros stay.",
            .long_number => "Kept as text: a number holds about 15 digits, and this has more.",
            .plus_sign => "Kept as text so the plus sign stays.",
            .grouping => "Kept as text: type numbers without separators, as in 1234.5.",
            .exponent => "Kept as text: write an exponent with a sign, as in 1.5E+20.",
        };
    }
};

pub const Recognized = struct {
    content: t.CellContent,
    /// Set when the text itself asks for a display, such as a trailing percent sign.
    format: ?t.NumberFormat = null,
    kept: ?Kept = null,
};

fn asText(text: []const u8, kept: ?Kept) Recognized {
    return .{ .content = .{ .literal = .{ .text = text } }, .kept = kept };
}

fn asNumber(value: f64, format: ?t.NumberFormat) Recognized {
    return .{ .content = .{ .literal = .{ .number = value } }, .format = format };
}

/// What typed text means. The result borrows `text`.
///
/// Only exact forms convert: a plain dot-decimal number, a number with a
/// trailing percent sign, TRUE or FALSE, and a YYYY-MM-DD date. Everything
/// else stays the text that was typed, character for character. A leading
/// apostrophe forces text and is not kept.
pub fn recognize(text: []const u8) Recognized {
    if (text.len == 0) return .{ .content = .{ .literal = .blank } };
    if (text[0] == '\'') {
        if (text.len == 1) return .{ .content = .{ .literal = .blank } };
        return asText(text[1..], null);
    }
    if (text[0] == '=' and text.len > 1) return .{ .content = .{ .formula = text } };
    return recognizeLiteral(text);
}

/// As `recognize`, for text from outside the app: nothing becomes a formula,
/// and an apostrophe is an ordinary character.
pub fn recognizeLiteral(text: []const u8) Recognized {
    if (text.len == 0) return .{ .content = .{ .literal = .blank } };
    const s = std.mem.trim(u8, text, " \t");
    if (s.len == 0) return asText(text, null);
    if (std.ascii.eqlIgnoreCase(s, "TRUE")) return .{ .content = .{ .literal = .{ .boolean = true } } };
    if (std.ascii.eqlIgnoreCase(s, "FALSE")) return .{ .content = .{ .literal = .{ .boolean = false } } };
    if (parseIsoDate(s)) |date| return .{ .content = .{ .literal = .{ .date = .{ .year = date.year, .month = date.month, .day = date.day } } } };
    if (s[s.len - 1] == '%') {
        switch (parseNumber(s[0 .. s.len - 1])) {
            .number => |value| return asNumber(value / 100, .percent),
            .kept => |why| return asText(text, why),
            .other => return asText(text, null),
        }
    }
    return switch (parseNumber(s)) {
        .number => |value| asNumber(value, null),
        .kept => |why| asText(text, why),
        .other => asText(text, null),
    };
}

const Date = struct { year: i32, month: u8, day: u8 };

fn parseIsoDate(s: []const u8) ?Date {
    if (s.len != 10 or s[4] != '-' or s[7] != '-') return null;
    for (s, 0..) |ch, i| {
        if (i != 4 and i != 7 and !std.ascii.isDigit(ch)) return null;
    }
    const year = std.fmt.parseInt(i32, s[0..4], 10) catch return null;
    const month = std.fmt.parseInt(u8, s[5..7], 10) catch return null;
    const day = std.fmt.parseInt(u8, s[8..10], 10) catch return null;
    if (year < 1 or month < 1 or month > 12 or day < 1 or day > daysInMonth(year, month)) return null;
    return .{ .year = year, .month = month, .day = day };
}

pub fn daysInMonth(year: i32, month: u8) u8 {
    return switch (month) {
        4, 6, 9, 11 => 30,
        2 => if (@mod(year, 4) == 0 and (@mod(year, 100) != 0 or @mod(year, 400) == 0)) 29 else 28,
        else => 31,
    };
}

const Number = union(enum) { number: f64, kept: Kept, other };

/// How many digits a number may be typed with and still show every one of them.
const shown_digits = 15;

fn parseNumber(s: []const u8) Number {
    if (s.len == 0) return .other;
    var rest = s;
    const plus = rest[0] == '+';
    if (plus or rest[0] == '-') rest = rest[1..];

    var whole: usize = 0;
    while (whole < rest.len and std.ascii.isDigit(rest[whole])) whole += 1;
    var end = whole;
    var fraction: usize = 0;
    if (end < rest.len and rest[end] == '.') {
        end += 1;
        while (end < rest.len and std.ascii.isDigit(rest[end])) : (end += 1) fraction += 1;
    }
    if (whole + fraction == 0) return .other;

    var exponent = false;
    if (end < rest.len and (rest[end] == 'e' or rest[end] == 'E')) {
        const signed = end + 1 < rest.len and (rest[end + 1] == '+' or rest[end + 1] == '-');
        var at = end + 1 + @intFromBool(signed);
        const digits_from = at;
        while (at < rest.len and std.ascii.isDigit(rest[at])) at += 1;
        if (at != rest.len or at == digits_from) return .other;
        // "12E45" is far more often a part number than a quantity.
        if (!signed) return .{ .kept = .exponent };
        exponent = true;
        end = at;
    }
    if (end != rest.len) {
        // Digits broken up by commas read as a number to a person, so say why they did not convert.
        var digits: usize = 0;
        for (rest) |ch| {
            if (std.ascii.isDigit(ch)) digits += 1 else if (ch != ',' and ch != '.') return .other;
        }
        return if (digits > 0 and std.mem.indexOfScalar(u8, rest, ',') != null) .{ .kept = .grouping } else .other;
    }
    if (plus) return .{ .kept = .plus_sign };
    if (whole > 1 and rest[0] == '0') return .{ .kept = .leading_zero };

    // Count from the first nonzero digit.
    var significant: usize = 0;
    var started = false;
    for (rest) |ch| {
        if (ch == 'e' or ch == 'E') break;
        if (ch == '.') continue;
        if (ch != '0') started = true;
        if (started) significant += 1;
    }
    const value = std.fmt.parseFloat(f64, s) catch return .other;
    if (!std.math.isFinite(value)) return .{ .kept = .long_number };
    if (significant > shown_digits) {
        // A long whole number is an identifier. A long fraction converts only when no digit is lost.
        if (fraction == 0 and !exponent) return .{ .kept = .long_number };
        var buf: [number_text_max]u8 = undefined;
        const back = numberText(&buf, value, .exact);
        const typed = std.mem.trimEnd(u8, if (s[0] == '-') s[1..] else s, "0");
        const shown = if (back[0] == '-') back[1..] else back;
        if (exponent or !std.mem.eql(u8, std.mem.trimStart(u8, typed, "0"), std.mem.trimStart(u8, shown, "0"))) return .{ .kept = .long_number };
    }
    return .{ .number = value };
}

// Writing content back as text

pub const number_text_max = 40;

pub const Digits = enum {
    /// The shortest text that reads back as the same number.
    exact,
    /// At most 15 significant digits, which is what a cell shows.
    shown,
};

/// Plain positional digits where they fit, otherwise "1.5E+20".
pub fn numberText(buf: *[number_text_max]u8, value: f64, digits: Digits) []const u8 {
    if (value == 0) return "0";
    if (std.math.isNan(value)) return "NaN";
    if (std.math.isInf(value)) return if (value > 0) "Infinity" else "-Infinity";

    var raw_buf: [64]u8 = undefined;
    var raw = std.fmt.bufPrint(&raw_buf, "{e}", .{@abs(value)}) catch unreachable;
    var mantissa: [24]u8 = undefined;
    var parsed = splitScientific(raw, &mantissa);
    if (digits == .shown and parsed.digits.len > shown_digits) {
        raw = std.fmt.bufPrint(&raw_buf, "{e:.14}", .{@abs(value)}) catch unreachable;
        parsed = splitScientific(raw, &mantissa);
    }
    const d = parsed.digits;
    const exp = parsed.exponent;

    var out: std.Io.Writer = .fixed(buf);
    if (value < 0) out.writeByte('-') catch unreachable;
    if (exp >= shown_digits or exp < -9) {
        out.writeByte(d[0]) catch unreachable;
        if (d.len > 1) out.print(".{s}", .{d[1..]}) catch unreachable;
        out.print("E{c}{d}", .{ @as(u8, if (exp < 0) '-' else '+'), @abs(exp) }) catch unreachable;
    } else if (exp < 0) {
        out.writeAll("0.") catch unreachable;
        out.splatByteAll('0', @intCast(-exp - 1)) catch unreachable;
        out.writeAll(d) catch unreachable;
    } else {
        const whole: usize = @intCast(exp + 1);
        if (d.len <= whole) {
            out.writeAll(d) catch unreachable;
            out.splatByteAll('0', whole - d.len) catch unreachable;
        } else {
            out.print("{s}.{s}", .{ d[0..whole], d[whole..] }) catch unreachable;
        }
    }
    return out.buffered();
}

const Scientific = struct { digits: []const u8, exponent: i32 };

/// Splits "1.25e-3" into its digits without trailing zeros and its exponent.
fn splitScientific(raw: []const u8, mantissa: *[24]u8) Scientific {
    const e = std.mem.indexOfScalar(u8, raw, 'e').?;
    var len: usize = 0;
    for (raw[0..e]) |ch| {
        if (ch == '.') continue;
        mantissa[len] = ch;
        len += 1;
    }
    while (len > 1 and mantissa[len - 1] == '0') len -= 1;
    return .{ .digits = mantissa[0..len], .exponent = std.fmt.parseInt(i32, raw[e + 1 ..], 10) catch unreachable };
}

/// The text that, typed into a cell, gives this content back. Borrows the
/// cell's own text where it can; anything built lives in `arena`.
pub fn sourceText(arena: std.mem.Allocator, cell: t.Cell) ![]const u8 {
    const value = switch (cell.content) {
        .formula => |source| return source,
        .literal => |value| value,
    };
    var buf: [number_text_max]u8 = undefined;
    switch (value) {
        .blank => return "",
        .number => |number| {
            if (cell.format.number == .percent) {
                return std.fmt.allocPrint(arena, "{s}%", .{numberText(&buf, number * 100, .shown)});
            }
            return arena.dupe(u8, numberText(&buf, number, .exact));
        },
        .boolean => |boolean| return if (boolean) "TRUE" else "FALSE",
        .date => |date| return std.fmt.allocPrint(arena, "{d:0>4}-{d:0>2}-{d:0>2}", .{ @as(u32, @intCast(@max(date.year, 0))), date.month, date.day }),
        .err => |err| return err.code.label(),
        .text => |text| {
            // Text that would read back as something else needs the apostrophe that made it text.
            const again = recognize(text);
            const same = again.content == .literal and again.content.literal == .text and again.content.literal.text.len == text.len;
            return if (same) text else std.fmt.allocPrint(arena, "'{s}", .{text});
        },
    }
}

/// The longest prefix of at most `max` bytes that ends on a whole character.
pub fn prefix(text: []const u8, max: usize) []const u8 {
    if (text.len <= max) return text;
    var end = max;
    while (end > 0 and text[end] & 0xC0 == 0x80) end -= 1;
    return text[0..end];
}

pub fn valueEql(a: t.Value, b: t.Value) bool {
    if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
    return switch (a) {
        .blank => true,
        // Bit equality, so replacing 0 with -0 or one NaN with another still counts as an edit.
        .number => |x| @as(u64, @bitCast(x)) == @as(u64, @bitCast(b.number)),
        .text => |x| std.mem.eql(u8, x, b.text),
        .boolean => |x| x == b.boolean,
        .date => |x| x.year == b.date.year and x.month == b.date.month and x.day == b.date.day,
        .err => |x| x.code == b.err.code and std.meta.eql(x.origin, b.err.origin),
    };
}

pub fn cellEql(a: t.Cell, b: t.Cell) bool {
    if (!std.meta.eql(a.format, b.format)) return false;
    return switch (a.content) {
        .formula => |source| b.content == .formula and std.mem.eql(u8, source, b.content.formula),
        .literal => |value| b.content == .literal and valueEql(value, b.content.literal),
    };
}

// The edit itself

pub const Committed = struct {
    /// False when the text gave back the cell it started with, so no undo step was made.
    changed: bool,
    kept: ?Kept,
};

pub const Editor = struct {
    editing: ?t.Address = null,
    entry: Entry = .replace,

    pub fn mode(self: *const Editor) Mode {
        return if (self.editing == null) .navigating else .editing;
    }

    /// Opens the cell to be typed over.
    pub fn begin(self: *Editor, at: t.Address) !void {
        return self.beginAs(at, .replace);
    }

    pub fn beginAs(self: *Editor, at: t.Address, entry: Entry) !void {
        if (self.editing != null) return error.AlreadyEditing;
        self.editing = at;
        self.entry = entry;
    }

    /// The cell keeps whatever it held.
    pub fn cancel(self: *Editor) void {
        self.editing = null;
    }

    /// Turns the text into one undo step on the cell being edited. On any
    /// error the edit stays open with nothing changed, so no typing is lost.
    ///
    /// `offered` is the text the edit opened with, or null when it opened
    /// empty. Text that still equals it leaves the cell exactly as it is: the
    /// offered text is a rendering, and reading it back could lose digits or
    /// turn an error or a long number into text.
    pub fn commit(self: *Editor, doc: Document, text: []const u8, offered: ?[]const u8, selection_before: t.Range, selection_after: t.Range) !Committed {
        const at = self.editing orelse return error.NotEditing;
        if (offered) |shown| {
            if (std.mem.eql(u8, shown, text)) {
                self.editing = null;
                return .{ .changed = false, .kept = null };
            }
        }
        const before = try doc.grid.read(at);
        const recognized = recognize(text);
        var after: t.Cell = .{ .content = recognized.content, .format = before.format };
        if (recognized.format) |format| {
            if (after.format.number == .general) after.format.number = format;
        }
        const changed = !cellEql(before, after);
        if (changed) try doc.submit(.{
            .changes = &.{.{ .address = at, .before = before, .after = after }},
            .selection_before = selection_before,
            .selection_after = selection_after,
        });
        self.editing = null;
        return .{ .changed = changed, .kept = recognized.kept };
    }
};

// Formulas that move

const Shifted = union(enum) { cell: t.CellCoord, off_sheet };

/// Rewrites a formula for a copy `d_row` down and `d_col` right: each
/// reference moves on the axes that are not locked with '$'. A reference
/// pushed off the sheet becomes #REF! rather than some other cell.
pub fn shiftFormula(arena: std.mem.Allocator, source: []const u8, d_row: i64, d_col: i64) ![]const u8 {
    if (d_row == 0 and d_col == 0) return source;
    var out: std.ArrayList(u8) = .empty;
    var lexer: Lexer = .{ .source = source };
    var copied: usize = 0;
    var token = lexer.next();
    while (token.kind != .end) {
        const following = lexer.next();
        defer token = following;
        if (token.kind != .word or following.kind == .left_paren) continue;
        const ref = parseRef(source[token.start..token.end]) orelse continue;
        try out.appendSlice(arena, source[copied..token.start]);
        copied = token.end;
        const row = @as(i64, ref.row) + if (ref.lock_row) 0 else d_row;
        const col = @as(i64, ref.col) + if (ref.lock_col) 0 else d_col;
        if (row < 0 or col < 0 or row >= t.WorkbookLimits.rows or col >= t.WorkbookLimits.columns) {
            try out.appendSlice(arena, "#REF!");
            continue;
        }
        if (ref.lock_col) try out.append(arena, '$');
        var n: u32 = @intCast(col + 1);
        var letters: [3]u8 = undefined;
        var at: usize = letters.len;
        while (n > 0) {
            n -= 1;
            at -= 1;
            letters[at] = 'A' + @as(u8, @intCast(n % 26));
            n /= 26;
        }
        try out.appendSlice(arena, letters[at..]);
        if (ref.lock_row) try out.append(arena, '$');
        try out.print(arena, "{d}", .{row + 1});
    }
    if (copied == 0) return source;
    try out.appendSlice(arena, source[copied..]);
    return out.items;
}

const Ref = struct { row: u32, col: u32, lock_row: bool, lock_col: bool };

fn parseRef(word: []const u8) ?Ref {
    var rest = word;
    const lock_col = rest.len > 0 and rest[0] == '$';
    if (lock_col) rest = rest[1..];
    var col: u32 = 0;
    var letters: usize = 0;
    while (letters < rest.len and std.ascii.isAlphabetic(rest[letters])) : (letters += 1) {
        if (letters == 3) return null;
        col = col * 26 + (std.ascii.toUpper(rest[letters]) - 'A' + 1);
    }
    if (letters == 0) return null;
    rest = rest[letters..];
    const lock_row = rest.len > 0 and rest[0] == '$';
    if (lock_row) rest = rest[1..];
    if (rest.len == 0 or rest.len > 7) return null;
    var row: u32 = 0;
    for (rest) |ch| {
        if (!std.ascii.isDigit(ch)) return null;
        row = row * 10 + (ch - '0');
    }
    if (row == 0 or row > t.WorkbookLimits.rows or col > t.WorkbookLimits.columns) return null;
    return .{ .row = row - 1, .col = col - 1, .lock_row = lock_row, .lock_col = lock_col };
}

// Tab-separated text

/// Splits clipboard text into rows of fields. Rows end at LF, CRLF or CR and
/// one final line end adds no row. A field that opens with a quote runs to
/// its closing quote, with "" for a quote inside, and may hold tabs and line
/// ends. Trailing empty fields are kept. Fields borrow `text` where they can.
pub fn splitTsv(arena: std.mem.Allocator, text: []const u8) ![]const []const []const u8 {
    var rows: std.ArrayList([]const []const u8) = .empty;
    var fields: std.ArrayList([]const u8) = .empty;
    var at: usize = 0;
    while (at < text.len) {
        // One field.
        if (text[at] == '"') {
            var unquoted: std.ArrayList(u8) = .empty;
            at += 1;
            while (at < text.len) : (at += 1) {
                if (text[at] != '"') {
                    try unquoted.append(arena, text[at]);
                } else if (at + 1 < text.len and text[at + 1] == '"') {
                    try unquoted.append(arena, '"');
                    at += 1;
                } else {
                    at += 1;
                    break;
                }
            }
            // Anything between the closing quote and the separator belongs to the field.
            const tail = at;
            while (at < text.len and text[at] != '\t' and text[at] != '\n' and text[at] != '\r') at += 1;
            try unquoted.appendSlice(arena, text[tail..at]);
            try fields.append(arena, unquoted.items);
        } else {
            const start = at;
            while (at < text.len and text[at] != '\t' and text[at] != '\n' and text[at] != '\r') at += 1;
            try fields.append(arena, text[start..at]);
        }
        if (at < text.len and text[at] == '\t') {
            at += 1;
            // A tab at the very end still opens a last, empty field.
            if (at == text.len) try fields.append(arena, "");
            continue;
        }
        if (at < text.len) {
            at += if (text[at] == '\r' and at + 1 < text.len and text[at + 1] == '\n') 2 else 1;
        }
        try rows.append(arena, try fields.toOwnedSlice(arena));
    }
    if (fields.items.len > 0) try rows.append(arena, try fields.toOwnedSlice(arena));
    return rows.items;
}

/// Writes one field, quoted only when it would otherwise break the table.
pub fn appendTsvField(arena: std.mem.Allocator, out: *std.ArrayList(u8), field: []const u8) !void {
    const quote = field.len > 0 and (field[0] == '"' or std.mem.indexOfAny(u8, field, "\t\r\n") != null);
    if (!quote) return out.appendSlice(arena, field);
    try out.append(arena, '"');
    for (field) |ch| {
        if (ch == '"') try out.append(arena, '"');
        try out.append(arena, ch);
    }
    try out.append(arena, '"');
}
