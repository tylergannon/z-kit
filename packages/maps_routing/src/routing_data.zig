//! ZKROUT01 is a topology-preserving Portland OSM extract. All fields are little endian.
const std = @import("std");
const fixture = @import("fixture.zig");
const types = @import("types.zig");
const topology = @import("topology.zig");
const Allocator = std.mem.Allocator;
const table = fixture.table;
const int = fixture.int;

const State = struct {
    failure: u32,
    denied: u8,
    required: u8,
};

const Transition = struct {
    next: u32,
    required: u8,
};

pub const Turns = struct {
    states: []const State = &.{},
    transitions: std.AutoHashMapUnmanaged(u64, Transition) = .empty,

    pub fn count(turns: Turns) usize {
        return turns.states.len -| 1; // Root is the no-history state.
    }

    pub fn advance(turns: Turns, current: u32, arc: u32, modes: u8) ?u32 {
        if (turns.states.len == 0) return 0;
        var state = current;
        var matched: ?u32 = null;
        while (true) {
            const step = turns.transitions.get(key(state, arc));
            const data = turns.states[state];
            if (data.required & modes != 0 and (step == null or step.?.required & modes == 0)) return null;
            if (step) |transition| {
                if (turns.states[transition.next].denied & modes != 0) return null;
                if (matched == null) matched = transition.next;
            }
            if (state == 0) return matched orelse 0;
            state = data.failure;
        }
    }
};

pub const RoutingData = struct {
    projection: types.Projection,
    network: topology.Network,
    turns: Turns,
};

/// a owns the returned data. tmp is released as soon as the CSR graph is built.
pub fn read(a: Allocator, tmp: Allocator, bytes: []const u8) !RoutingData {
    if (bytes.len < 48 or !std.mem.eql(u8, bytes[0..8], "ZKROUT01")) return error.InvalidMap;
    const projection: types.Projection = .{
        .lat0 = @bitCast(int(u64, bytes, 8)),
        .lon0 = @bitCast(int(u64, bytes, 16)),
    };
    if (!projection.valid()) return error.InvalidCoordinate;
    var at: usize = 48;
    const node_data = try table(bytes, &at, int(u32, bytes, 24), 16);
    const road_data = try table(bytes, &at, int(u32, bytes, 28), 20);
    const arc_data = try table(bytes, &at, int(u32, bytes, 32), 16);
    const state_data = try table(bytes, &at, int(u32, bytes, 36), 8);
    const transition_data = try table(bytes, &at, int(u32, bytes, 40), 16);
    const string_data = try table(bytes, &at, int(u32, bytes, 44), 1);
    if (at != bytes.len or state_data.len == 0) return error.InvalidMap;

    const nodes = try a.alloc(topology.Node, node_data.len / 16);
    const states = try a.alloc(State, state_data.len / 8);
    if (@as(u64, nodes.len) + states.len - 1 >= std.math.maxInt(u32)) return error.NetworkTooLarge;
    var previous_id: u64 = 0;
    for (nodes, 0..) |*node, i| {
        const record = node_data[i * 16 ..][0..16];
        const osm_id = int(u64, record, 0);
        if (osm_id <= previous_id) return error.InvalidMap;
        previous_id = osm_id;
        const point: types.Point = .{ .x = fixture.float(record, 8), .y = fixture.float(record, 12) };
        if (!point.valid() or !projection.latLon(point).valid()) return error.InvalidCoordinate;
        node.* = .{ .point = point };
    }

    const roads = try a.alloc(types.Road, road_data.len / 20);
    const strings = try a.dupe(u8, string_data);
    previous_id = 0;
    for (roads, 0..) |*road, i| {
        const record = road_data[i * 20 ..][0..20];
        const osm_id = int(u64, record, 0);
        if (osm_id <= previous_id or record[15] > 1) return error.InvalidMap;
        previous_id = osm_id;
        const kmh_tenths = int(u16, record, 16);
        road.* = .{
            .points = &.{},
            .class = std.enums.fromInt(types.RoadClass, record[14]) orelse return error.InvalidMap,
            .name = try fixture.window(u8, strings, int(u32, record, 8), int(u16, record, 12)),
            .greenway = record[15] != 0,
            .speed_limit_kmh = if (kmh_tenths == 0) null else @as(f64, @floatFromInt(kmh_tenths)) / 10,
        };
    }

    const arcs = try tmp.alloc(topology.Arc, arc_data.len / 16);
    for (arcs, 0..) |*arc, i| {
        const record = arc_data[i * 16 ..][0..16];
        const from = int(u32, record, 0);
        const to = int(u32, record, 4);
        const modes = record[8];
        const road = int(u32, record, 12);
        if (from >= nodes.len or to >= nodes.len or road >= roads.len or modes == 0 or modes > 7) return error.InvalidMap;
        const length = nodes[from].point.distance(nodes[to].point);
        if (length == 0) return error.InvalidMap;
        arc.* = .{ .from = from, .edge = .{
            .to = to,
            .road = road,
            .length = length,
            .modes = modes,
            .id = @intCast(i),
        } };
    }

    for (states, 0..) |*state, i| {
        const record = state_data[i * 8 ..][0..8];
        state.* = .{ .failure = int(u32, record, 0), .denied = record[4], .required = record[5] };
        if (state.denied > 7 or state.required > 7 or state.failure >= @max(i, 1)) return error.InvalidMap;
    }
    if (states[0].denied != 0 or states[0].required != 0) return error.InvalidMap;
    var turns: Turns = .{ .states = states };
    try turns.transitions.ensureTotalCapacity(a, @intCast(transition_data.len / 16));
    for (0..transition_data.len / 16) |i| {
        const record = transition_data[i * 16 ..][0..16];
        const state = int(u32, record, 0);
        const arc = int(u32, record, 4);
        const next = int(u32, record, 8);
        if (next <= state or next >= states.len or arc >= arcs.len or record[12] > 7) return error.InvalidMap;
        const entry = turns.transitions.getOrPutAssumeCapacity(key(state, arc));
        if (entry.found_existing) return error.InvalidMap;
        entry.value_ptr.* = .{ .next = next, .required = record[12] };
    }

    return .{ .projection = projection, .network = try topology.Network.pack(a, nodes, roads, arcs), .turns = turns };
}

fn key(state: u32, arc: u32) u64 {
    return (@as(u64, state) << 32) | arc;
}
