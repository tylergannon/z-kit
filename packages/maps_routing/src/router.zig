const std = @import("std");
const types = @import("types.zig");
const topology = @import("topology.zig");
const routing_data = @import("routing_data.zig");
const Point = types.Point;
const NodeId = topology.NodeId;
const Options = types.Options;
const TrackPoint = @import("trail.zig").TrackPoint;
const Allocator = std.mem.Allocator;

pub const Graph = struct {
    arena: std.heap.ArenaAllocator,
    projection: types.Projection,
    network: topology.Network,
    turns: routing_data.Turns = .{},

    /// Copies geometry and names. A live graph can be shared across routing workers.
    pub fn init(gpa: Allocator, projection: types.Projection, roads: []const types.Road) !Graph {
        if (!projection.valid()) return error.InvalidCoordinate;
        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        const network = try topology.Network.build(gpa, arena.allocator(), roads);
        return .{ .arena = arena, .projection = projection, .network = network };
    }

    pub fn fromZkMap(gpa: Allocator, bytes: []const u8) !Graph {
        var scratch: std.heap.ArenaAllocator = .init(gpa);
        defer scratch.deinit();
        const fixture = try @import("fixture.zig").read(scratch.allocator(), bytes);
        return init(gpa, fixture.projection, fixture.roads);
    }

    pub fn portland(gpa: Allocator) !Graph {
        return fromRoutingData(gpa, @embedFile("portland.zkroute"));
    }

    pub fn fromRoutingData(gpa: Allocator, bytes: []const u8) !Graph {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        var scratch: std.heap.ArenaAllocator = .init(gpa);
        defer scratch.deinit();
        const data = try routing_data.read(arena.allocator(), scratch.allocator(), bytes);
        return .{ .arena = arena, .projection = data.projection, .network = data.network, .turns = data.turns };
    }

    pub fn deinit(graph: *Graph) void {
        graph.arena.deinit();
        graph.* = undefined;
    }

    pub fn nodeCount(graph: *const Graph) usize {
        return graph.network.nodes.len;
    }

    /// Returns the closest junction or street vertex accessible to this mode.
    pub fn nearestNode(graph: *const Graph, at: Point, mode: types.Mode) ?Point {
        const id = graph.network.nearest(at, mode) orelse return null;
        return graph.network.nodes[id].point;
    }

    /// Route starts and ends at the closest mode-accessible vertices.
    /// A directed or disconnected network can leave those vertices unreachable.
    pub fn route(graph: *const Graph, gpa: Allocator, from: Point, to: Point, options: Options) !Route {
        if (!from.valid() or !to.valid()) return error.InvalidCoordinate;
        const start = graph.network.nearest(from, options.mode) orelse return error.NoRoadsForMode;
        const goal = graph.network.nearest(to, options.mode).?;
        var search = try Search.init(gpa, graph, options);
        defer search.deinit();
        const end = try search.run(start, goal, .{}) orelse return error.NoRoute;
        return search.result(start, end);
    }

    pub fn routeLatLon(graph: *const Graph, gpa: Allocator, from: types.LatLon, to: types.LatLon, options: Options) !Route {
        return graph.route(gpa, try graph.projection.project(from), try graph.projection.project(to), options);
    }

    /// A second path for the same snapped endpoints and options. Favors paths
    /// with less shared geometry, then tries excluding individual primary hops.
    /// The primary route must have been made by this live graph.
    pub fn alternate(graph: *const Graph, gpa: Allocator, primary: *const Route, options: Options) !?Route {
        if (primary.graph_nodes != graph.network.nodes.ptr or !std.meta.eql(primary.options, options)) {
            return error.IncompatibleRoute;
        }
        const ids = primary.node_ids;
        if (ids.len < 2) return null;
        const start = ids[0];
        const goal = ids[ids.len - 1];
        var search = try Search.init(gpa, graph, options);
        defer search.deinit();

        const shared = try gpa.alloc(NodeId, graph.nodeCount());
        defer gpa.free(shared);
        @memset(shared, no_node);
        for (ids[0 .. ids.len - 1], ids[1..]) |a, b| shared[a] = b;
        if (try search.run(start, goal, .{ .shared = shared })) |end| {
            var i = ids.len;
            var state = end;
            while (i > 0 and search.records[state].node == ids[i - 1]) {
                i -= 1;
                if (state == start) break;
                state = search.records[state].parent;
            }
            if (i != 0 or state != start) return try search.result(start, end);
        }

        const hop_count = ids.len - 1;
        for (0..hop_count) |offset| {
            // Start with central hops, where a diversion is more useful.
            const i = if (offset % 2 == 0) hop_count / 2 + offset / 2 else hop_count / 2 - offset / 2 - 1;
            if (try search.run(start, goal, .{ .blocked = .{ .a = ids[i], .b = ids[i + 1] } })) |end| {
                return try search.result(start, end);
            }
        }
        return null;
    }
};

pub const Maneuver = enum {
    head,
    straight,
    slight_left,
    slight_right,
    left,
    right,
    sharp_left,
    sharp_right,
    u_turn,
    arrive,
};

pub const Step = struct {
    maneuver: Maneuver,
    street_name: []const u8,
    instruction: []const u8,
    first_point: usize,
    last_point: usize, // Inclusive.
    distance_m: f64,
};

pub const Route = struct {
    arena: std.heap.ArenaAllocator,
    points: []const Point,
    steps: []const Step,
    distance_m: f64,
    eta_s: f64,
    projection: types.Projection,
    elapsed_s: []const f64,
    options: Options,
    graph_nodes: [*]const topology.Node,
    node_ids: []const NodeId,

    pub fn deinit(route: *Route) void {
        route.arena.deinit();
        route.* = undefined;
    }

    /// Samples by estimated travel time and includes both endpoints. Caller
    /// frees the samples. A zero-length route produces one sample at time zero.
    pub fn sampleTrail(route: *const Route, a: Allocator, interval_s: f64) ![]TrackPoint {
        if (!std.math.isFinite(interval_s) or interval_s <= 0) return error.InvalidInterval;
        const intervals = @ceil(route.eta_s / interval_s);
        if (intervals >= @as(f64, @floatFromInt(std.math.maxInt(u32)))) return error.TooManySamples;
        const count = 1 + @as(usize, @intFromFloat(intervals));
        const samples = try a.alloc(TrackPoint, count);
        var j: usize = 0;
        for (samples, 0..) |*sample, i| {
            const elapsed = if (i == count - 1) route.eta_s else @as(f64, @floatFromInt(i)) * interval_s;
            while (j + 1 < route.points.len and route.elapsed_s[j + 1] < elapsed) j += 1;
            const at = if (i == count - 1) route.points[route.points.len - 1] else route.points[j].interpolate(route.points[j + 1], (elapsed - route.elapsed_s[j]) /
                (route.elapsed_s[j + 1] - route.elapsed_s[j]));
            sample.* = .{ .at = route.projection.latLon(at), .elapsed_s = elapsed };
        }
        return samples;
    }
};

const no_node = std.math.maxInt(NodeId);
const Frontier = struct {
    state: u32,
    cost: f64,
    estimate: f64,

    fn order(_: void, a: Frontier, b: Frontier) std.math.Order {
        if (a.estimate != b.estimate) return std.math.order(a.estimate, b.estimate);
        if (a.cost != b.cost) return std.math.order(b.cost, a.cost);
        return std.math.order(a.state, b.state);
    }
};

const Record = struct {
    node: NodeId = no_node,
    cost: f64 = std.math.inf(f64),
    parent: NodeId = no_node,
    edge: topology.Edge = undefined,
};

const Diversion = struct {
    shared: ?[]const NodeId = null,
    blocked: ?struct { a: NodeId, b: NodeId } = null,
};

const Search = struct {
    gpa: Allocator,
    graph: *const Graph,
    options: Options,
    records: []Record,
    frontier: std.PriorityQueue(Frontier, void, Frontier.order) = .empty,

    fn init(gpa: Allocator, graph: *const Graph, options: Options) !Search {
        return .{ .gpa = gpa, .graph = graph, .options = options, .records = try gpa.alloc(Record, graph.nodeCount() + graph.turns.count()) };
    }

    fn deinit(s: *Search) void {
        s.gpa.free(s.records);
        s.frontier.deinit(s.gpa);
    }

    fn run(s: *Search, start: NodeId, goal: NodeId, diversion: Diversion) !?u32 {
        const network = s.graph.network;
        const mode = s.options.mode;
        const bit = types.modeBit(mode);
        const fastest_kmh: f64 = switch (mode) {
            .walking => 4.8,
            .cycling => 21.0,
            .driving => 85.0,
        };
        const min_seconds_per_m = 3.6 / fastest_kmh;
        const target = network.nodes[goal].point;
        @memset(s.records, .{});
        s.frontier.items.len = 0;
        s.records[start] = .{ .node = start, .cost = 0 };
        try s.frontier.push(s.gpa, .{
            .state = start,
            .cost = 0,
            .estimate = network.nodes[start].point.distance(target) * min_seconds_per_m,
        });
        while (s.frontier.pop()) |item| {
            const from = s.records[item.state];
            if (item.cost != from.cost) continue;
            if (from.node == goal) return item.state;
            const history = if (item.state < network.nodes.len) 0 else item.state - @as(u32, @intCast(network.nodes.len)) + 1;
            for (network.nodes[from.node].outgoing) |edge| {
                if (edge.modes & bit == 0) continue;
                if (diversion.blocked) |p| {
                    if ((p.a == from.node and p.b == edge.to) or (p.b == from.node and p.a == edge.to)) continue;
                }
                const turn = s.graph.turns.advance(history, edge.id, bit) orelse continue;
                const state = if (turn == 0) edge.to else @as(u32, @intCast(network.nodes.len)) + turn - 1;
                const road = network.roads[edge.road];
                var cost = travelSeconds(edge.length, road, mode) * types.costMultiplier(road, s.options);
                if (diversion.shared) |shared| {
                    if (shared[from.node] == edge.to or shared[edge.to] == from.node) cost *= 2;
                }
                const next = item.cost + cost;
                if (next >= s.records[state].cost) continue;
                s.records[state] = .{ .node = edge.to, .cost = next, .parent = item.state, .edge = edge };
                try s.frontier.push(s.gpa, .{
                    .state = state,
                    .cost = next,
                    .estimate = next + network.nodes[edge.to].point.distance(target) * min_seconds_per_m,
                });
            }
        }
        return null;
    }

    fn result(s: *const Search, start: NodeId, end: u32) !Route {
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        errdefer arena.deinit();
        const a = arena.allocator();
        const network = s.graph.network;
        var count: usize = 1;
        var state = end;
        while (state != start) : (count += 1) state = s.records[state].parent;
        const ids = try a.alloc(NodeId, count);
        const points = try a.alloc(Point, count);
        const elapsed = try a.alloc(f64, count);
        const path = try a.alloc(topology.Edge, count - 1);
        state = end;
        for (0..count) |i| {
            const j = count - 1 - i;
            const record = s.records[state];
            ids[j] = record.node;
            points[j] = network.nodes[record.node].point;
            if (j != 0) {
                path[j - 1] = record.edge;
                state = record.parent;
            }
        }

        var distance: f64 = 0;
        var steps: std.ArrayList(Step) = .empty;
        var first: usize = 0;
        var leg_distance: f64 = 0;
        var maneuver: Maneuver = .head;
        elapsed[0] = 0;
        for (path, 0..) |edge, i| {
            const road = network.roads[edge.road];
            if (i > 0) {
                const before = network.roads[path[i - 1].road];
                const turn = classifyTurn(points[i - 1], points[i], points[i + 1]);
                const same_street = std.mem.eql(u8, before.name, road.name) and
                    (road.name.len > 0 or before.class == road.class);
                const significant_unnamed_turn = road.name.len == 0 and path[i - 1].road != edge.road and turn != .straight;
                if (!same_street or turn == .u_turn or significant_unnamed_turn) {
                    try steps.append(a, try makeStep(a, points, maneuver, before, first, i, leg_distance));
                    first = i;
                    leg_distance = 0;
                    maneuver = turn;
                }
            }
            elapsed[i + 1] = elapsed[i] + travelSeconds(edge.length, road, s.options.mode);
            distance += edge.length;
            leg_distance += edge.length;
        }
        if (count > 1) {
            const last = network.roads[path[path.len - 1].road];
            try steps.append(a, try makeStep(a, points, maneuver, last, first, count - 1, leg_distance));
        }
        try steps.append(a, .{
            .maneuver = .arrive,
            .street_name = "",
            .instruction = "Arrive at your destination",
            .first_point = count - 1,
            .last_point = count - 1,
            .distance_m = 0,
        });
        return .{
            .arena = arena,
            .points = points,
            .steps = steps.items,
            .distance_m = distance,
            .eta_s = elapsed[count - 1],
            .projection = s.graph.projection,
            .elapsed_s = elapsed,
            .options = s.options,
            .graph_nodes = network.nodes.ptr,
            .node_ids = ids,
        };
    }
};

fn travelSeconds(metres: f64, road: types.Road, mode: types.Mode) f64 {
    const normal = types.speedKmh(road.class, mode);
    // The raw OSM graph can explicitly permit a mode on an atypical class.
    const default: f64 = if (normal != 0) normal else switch (mode) {
        .walking => 4.8,
        .cycling => 10,
        .driving => 12,
    };
    const speed = if (mode == .driving) @min(default, road.speed_limit_kmh orelse default) else default;
    return metres * (3.6 / speed);
}

fn classifyTurn(a: Point, b: Point, c: Point) Maneuver {
    const x = b.x - a.x;
    const y = b.y - a.y;
    const dx = c.x - b.x;
    const dy = c.y - b.y;
    const angle = std.math.radiansToDegrees(std.math.atan2(x * dy - y * dx, x * dx + y * dy));
    const abs = @abs(angle);
    if (abs < 20) return .straight;
    if (abs < 45) return if (angle > 0) .slight_right else .slight_left;
    if (abs < 125) return if (angle > 0) .right else .left;
    if (abs < 165) return if (angle > 0) .sharp_right else .sharp_left;
    return .u_turn;
}

fn makeStep(a: Allocator, points: []const Point, maneuver: Maneuver, road: types.Road, first: usize, last: usize, metres: f64) !Step {
    const name = try a.dupe(u8, road.name);
    const street = if (name.len != 0) name else switch (road.class) {
        .cycleway => "the cycleway",
        .footway, .pedestrian => "the path",
        .steps => "the steps",
        .motorway, .trunk => "the highway",
        else => "the road",
    };
    const heading = switch (maneuver) {
        .head => try std.fmt.allocPrint(a, "Head {s} on", .{compass(points[first], points[first + 1])}),
        .straight => "Continue onto",
        .slight_left => "Bear left onto",
        .slight_right => "Bear right onto",
        .left => "Turn left onto",
        .right => "Turn right onto",
        .sharp_left => "Turn sharply left onto",
        .sharp_right => "Turn sharply right onto",
        .u_turn => "Make a U-turn onto",
        .arrive => unreachable,
    };
    return .{
        .maneuver = maneuver,
        .street_name = name,
        .instruction = try std.fmt.allocPrint(a, "{s} {s} · {d:.0} m", .{ heading, street, metres }),
        .first_point = first,
        .last_point = last,
        .distance_m = metres,
    };
}

fn compass(a: Point, b: Point) []const u8 {
    const names = [_][]const u8{ "north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest" };
    const angle = std.math.radiansToDegrees(std.math.atan2(b.x - a.x, a.y - b.y));
    const index: usize = @intFromFloat(@mod(@round(angle / 45), 8));
    return names[index];
}
