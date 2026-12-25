//! Owns the zui-map 1 wire format and half-open generated-to-authored lookup.
const std = @import("std");
const Position = @import("source.zig").Position;

pub const header = "zui-map 1";
pub const Origin = struct { path: []const u8, at: Position };
pub const Mode = enum { exact, start };
pub const Range = struct {
    first: Position,
    limit: Position,
    origin: Position,
    mode: Mode,

    pub fn format(r: Range, out: *std.Io.Writer) std.Io.Writer.Error!void {
        try out.print("{f}-{f} {f} {s}", .{ r.first, r.limit, r.origin, @tagName(r.mode) });
    }
};

fn number(bytes: []const u8) !usize {
    for (bytes) |c| if (!std.ascii.isDigit(c)) return error.InvalidMap;
    const n = std.fmt.parseInt(usize, bytes, 10) catch return error.InvalidMap;
    return if (n > 0) n else error.InvalidMap;
}

pub fn position(bytes: []const u8) !Position {
    const i = std.mem.indexOfScalar(u8, bytes, ':') orelse return error.InvalidMap;
    return .{ .line = try number(bytes[0..i]), .column = try number(bytes[i + 1 ..]) };
}

fn parse(line: []const u8) !Range {
    var parts = std.mem.splitScalar(u8, line, ' ');
    const bounds = parts.next().?;
    const split = std.mem.indexOfScalar(u8, bounds, '-') orelse return error.InvalidMap;
    const r: Range = .{
        .first = try position(bounds[0..split]),
        .limit = try position(bounds[split + 1 ..]),
        .origin = try position(parts.next() orelse return error.InvalidMap),
        .mode = std.meta.stringToEnum(Mode, parts.next() orelse return error.InvalidMap) orelse return error.InvalidMap,
    };
    if (parts.next() != null or !r.first.before(r.limit)) return error.InvalidMap;
    return r;
}

pub fn resolve(bytes: []const u8, at: Position) !?Origin {
    var lines = std.mem.splitScalar(u8, if (std.mem.endsWith(u8, bytes, "\n")) bytes[0 .. bytes.len - 1] else bytes, '\n');
    if (!std.mem.eql(u8, lines.next().?, header)) return error.InvalidMap;
    const path = lines.next() orelse return error.InvalidMap;
    if (path.len == 0 or std.mem.indexOfAny(u8, path, "\r\x00") != null or !std.unicode.utf8ValidateSlice(path)) return error.InvalidMap;
    var best: ?Range = null;
    // Validate even records after the matching one. An inner exact copy wins over its wrapper.
    while (lines.next()) |line| {
        const r = try parse(line);
        if (at.before(r.first) or !at.before(r.limit)) continue;
        if (best == null or (!r.first.before(best.?.first) and !best.?.limit.before(r.limit))) best = r;
    }
    const r = best orelse return null;
    var pos = r.origin;
    if (r.mode == .exact) {
        const delta = at.line - r.first.line;
        pos.line = std.math.add(usize, pos.line, delta) catch return error.InvalidMap;
        pos.column = if (delta != 0) at.column else std.math.add(usize, pos.column, at.column - r.first.column) catch return error.InvalidMap;
    }
    return .{ .path = path, .at = pos };
}

test "map rejects malformed records even after a match" {
    const prefix = header ++ "\ninput.zui\n1:1-2:3 3:2 exact\n";
    for ([_][]const u8{ "1:1-1:2 0:3 start", "1:1-1:1 1:1 exact", "1:1-2:3 1:1 unknown", "1:1-2:3 1:1 start extra", "\n", "1:1-2:3 +1:1 exact" }) |bad| {
        const bytes = try std.mem.concat(std.testing.allocator, u8, &.{ prefix, bad });
        defer std.testing.allocator.free(bytes);
        try std.testing.expectError(error.InvalidMap, resolve(bytes, .{}));
    }
    const inner = prefix ++ "1:3-1:5 7:9 start\n";
    try std.testing.expectEqual(Position{ .line = 7, .column = 9 }, (try resolve(inner, .{ .column = 4 })).?.at);
    try std.testing.expectEqual(Position{ .line = 4, .column = 2 }, (try resolve(inner, .{ .line = 2, .column = 2 })).?.at);
    try std.testing.expect(try resolve(inner, .{ .line = 2, .column = 3 }) == null);
}
