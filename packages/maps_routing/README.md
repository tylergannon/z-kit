# Maps Routing

Offline walking, cycling, and driving directions in a standard-library-only Zig 0.17.1 package. The package embeds a street graph for downtown Portland and also accepts custom road polylines.

```zig
const routing = @import("maps_routing");

var graph = try routing.Graph.portland(allocator);
defer graph.deinit();

const options: routing.Options = .{ .mode = .cycling, .prefer_greenways = true };
var trip = try graph.routeLatLon(
    allocator,
    .{ .lat = 45.52510, .lon = -122.68220 },
    .{ .lat = 45.52230, .lon = -122.67792 },
    options,
);
defer trip.deinit();

if (try graph.alternate(allocator, &trip, options)) |other| {
    var alternative = other;
    defer alternative.deinit();
    // Draw alternative.points or compare its distance_m and eta_s.
}
```

Import module `maps_routing` from the Zig package dependency. `Graph.route` accepts map-space points in metres, with x east and y south. `Graph.routeLatLon` accepts latitude and longitude in degrees. An app can pass a place’s map coordinates directly to `route`. The router snaps both endpoints to the nearest vertex accessible to the mode. Returned distances cover the network segment between those vertices. Routing can return `error.NoRoute` when the extract ends or the directed network leaves the two vertices disconnected.

A* minimizes estimated travel time with road-class and route-preference weights. ETA uses speeds and available speed limits and excludes weighting penalties. The alternate favors reduced overlap, then tries blocking individual hops if the primary still wins. Route steps carry instructions and inclusive indices into the route polyline.

A graph is immutable after construction. Workers can share it while each uses a suitable allocator for its queries. Route points, instructions, and timestamps are owned by the route. Keep the graph alive for `alternate` and free both objects with their `deinit` methods.

`Route.sampleTrail(allocator, interval_s)` returns caller-owned GPS fixes at estimated elapsed times. `playbackPoint` also accepts recorded fixes with ordered elapsed times. `writeGpx` writes either track to a `std.Io.Writer`, with UTC timestamps if supplied with a Unix start time.

## Street data

Use `Graph.portland` for the included extract or `Graph.fromRoutingData` to read a compatible `ZKROUT01` binary. The format stores little-endian tables for OSM nodes, street ways, directed mode-filtered arcs, turn restriction states, transitions, and street names. See [data attribution](data/ATTRIBUTION.md) for the OSM license, coverage, and converter command.

`Graph.init` builds from `Road` polylines and infers junctions from bounded geometry contacts. `Graph.fromZkMap` adapts `ZKMAP01` and `ZKMAP02` drawing fixtures through that path. The raw Portland extract retains OSM node IDs and travel direction independently of drawing simplification. For generic polylines, bridge and tunnel flags keep mid-span crossings separated.

The extract models static access, mode-specific direction, numeric `maxspeed`, cycling facilities and supported OSM turn restrictions. The access policy excludes private, customer-only and destination-only roads. Traffic, conditional tags and lane-specific rules are outside the model.

```sh
zig build test
zig build test -Doptimize=ReleaseSafe
```

Both commands test the embedded raw Portland graph. In the monorepo they also check alignment and routing against the Maps app’s real drawing fixture. To run those drawing checks outside the monorepo, use `-Dfixture=/path/to/portland.zkmap`.
