const std = @import("std");
const services = @import("world_services");
const overpass = services.overpass;
const testing = std.testing;
const a = testing.allocator;

test "Overpass place enrichment preserves tags and reports a timed-out result" {
    var result = try overpass.parseResponse(a, @embedFile("overpass_paris.json"));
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
    var result = try overpass.parseResponse(a, @embedFile("overpass_austin_nearby.json"));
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
