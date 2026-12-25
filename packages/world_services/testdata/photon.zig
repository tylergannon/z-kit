const std = @import("std");
const services = @import("world_services");
const geocode = services.geocode;
const testing = std.testing;
const a = testing.allocator;

test "degrees and minutes parse locally using ASCII and Unicode prime marks" {
    var client = services.Client.init(a, testing.io, .{ .offline_only = true });
    defer client.deinit();
    for ([_][]const u8{ "48°51'N 2°21'E", "48°51′N 2°21′E", " 48° 51′ n, 2° 21′ e " }) |text| {
        const point = geocode.parseCoordinates(text).?;
        try testing.expectApproxEqAbs(48.85, point.lat, 0.000001);
        try testing.expectApproxEqAbs(2.35, point.lon, 0.000001);
        var results = try geocode.search(&client, text, null, null);
        defer results.deinit();
        try testing.expectEqualStrings("coordinate", results.places[0].category);
        try testing.expectEqual(point, results.places[0].position);
    }
    const south_west = geocode.parseCoordinates("0°30′S 2°21.6′W").?;
    try testing.expectEqual(@as(f64, -0.5), south_west.lat);
    try testing.expectApproxEqAbs(-2.36, south_west.lon, 0.000001);
    try testing.expectEqual(services.LatLon{ .lat = -0.5, .lon = -2.35 }, geocode.parseCoordinates("-0°30′; -2°21′").?);
    try testing.expectEqual(services.LatLon{ .lat = 45.52, .lon = -122.68 }, geocode.parseCoordinates("45.52 -122.68").?);
    try testing.expectEqual(services.LatLon{ .lat = 45.52, .lon = -122.68 }, geocode.parseCoordinates("45.52N 122.68W").?);
    for ([_][]const u8{ "48°60′N 2°21′E", "48.5°51'N 2°21'E", "48°51N 2°21′E", "90°1′N 2°21′E", "48°51′E 2°21′N", "48°′N 2°21′E" }) |text| {
        try testing.expect(geocode.parseCoordinates(text) == null);
    }
}

test "Photon finds Tokyo across the Pacific and exposes its extent" {
    var result = try geocode.parseResponse(a, @embedFile("photon_tokyo.json"), "Tokyo");
    defer result.deinit();
    const tokyo = result.places[0];
    try testing.expectEqualStrings("東京都", tokyo.name);
    try testing.expectEqualStrings("place", tokyo.osm_key);
    try testing.expectEqualStrings("province", tokyo.osm_value);
    try testing.expectEqualStrings("日本", tokyo.country);
    try testing.expectEqual(services.OsmRef{ .type = .relation, .id = 1543125 }, tokyo.osm.?);
    try testing.expectApproxEqAbs(139.7639, tokyo.position.lon, 0.0001);
    try testing.expect(tokyo.extent.?.north > tokyo.position.lat);
}

test "Photon category fixtures contain local Paris bakeries and Tokyo cafés" {
    const SearchFixture = struct {
        json: []const u8,
        city: []const u8,
        key: []const u8,
        value: []const u8,
        bbox: services.Bounds,
    };
    const fixtures = [_]SearchFixture{
        .{
            .json = @embedFile("photon_paris_bakeries.json"),
            .city = "Paris",
            .key = "shop",
            .value = "bakery",
            .bbox = .{ .west = 2.29, .south = 48.83, .east = 2.42, .north = 48.9 },
        },
        .{
            .json = @embedFile("photon_tokyo_cafes.json"),
            .city = "Tokyo",
            .key = "amenity",
            .value = "cafe",
            .bbox = .{ .west = 139.71, .south = 35.64, .east = 139.81, .north = 35.72 },
        },
    };
    for (fixtures) |fixture| {
        var result = try geocode.parseResponse(a, fixture.json, null);
        defer result.deinit();
        try testing.expect(result.places.len >= 6);
        for (result.places) |place| {
            try testing.expect(fixture.bbox.contains(place.position));
            try testing.expectEqualStrings(fixture.city, place.city);
            try testing.expectEqualStrings(fixture.key, place.osm_key);
            try testing.expectEqualStrings(fixture.value, place.osm_value);
        }
    }
}

test "bounded searches keep coordinate lookup local and obey offline mode" {
    var client = services.Client.init(a, testing.io, .{ .offline_only = true });
    defer client.deinit();
    const options: geocode.SearchOptions = .{ .bbox = .{ .west = 2.29, .south = 48.83, .east = 2.42, .north = 48.9 } };
    var paris_hit = try geocode.searchWithOptions(&client, "48.85, 2.35", options, null);
    defer paris_hit.deinit();
    try testing.expectEqual(@as(usize, 1), paris_hit.places.len);
    var tokyo_miss = try geocode.searchWithOptions(&client, "35.68, 139.76", options, null);
    defer tokyo_miss.deinit();
    try testing.expectEqual(@as(usize, 0), tokyo_miss.places.len);
    try testing.expectError(error.Offline, geocode.searchWithOptions(&client, "boulangerie", options, null));
    try testing.expectError(error.InvalidInput, geocode.searchWithOptions(&client, "bakery", .{
        .bbox = .{ .west = 2.29, .south = 48.9, .east = 2.42, .north = 48.83 },
    }, null));
}

test "Photon merges Shibuya entrances and the same-name bus stop" {
    var result = try geocode.parseResponse(a, @embedFile("photon_shibuya.json"), "Shibuya Station");
    defer result.deinit();
    try testing.expectEqualStrings("Shibuya Station", result.places[0].name);
    try testing.expectEqualStrings("subway_entrance", result.places[0].osm_value);
    var matches: usize = 0;
    for (result.places) |place| {
        if (std.mem.eql(u8, place.name, "Shibuya Station")) matches += 1;
    }
    try testing.expectEqual(@as(usize, 1), matches);
}

test "Photon reverse preserves Austin landmark and formats the address" {
    const bytes = try a.dupe(u8, @embedFile("photon_austin_reverse.json"));
    var result = geocode.parseResponse(a, bytes, null) catch |err| {
        a.free(bytes);
        return err;
    };
    @memset(bytes, 0);
    a.free(bytes);
    defer result.deinit();
    const place = result.places[0];
    try testing.expectEqualStrings("Goddess of Liberty", place.name);
    try testing.expectEqualStrings("Austin", place.city);
    try testing.expectEqualStrings("Downtown", place.locality);
    try testing.expect(std.mem.find(u8, place.formatted_address, "Austin, TX") != null);
    try testing.expectEqualStrings("United States", place.country);
}
