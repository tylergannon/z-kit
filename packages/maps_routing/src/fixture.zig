//! ZKMAP01 and ZKMAP02 street table reader. The street layout is shared across versions.
const std = @import("std");
const types = @import("types.zig");
const Allocator = std.mem.Allocator;

pub const Streets = struct {
    projection: types.Projection,
    roads: []const types.Road,
};

pub fn read(a: Allocator, bytes: []const u8) !Streets {
    if (bytes.len < 64) return error.InvalidMap;
    const place_stride: usize = if (std.mem.eql(u8, bytes[0..8], "ZKMAP01\x00"))
        84
    else if (std.mem.eql(u8, bytes[0..8], "ZKMAP02\x00"))
        96
    else
        return error.InvalidMap;
    const projection: types.Projection = .{
        .lat0 = @bitCast(int(u64, bytes, 8)),
        .lon0 = @bitCast(int(u64, bytes, 16)),
    };
    var at: usize = 64;
    const points_table = try table(bytes, &at, int(u32, bytes, 40), 8);
    const lines_table = try table(bytes, &at, int(u32, bytes, 44), 16);
    _ = try table(bytes, &at, int(u32, bytes, 48), 16); // Areas
    _ = try table(bytes, &at, int(u32, bytes, 52), 8); // Rings
    _ = try table(bytes, &at, int(u32, bytes, 56), place_stride); // Places
    const strings = try table(bytes, &at, int(u32, bytes, 60), 1);
    if (at != bytes.len) return error.InvalidMap;

    const points = try a.alloc(types.Point, points_table.len / 8);
    for (points, 0..) |*point, i| {
        point.* = .{ .x = float(points_table, i * 8), .y = float(points_table, i * 8 + 4) };
    }

    const roads = try a.alloc(types.Road, lines_table.len / 16);
    for (roads, 0..) |*road, i| {
        const line = lines_table[i * 16 ..][0..16];
        const flags = line[1];
        road.* = .{
            .class = std.enums.fromInt(types.RoadClass, line[0]) orelse return error.InvalidMap,
            .name = try window(u8, strings, int(u32, line, 4), int(u16, line, 2)),
            .points = try window(types.Point, points, int(u32, line, 8), int(u32, line, 12)),
            .direction = if (flags & 1 != 0) .forward else .both,
            .layer = if (flags & 2 != 0) .bridge else if (flags & 4 != 0) .tunnel else .surface,
        };
    }
    return .{ .projection = projection, .roads = roads };
}

pub fn window(comptime T: type, items: []const T, start: usize, count: usize) ![]const T {
    if (start > items.len or count > items.len - start) return error.InvalidMap;
    return items[start..][0..count];
}

pub fn table(bytes: []const u8, at: *usize, count: usize, stride: usize) ![]const u8 {
    if (count > (bytes.len - at.*) / stride) return error.InvalidMap;
    const len = count * stride;
    defer at.* += len;
    return bytes[at.*..][0..len];
}

pub fn int(comptime T: type, bytes: []const u8, at: usize) T {
    return std.mem.readInt(T, bytes[at..][0..@sizeOf(T)], .little);
}

pub fn float(bytes: []const u8, at: usize) f32 {
    return @bitCast(int(u32, bytes, at));
}
