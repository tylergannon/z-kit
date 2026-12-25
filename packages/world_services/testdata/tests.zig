const std = @import("std");
const services = @import("world_services");
const geocode = services.geocode;
const osrm = services.osrm;
const overpass = services.overpass;
const testing = std.testing;
const a = testing.allocator;

comptime {
    _ = @import("photon.zig");
    _ = @import("osrm.zig");
    _ = @import("overpass.zig");
}

const paris = @import("osrm.zig").paris;

test "coordinate searches stay local with the strict network gate enabled" {
    var client = services.Client.init(a, testing.io, .{ .offline_only = true });
    defer client.deinit();
    var tokyo = try geocode.search(&client, "35.6812, 139.7671", null, null);
    defer tokyo.deinit();
    try testing.expectEqual(@as(usize, 1), tokyo.places.len);
    try testing.expectEqualStrings("coordinate", tokyo.places[0].category);
    try testing.expectEqual(services.LatLon{ .lat = 35.6812, .lon = 139.7671 }, tokyo.places[0].position);
    try testing.expectEqual(services.LatLon{ .lat = 48.8566, .lon = 2.3522 }, geocode.parseCoordinates("48.8566° N, 2.3522° E").?);
    try testing.expectEqual(services.LatLon{ .lat = -34.4, .lon = -58.5 }, geocode.parseCoordinates("34.4° s, 58.5° w").?);
    for ([_][]const u8{ "91, 2", "-90, -181", "nan, 4", "12e2, 9", "-1 N, 2", "1 E, 2 N", "1,2,3", "1, .", "1, 5_" }) |text| {
        try testing.expect(geocode.parseCoordinates(text) == null);
    }
    try testing.expectError(error.Offline, geocode.search(&client, "Tokyo", null, null));
    try testing.expectError(error.InvalidInput, geocode.search(&client, "91, 2", null, null));
    try testing.expectError(error.Offline, geocode.reverse(&client, tokyo.places[0].position, null));
    try testing.expectError(error.Offline, osrm.route(&client, .cycling, &paris, null));
    try testing.expectError(error.Offline, overpass.lookup(&client, .{ .type = .way, .id = 5013364 }, null));
    try testing.expectError(error.Offline, overpass.nearby(&client, .{ .south = 48.82, .west = 2.27, .north = 48.88, .east = 2.35 }, null));
    try testing.expectError(error.InvalidInput, overpass.nearby(&client, .{ .south = -90, .west = -180, .north = 90, .east = 180 }, null));
}

test "malformed endpoint options fail before transport" {
    var client = services.Client.init(a, testing.io, .{
        .offline_only = true,
        .photon_url = "http://127.0.0.1:8000/photon?lang=en",
        .overpass_url = "http://127.0.0.1:8000/interpreter#fragment",
        .osrm_driving_url = "/route/v1/car",
    });
    defer client.deinit();
    try testing.expectError(error.InvalidInput, geocode.search(&client, "Paris", null, null));
    try testing.expectError(error.InvalidInput, geocode.reverse(&client, paris[0].position, null));
    try testing.expectError(error.InvalidInput, overpass.lookup(&client, .{ .type = .way, .id = 5013364 }, null));
    try testing.expectError(error.InvalidInput, osrm.route(&client, .driving, &paris, null));
}

test "public services accept the reactive worker's atomic cancellation flag" {
    var client = services.Client.init(a, testing.io, .{ .offline_only = true });
    defer client.deinit();
    const flag = std.atomic.Value(bool).init(true);
    const point = paris[0].position;
    try testing.expectError(error.Canceled, geocode.search(&client, "35.6812, 139.7671", null, &flag));
    try testing.expectError(error.Canceled, geocode.reverse(&client, point, &flag));
    try testing.expectError(error.Canceled, osrm.route(&client, .driving, &paris, &flag));
    try testing.expectError(error.Canceled, overpass.lookup(&client, .{ .type = .way, .id = 5013364 }, &flag));
    try testing.expectError(error.Canceled, overpass.nearby(&client, .{ .south = 48.82, .west = 2.27, .north = 48.88, .east = 2.35 }, &flag));
}
