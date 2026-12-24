const std = @import("std");
const maps = @import("root.zig");

test "the drawing adapter skips the place table using the file version" {
    const a = std.testing.allocator;
    const versions = .{ .{ "ZKMAP01\x00", 84 }, .{ "ZKMAP02\x00", 96 } };
    inline for (versions) |version| {
        var bytes: [64 + version[1] + 1]u8 = @splat(0);
        @memcpy(bytes[0..8], version[0]);
        std.mem.writeInt(u32, bytes[56..60], 1, .little); // One place
        std.mem.writeInt(u32, bytes[60..64], 1, .little); // One string byte
        var graph = try maps.Graph.fromZkMap(a, &bytes);
        defer graph.deinit();
        try std.testing.expectEqual(0, graph.nodeCount());
        try std.testing.expectError(error.InvalidMap, maps.Graph.fromZkMap(a, bytes[0 .. bytes.len - 1]));
    }
}

test "turns, distance, ETA and trail on merged streets" {
    const a = std.testing.allocator;
    const start: maps.Point = .{ .x = 0, .y = 100 };
    const goal: maps.Point = .{ .x = 100, .y = 0 };
    var graph = try maps.Graph.init(a, .{ .lat0 = 45, .lon0 = -122 }, &.{
        .{ .name = "NW 11th Ave", .points = &.{ start, .{ .x = 0, .y = -100 } } },
        .{ .name = "NW Couch St", .points = &.{ .{ .x = -100, .y = 0 }, goal } },
    });
    defer graph.deinit();
    var route = try graph.route(a, start, goal, .{});
    defer route.deinit();
    try std.testing.expectEqual(200, route.distance_m);
    try std.testing.expectEqual(150, route.eta_s);
    try std.testing.expectEqual(3, route.steps.len);
    try std.testing.expectEqualStrings("Head north on NW 11th Ave · 100 m", route.steps[0].instruction);
    try std.testing.expectEqualStrings("Turn right onto NW Couch St · 100 m", route.steps[1].instruction);
    try std.testing.expectEqual(maps.Maneuver.arrive, route.steps[2].maneuver);
    try std.testing.expectEqual(@as(?maps.Route, null), try graph.alternate(a, &route, .{}));
    const samples = try route.sampleTrail(a, 60);
    defer a.free(samples);
    try std.testing.expectEqual(4, samples.len);
    try std.testing.expectEqual(150, samples[3].elapsed_s);
    try std.testing.expectEqual(graph.projection.latLon(goal), samples[3].at);
    try std.testing.expect(maps.playbackPoint(samples, 90) != null);
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    try maps.writeGpx(&out.writer, "Walk & <coffee>", samples, 0);
    try std.testing.expect(std.mem.indexOf(u8, out.written(), "Walk &amp; &lt;coffee&gt;") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.written(), "1970-01-01T00:02:30.000Z") != null);
}

test "preferences change cost and preserve physical distance and ETA" {
    const a = std.testing.allocator;
    const start: maps.Point = .{ .x = 0, .y = 0 };
    const end: maps.Point = .{ .x = 100, .y = 0 };
    const bend: maps.Point = .{ .x = 50, .y = 32 };
    var graph = try maps.Graph.init(a, .{ .lat0 = 45, .lon0 = -122 }, &.{
        .{ .name = "Arterial", .class = .primary, .points = &.{ start, end }, .speed_limit_kmh = 32 },
        .{ .name = "Greenway", .points = &.{ start, bend, end }, .greenway = true },
    });
    defer graph.deinit();
    var direct = try graph.route(a, start, end, .{ .mode = .driving });
    defer direct.deinit();
    try std.testing.expectEqualStrings("Arterial", direct.steps[0].street_name);
    try std.testing.expectApproxEqAbs(11.25, direct.eta_s, 1e-9);
    var preferred = try graph.route(a, start, end, .{ .mode = .driving, .avoid_major = true, .prefer_greenways = true });
    defer preferred.deinit();
    try std.testing.expectEqualStrings("Greenway", preferred.steps[0].street_name);
    try std.testing.expectApproxEqAbs(preferred.distance_m * 3.6 / 27, preferred.eta_s, 1e-9);
}

test "same snapped point yields one trail fix, and invalid playback intervals fail" {
    const a = std.testing.allocator;
    const start: maps.Point = .{ .x = 0, .y = 0 };
    var graph = try maps.Graph.init(a, .{ .lat0 = 45, .lon0 = -122 }, &.{
        .{ .points = &.{ start, .{ .x = 50, .y = 0 } } },
    });
    defer graph.deinit();
    var route = try graph.route(a, start, start, .{});
    defer route.deinit();
    const samples = try route.sampleTrail(a, 1);
    defer a.free(samples);
    try std.testing.expectEqual(1, samples.len);
    try std.testing.expectEqual(0, samples[0].elapsed_s);
    try std.testing.expectEqual(maps.Maneuver.arrive, route.steps[0].maneuver);
    try std.testing.expectError(error.InvalidInterval, route.sampleTrail(a, 0));
}

test "graph, routes and playback clean up on allocation failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, allocateTrip, .{});
}

fn allocateTrip(a: std.mem.Allocator) !void {
    const start: maps.Point = .{ .x = 0, .y = 0 };
    const end: maps.Point = .{ .x = 100, .y = 0 };
    var graph = try maps.Graph.init(a, .{ .lat0 = 45, .lon0 = -122 }, &.{
        .{ .points = &.{ start, end } },
        .{ .points = &.{ start, .{ .x = 50, .y = 50 }, end } },
    });
    defer graph.deinit();
    var route = try graph.route(a, start, end, .{});
    defer route.deinit();
    var alt = (try graph.alternate(a, &route, .{})) orelse return error.ExpectedAlternate;
    defer alt.deinit();
    const samples = try alt.sampleTrail(a, 10);
    defer a.free(samples);
}
