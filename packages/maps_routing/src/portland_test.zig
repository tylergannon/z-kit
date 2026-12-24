const std = @import("std");
const maps = @import("maps_routing");

test "NW 10th and NW 11th carry drivers in opposite directions" {
    const a = std.testing.allocator;
    var graph = try maps.Graph.portland(a);
    defer graph.deinit();
    // The mapped one-way blocks bound Jamison Square and the Brewery Blocks.
    const trips = [_]struct { south: maps.LatLon, north: maps.LatLon, northbound: bool, name: []const u8 }{
        .{ .south = .{ .lat = 45.522985, .lon = -122.6811166 }, .north = .{ .lat = 45.5251186, .lon = -122.6811959 }, .northbound = true, .name = "NW 10th Ave" },
        .{ .south = .{ .lat = 45.5229609, .lon = -122.6821228 }, .north = .{ .lat = 45.5251005, .lon = -122.6821998 }, .northbound = false, .name = "NW 11th Ave" },
    };
    const drive: maps.Options = .{ .mode = .driving };
    for (trips) |trip| {
        const from = if (trip.northbound) trip.south else trip.north;
        const to = if (trip.northbound) trip.north else trip.south;
        var forward = try graph.routeLatLon(a, from, to, drive);
        defer forward.deinit();
        try std.testing.expectEqualStrings(trip.name, forward.steps[0].street_name);
        try std.testing.expect(forward.distance_m > 230 and forward.distance_m < 260);
        var reverse = try graph.routeLatLon(a, to, from, drive);
        defer reverse.deinit();
        try std.testing.expect(reverse.distance_m > forward.distance_m + 100);
    }
}

test "driving honors the Burnside via-way no-U-turn" {
    const a = std.testing.allocator;
    var graph = try maps.Graph.portland(a);
    defer graph.deinit();
    // Relation 5882462 bars a three-arc U-turn across the Burnside median at SW 3rd.
    var route = try graph.route(a, .{ .x = 291.49357, .y = -75.68612 }, .{ .x = 292.13312, .y = -64.03097 }, .{ .mode = .driving });
    defer route.deinit();
    try std.testing.expect(route.distance_m > 55);
}

test "all Portland modes route a downtown trip and driving finds a distinct alternate" {
    const a = std.testing.allocator;
    var graph = try maps.Graph.portland(a);
    defer graph.deinit();
    const start: maps.LatLon = .{ .lat = 45.52510, .lon = -122.68220 };
    const end: maps.LatLon = .{ .lat = 45.52230, .lon = -122.67792 };
    for ([_]maps.Mode{ .walking, .cycling, .driving }) |mode| {
        const options: maps.Options = .{ .mode = mode };
        var route = try graph.routeLatLon(a, start, end, options);
        defer route.deinit();
        try std.testing.expect(route.distance_m > 400 and route.distance_m < 1500);
        try std.testing.expect(route.eta_s > 0);
        try std.testing.expectEqual(maps.Maneuver.arrive, route.steps[route.steps.len - 1].maneuver);
        if (mode == .driving) {
            var alternative = (try graph.alternate(a, &route, options)) orelse return error.MissingAlternate;
            defer alternative.deinit();
            try std.testing.expectEqual(route.points[0], alternative.points[0]);
            try std.testing.expectEqual(route.points[route.points.len - 1], alternative.points[alternative.points.len - 1]);
            try std.testing.expect(!std.mem.eql(u8, std.mem.sliceAsBytes(route.points), std.mem.sliceAsBytes(alternative.points)));
        }
    }
}

test "I-405 traffic cannot turn directly onto West Burnside above it" {
    const a = std.testing.allocator;
    var graph = try maps.Graph.portland(a);
    defer graph.deinit();
    const freeway: maps.LatLon = .{ .lat = 45.5228286, .lon = -122.6858934 };
    const bridge: maps.LatLon = .{ .lat = 45.5228909, .lon = -122.68627 };
    const from = try graph.projection.project(freeway);
    const to = try graph.projection.project(bridge);
    try std.testing.expect(from.distance(to) < 35);
    const driving: maps.Options = .{ .mode = .driving };
    try std.testing.expectError(error.NoRoute, graph.route(a, from, to, driving));
    const east = try graph.projection.project(.{ .lat = 45.522901, .lon = -122.6856299 });
    var across = try graph.route(a, east, to, driving);
    defer across.deinit();
    try std.testing.expect(across.distance_m > 45 and across.distance_m < 55);
    try std.testing.expectEqualStrings("W Burnside St", across.steps[0].street_name);
}
