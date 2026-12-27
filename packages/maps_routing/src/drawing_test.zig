const std = @import("std");
const maps = @import("maps_routing");

test "drawing fixture can build a legacy graph" {
    const a = std.testing.allocator;
    var graph = try maps.Graph.fromZkMap(a, @embedFile("portland.zkmap"));
    defer graph.deinit();
    try std.testing.expect(graph.nodeCount() > 2000);
    var route = try graph.routeLatLon(a, .{ .lat = 45.52510, .lon = -122.68220 }, .{ .lat = 45.52230, .lon = -122.67792 }, .{});
    defer route.deinit();
    try std.testing.expect(route.distance_m > 400 and route.distance_m < 1500);
}

test "the routing fixture overlays the checked-in Portland drawing" {
    const a = std.testing.allocator;
    var graph = try maps.Graph.portland(a);
    defer graph.deinit();
    var drawing = try maps.Graph.fromZkMap(a, @embedFile("portland.zkmap"));
    defer drawing.deinit();
    try std.testing.expectEqual(drawing.projection, graph.projection);
    try std.testing.expect(graph.nodeCount() >= 8500);
    const couch: maps.LatLon = .{ .lat = 45.5232, .lon = -122.6821 };
    const at = try graph.projection.project(couch);
    try std.testing.expectApproxEqAbs(couch.lat, graph.projection.latLon(at).lat, 1e-10);
    try std.testing.expectApproxEqAbs(couch.lon, graph.projection.latLon(at).lon, 1e-10);
    const draw_node = drawing.nearestNode(at, .driving).?;
    const route_node = graph.nearestNode(at, .driving).?;
    try std.testing.expect(draw_node.distance(route_node) < 35);
}
