const std = @import("std");
const services = @import("world_services");
const osrm = services.osrm;
const testing = std.testing;
const a = testing.allocator;

pub const paris = [_]osrm.Stop{
    .{ .position = .{ .lat = 48.858370, .lon = 2.294481 }, .name = "Eiffel Tower" },
    .{ .position = .{ .lat = 48.860611, .lon = 2.337644 }, .name = "Louvre Museum" },
};

test "Paris routes provide honest estimates and mode-specific alternatives" {
    const fixtures = [_][]const u8{ @embedFile("osrm_paris.json"), @embedFile("osrm_paris_cycle.json"), @embedFile("osrm_paris_walk.json") };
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
    try testing.expectError(error.Unavailable, osrm.parseResponse(a, .walking, &paris, @embedFile("osrm_paris.json")));
}

test "a repeat stop stays in order and an ocean crossing reports NoRoute" {
    const loop = paris ++ [_]osrm.Stop{paris[0]};
    var result = try osrm.parseResponse(a, .driving, &loop, @embedFile("osrm_paris_multistop.json"));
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
    try testing.expectError(error.NoRoute, osrm.parseResponse(a, .driving, &crossing, @embedFile("osrm_no_route.json")));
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
