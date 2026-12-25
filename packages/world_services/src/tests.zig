const std = @import("std");
const services = @import("world_services");
const geocode = services.geocode;
const osrm = services.osrm;
const overpass = services.overpass;
const testing = std.testing;
const a = testing.allocator;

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
    var result = try geocode.parseResponse(a, @embedFile("photon_tokyo"), "Tokyo");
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
            .json = @embedFile("photon_paris_bakeries"),
            .city = "Paris",
            .key = "shop",
            .value = "bakery",
            .bbox = .{ .west = 2.29, .south = 48.83, .east = 2.42, .north = 48.9 },
        },
        .{
            .json = @embedFile("photon_tokyo_cafes"),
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
    var result = try geocode.parseResponse(a, @embedFile("photon_shibuya"), "Shibuya Station");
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
    const bytes = try a.dupe(u8, @embedFile("photon_austin_reverse"));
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

const paris = [_]osrm.Stop{
    .{ .position = .{ .lat = 48.858370, .lon = 2.294481 }, .name = "Eiffel Tower" },
    .{ .position = .{ .lat = 48.860611, .lon = 2.337644 }, .name = "Louvre Museum" },
};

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

test "Paris routes provide honest estimates and mode-specific alternatives" {
    const fixtures = [_][]const u8{ @embedFile("osrm_paris"), @embedFile("osrm_paris_cycle"), @embedFile("osrm_paris_walk") };
    var previous_duration: f64 = 0;
    for ([_]osrm.Mode{ .driving, .cycling, .walking }, fixtures) |mode, json| {
        var result = try osrm.parseResponse(a, mode, &paris, json);
        defer result.deinit();
        try testing.expectEqual(mode, result.mode);
        try testing.expect(result.routes.len > 1);
        const route = result.routes[0];
        try testing.expect(route.duration_s > previous_duration);
        previous_duration = route.duration_s;
        try testing.expect(route.distance_m > 3_000);
        try testing.expect(route.geometry.len > 25);
        try testing.expectApproxEqAbs(48.858, route.geometry[0].lat, 0.002);
        const leg = route.legs[0];
        try testing.expectEqual(route.distance_m, leg.distance_m);
        try testing.expectEqual(route.duration_s, leg.duration_s);
        try testing.expectEqualStrings(@tagName(mode), leg.steps[0].travel_mode);
        try testing.expectEqual(osrm.ManeuverKind.depart, leg.steps[0].maneuver.kind);
        try testing.expect(std.mem.startsWith(u8, leg.steps[0].instruction, "Head northeast on "));
        if (mode == .driving) {
            const turn = for (leg.steps) |step| {
                if (std.mem.eql(u8, step.instruction, "Turn right onto Rue de Rivoli")) break step;
            } else return error.ExpectedRueDeRivoli;
            try testing.expectEqual(osrm.ManeuverKind.turn, turn.maneuver.kind);
            try testing.expectEqual(@as(?osrm.ManeuverModifier, .right), turn.maneuver.modifier);
            try testing.expectEqual(osrm.TollEvidence.unknown, turn.toll);
            try testing.expectApproxEqAbs(104.4294912, result.waypoints[0].distance_m, 0.001);
            try testing.expectApproxEqAbs(140.085289, result.waypoints[1].distance_m, 0.001);
            for (result.routes) |alternative| {
                const steps = alternative.legs[0].steps;
                try testing.expectEqual(result.waypoints[0].position.?, steps[0].position);
                try testing.expectEqual(result.waypoints[1].position.?, steps[steps.len - 1].position);
            }
        }
        try testing.expectEqualStrings("Arrive at Louvre Museum", leg.steps[leg.steps.len - 1].instruction);
    }
    try testing.expectError(error.Unavailable, osrm.parseResponse(a, .walking, &paris, @embedFile("osrm_paris")));
}

test "a repeat stop stays in order and an ocean crossing reports NoRoute" {
    const loop = paris ++ [_]osrm.Stop{paris[0]};
    var result = try osrm.parseResponse(a, .driving, &loop, @embedFile("osrm_paris_multistop"));
    defer result.deinit();
    const legs = result.routes[0].legs;
    try testing.expectEqual(@as(usize, 2), legs.len);
    try testing.expectEqual(@as(usize, 3), result.waypoints.len);
    try testing.expectEqual(result.waypoints[0], result.waypoints[2]);
    try testing.expectEqual(result.waypoints[1].position.?, legs[0].steps[legs[0].steps.len - 1].position);
    try testing.expectEqual(result.waypoints[1].position.?, legs[1].steps[0].position);
    try testing.expectEqualStrings("Arrive at Louvre Museum", legs[0].steps[legs[0].steps.len - 1].instruction);
    try testing.expectEqualStrings("Arrive at Eiffel Tower", legs[1].steps[legs[1].steps.len - 1].instruction);

    const crossing = [_]osrm.Stop{
        .{ .position = .{ .lat = 45.5152, .lon = -122.6784 } },
        .{ .position = .{ .lat = 35.6812, .lon = 139.7671 } },
    };
    try testing.expectError(error.NoRoute, osrm.parseResponse(a, .driving, &crossing, @embedFile("osrm_no_route")));
}

test "OSRM retains roundabout exits and explicitly reports ferries and tolls" {
    const json =
        \\{"code":"Ok","routes":[{"distance":900,"duration":120,"geometry":"????","legs":[
        \\{"distance":900,"duration":120,"steps":[
        \\{"name":"D4","mode":"driving","distance":100,"duration":10,
        \\"maneuver":{"type":"roundabout","modifier":"slight right","exit":3,"bearing_after":15,"location":[0,0]}},
        \\{"name":"Harbour Line","mode":"ferry","distance":700,"duration":100,
        \\"maneuver":{"type":"notification","modifier":"straight","bearing_after":15,"location":[0,0]},
        \\"intersections":[{},{"classes":["restricted","toll"]}]},
        \\{"name":"Quay Road","mode":"driving","distance":100,"duration":10,
        \\"maneuver":{"type":"notification","modifier":"straight","bearing_after":15,"location":[0,0]},
        \\"intersections":[{"classes":[]}]},
        \\{"name":"","mode":"driving","distance":0,"duration":0,
        \\"maneuver":{"type":"arrive","bearing_after":0,"location":[0,0]}}
        \\]}]}]}
    ;
    var result = try osrm.parseResponse(a, .driving, &paris, json);
    defer result.deinit();
    const steps = result.routes[0].legs[0].steps;
    try testing.expectEqual(@as(usize, 4), steps.len);
    try testing.expectEqual(osrm.ManeuverKind.roundabout, steps[0].maneuver.kind);
    try testing.expectEqual(@as(?osrm.ManeuverModifier, .slight_right), steps[0].maneuver.modifier);
    try testing.expectEqual(@as(?u32, 3), steps[0].maneuver.exit);
    try testing.expectEqualStrings("At the roundabout, take exit 3 onto D4", steps[0].instruction);
    try testing.expectEqual(osrm.TollEvidence.unknown, steps[0].toll);
    try testing.expectEqualStrings("ferry", steps[1].travel_mode);
    try testing.expectEqual(osrm.TollEvidence.reported, steps[1].toll);
    try testing.expectEqualStrings("Take the ferry (Harbour Line). Toll reported.", steps[1].instruction);
    try testing.expectEqual(osrm.TollEvidence.unknown, steps[2].toll);
    try testing.expectEqualStrings("Leave the ferry and continue on Quay Road", steps[2].instruction);
    try testing.expectEqualStrings("Arrive at Louvre Museum", steps[3].instruction);
    try testing.expectEqual(@as(usize, 0), result.waypoints.len);
}

test "polyline6 decodes signed values and rejects truncated or excessive values" {
    const points = try osrm.decodePolyline6(a, "?A@C");
    defer a.free(points);
    try testing.expectEqualSlices(services.LatLon, &.{ .{ .lat = 0, .lon = 0.000001 }, .{ .lat = -0.000001, .lon = 0.000003 } }, points);
    for ([_][]const u8{ "", "??A", "_", "??? ", "~~~~~~~~~~~??", "~~~~~^?" }) |invalid| {
        try testing.expectError(error.InvalidResponse, osrm.decodePolyline6(a, invalid));
    }
}

test "Overpass place enrichment preserves tags and reports a timed-out result" {
    var result = try overpass.parseResponse(a, @embedFile("overpass_paris"));
    defer result.deinit();
    const eiffel = result.places[0];
    try testing.expectEqual(services.OsmRef{ .type = .way, .id = 5013364 }, eiffel.osm);
    try testing.expectEqualStrings("Tour Eiffel", eiffel.name);
    try testing.expectEqualStrings("fr:Tour Eiffel", eiffel.wikipedia);
    try testing.expectEqualStrings("limited", eiffel.wheelchair);
    try testing.expectEqualStrings("5", eiffel.address.housenumber);
    try testing.expectEqualStrings("Avenue Anatole France", eiffel.address.street);
    try testing.expectEqualStrings("75007", eiffel.address.postcode);
    try testing.expect(eiffel.address.tags.len >= 4);
    try testing.expect(eiffel.website.len > 0 and eiffel.opening_hours.len > 0);
    try testing.expect(eiffel.position.?.valid());
    try testing.expectError(error.Timeout, overpass.parseResponse(a, "{\"elements\":[],\"remark\":\"runtime error: Query timed out\"}"));
}

test "Overpass nearby records node and area POIs with positions" {
    var result = try overpass.parseResponse(a, @embedFile("overpass_austin_nearby"));
    defer result.deinit();
    var fountain = false;
    var garden = false;
    for (result.places) |place| {
        try testing.expect(place.position.?.valid());
        if (place.osm.type == .node and std.mem.eql(u8, place.name, "East Drinking Fountain")) {
            try testing.expectEqualStrings("fountain", place.category);
            fountain = true;
        }
        if (place.osm.type == .way and place.osm.id == 269074930) garden = true;
    }
    try testing.expect(fountain and garden);
}
