//! Owns authored byte offsets and the diagnostic produced by one compilation.
const std = @import("std");

pub const Error = error{ InvalidSource, Unsupported, OutOfMemory };
pub const Span = struct {
    start: usize,
    end: usize,

    pub fn text(span: Span, source: *const Source) []const u8 {
        return source.text[span.start..span.end];
    }
};

pub const Position = struct {
    line: usize = 1,
    column: usize = 1,

    pub fn advance(pos: *Position, bytes: []const u8) void {
        for (bytes) |byte| {
            if (byte == '\n') {
                pos.line += 1;
                pos.column = 1;
            } else pos.column += 1;
        }
    }

    pub fn before(a: Position, b: Position) bool {
        return a.line < b.line or (a.line == b.line and a.column < b.column);
    }

    pub fn format(pos: Position, out: *std.Io.Writer) std.Io.Writer.Error!void {
        try out.print("{d}:{d}", .{ pos.line, pos.column });
    }
};

pub const Source = struct {
    arena: std.mem.Allocator,
    path: []const u8,
    text: [:0]const u8,
    lines: std.ArrayList(usize) = .empty,
    offset: usize = 0,
    message: []const u8 = "",

    pub fn index(src: *Source) Error!void {
        try src.lines.append(src.arena, 0);
        var i: usize = 0;
        while (i < src.text.len) {
            const c = src.text[i];
            if (c == 0) return src.fail(i, "unexpected zero byte", .{});
            if (c == '\n') try src.lines.append(src.arena, i + 1);
            if (c < 128) {
                i += 1;
                continue;
            }
            const n = std.unicode.utf8ByteSequenceLength(c) catch return src.fail(i, "invalid UTF-8", .{});
            if (i + n > src.text.len or !std.unicode.utf8ValidateSlice(src.text[i..][0..n]))
                return src.fail(i, "invalid UTF-8", .{});
            i += n;
        }
    }

    pub fn position(src: *const Source, offset: usize) Position {
        const starts = src.lines.items;
        var lo: usize = 0;
        var hi = starts.len;
        while (lo + 1 < hi) {
            const mid = lo + (hi - lo) / 2;
            if (starts[mid] <= offset) lo = mid else hi = mid;
        }
        return .{ .line = lo + 1, .column = offset - starts[lo] + 1 };
    }

    pub fn fail(src: *Source, at: usize, comptime fmt: []const u8, args: anytype) Error {
        src.offset = @min(at, src.text.len);
        src.message = try std.fmt.allocPrint(src.arena, fmt, args);
        return error.InvalidSource;
    }

    pub fn unsupported(src: *Source, at: usize, feature: []const u8) Error {
        src.offset = at;
        src.message = try std.fmt.allocPrint(src.arena, "{s} is not supported yet", .{feature});
        return error.Unsupported;
    }

    pub fn render(src: *const Source, out: *std.Io.Writer) std.Io.Writer.Error!void {
        const pos = src.position(src.offset);
        const start = src.lines.items[pos.line - 1];
        const end = std.mem.indexOfScalarPos(u8, src.text, start, '\n') orelse src.text.len;
        try out.print("{s}:{f}: error: {s}\n{s}\n", .{ src.path, pos, src.message, std.mem.trimEnd(u8, src.text[start..end], "\r") });
        for (src.text[start..src.offset]) |byte| {
            if (byte & 0xc0 != 0x80) try out.writeByte(if (byte == '\t') '\t' else ' ');
        }
        try out.writeAll("^\n");
    }
};
