// Bounded local fixture protocol. One version followed by NUL-terminated
// name/type/value triples. Text borrows the input for the process lifetime.
const std = @import("std");
const Text = [:0]const u8;
pub const Buffer = [4096]u8;

fn tag(comptime T: type) []const u8 {
    return switch (T) {
        Text => "text",
        u32 => "u32",
        u64 => "u64",
        else => @compileError("unsupported trial field " ++ @typeName(T)),
    };
}

pub fn encode(buf: *Buffer, version: u32, value: anytype) ![]const u8 {
    const info = @typeInfo(@TypeOf(value)).@"struct";
    var n = (try std.mem.print(buf, "{d}\x00", .{version})).len;
    inline for (info.field_names, info.field_types) |name, T| {
        const field = @field(value, name);
        if (T == Text and std.mem.indexOfScalar(u8, field, 0) != null) return error.InvalidText;
        n += (try std.mem.print(buf[n..], "{s}\x00{s}\x00" ++ (if (T == Text) "{s}" else "{d}") ++ "\x00", .{ name, tag(T), field })).len;
    }
    return buf[0..n];
}

fn part(bytes: *[]const u8) !Text {
    const end = std.mem.indexOfScalar(u8, bytes.*, 0) orelse return error.Truncated;
    const result = bytes.*[0..end :0];
    bytes.* = bytes.*[end + 1 ..];
    return result;
}

pub fn decode(comptime S: type, version: u32, data: []const u8) !S {
    const info = @typeInfo(S).@"struct";
    var seen: [info.field_names.len]bool = @splat(false);
    var bytes = data;
    if (try std.fmt.parseInt(u32, try part(&bytes), 10) != version) return error.Version;
    var value: S = .{};
    while (bytes.len > 0) {
        const name = try part(&bytes);
        const kind = try part(&bytes);
        const raw = try part(&bytes);
        var matched = false;
        inline for (info.field_names, info.field_types, 0..) |key, T, i| {
            if (std.mem.eql(u8, name, key)) {
                if (seen[i]) return error.Duplicate;
                if (!std.mem.eql(u8, kind, tag(T))) return error.TypeChanged;
                if (T == Text and !std.unicode.utf8ValidateSlice(raw)) return error.InvalidText;
                @field(value, key) = if (T == Text) raw else try std.fmt.parseInt(T, raw, 10);
                seen[i] = true;
                matched = true;
            }
        }
        if (!matched) return error.Removed;
    }
    return value;
}

test "unrelated shape, added field, text, defaults, reordering, explicit reset" {
    const Old = struct { city: Text = "", count: u32 = 12 };
    const New = struct { count: u32 = 0, extra: u64 = 42, city: Text = "" };
    var buf: Buffer = undefined;
    const bytes = try encode(&buf, 1, Old{ .city = "Zürich\t東京\n" });
    const restored = try decode(New, 1, bytes);
    try std.testing.expectEqualStrings("Zürich\t東京\n", restored.city);
    try std.testing.expectEqual(12, restored.count);
    try std.testing.expectEqual(42, restored.extra);
    try std.testing.expectError(error.Version, decode(New, 2, bytes));
    try std.testing.expectError(error.Removed, decode(struct { count: u32 = 0 }, 1, bytes));
    try std.testing.expectError(error.TypeChanged, decode(struct { city: Text = "", count: u64 = 0 }, 1, bytes));
    try std.testing.expectError(error.Truncated, decode(Old, 1, bytes[0 .. bytes.len - 1]));
}

test "reject duplicate names, invalid text and overflow" {
    const S = struct { a: u32 = 7, b: Text = "" };
    const one = "a\x00u32\x001\x00";
    try std.testing.expectError(error.Duplicate, decode(S, 1, "1\x00" ++ one ++ one));
    try std.testing.expectError(error.InvalidText, decode(S, 1, "1\x00b\x00text\x00\xff\x00"));
    try std.testing.expectError(error.Overflow, decode(S, 1, "1\x00a\x00u32\x004294967296\x00"));
}
