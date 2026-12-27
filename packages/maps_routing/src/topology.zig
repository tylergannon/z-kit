const std = @import("std");
const types = @import("types.zig");
const Point = types.Point;
const Road = types.Road;
const Mode = types.Mode;
const Allocator = std.mem.Allocator;

pub const NodeId = u32;
pub const Node = struct {
    point: Point,
    outgoing: []const Edge = &.{},
    incoming_modes: u8 = 0,
    outgoing_modes: u8 = 0,
};

pub const Edge = struct {
    to: NodeId,
    road: u32,
    length: f64,
    modes: u8,
    id: u32 = 0,
};

pub const Arc = struct { from: NodeId, edge: Edge };

pub const Network = struct {
    nodes: []const Node,
    roads: []const Road,
    spatial: []const NodeId,

    pub fn build(gpa: Allocator, a: Allocator, roads: []const Road) !Network {
        if (roads.len > std.math.maxInt(u32)) return error.NetworkTooLarge;
        var scratch: std.heap.ArenaAllocator = .init(gpa);
        defer scratch.deinit();
        const tmp = scratch.allocator();
        const stored_roads = try a.alloc(Road, roads.len);
        var builder: Builder = .{ .a = tmp };
        for (roads, stored_roads, 0..) |road, *stored, i| {
            stored.* = road;
            stored.points = &.{};
            if (road.class == .tram or road.class == .rail) {
                stored.name = "";
                continue;
            }
            if (road.speed_limit_kmh) |limit| {
                if (!std.math.isFinite(limit) or limit <= 0) return error.InvalidSpeedLimit;
            }
            stored.name = try a.dupe(u8, road.name);
            for (road.points) |point| if (!point.valid()) return error.InvalidCoordinate;
            if (road.points.len < 2) continue;
            const first_segment = builder.segments.items.len;
            var from = try builder.vertex(road.points[0]);
            for (road.points[1..]) |point| {
                if (point.distanceSquared(builder.vertices.items[from].point) == 0) continue;
                const to = try builder.vertex(point);
                try builder.segments.append(tmp, .{
                    .from = from,
                    .to = to,
                    .road = @intCast(i),
                    .start = builder.segments.items.len == first_segment,
                    .end = false,
                    .min_x = @min(builder.vertices.items[from].point.x, point.x),
                });
                from = to;
            }
            if (first_segment < builder.segments.items.len) {
                builder.segments.items[builder.segments.items.len - 1].end = true;
            }
        }

        try builder.split(stored_roads);
        return builder.finish(a, stored_roads);
    }

    pub fn pack(a: Allocator, nodes: []Node, roads: []const Road, arcs: []const Arc) !Network {
        const offsets = try a.alloc(usize, nodes.len);
        defer a.free(offsets);
        @memset(offsets, 0);
        for (arcs) |arc| offsets[arc.from] += 1;
        const edges = try a.alloc(Edge, arcs.len);
        var start: usize = 0;
        for (nodes, offsets) |*node, *offset| {
            const count = offset.*;
            node.outgoing = edges[start..][0..count];
            offset.* = start;
            start += count;
        }
        for (arcs) |arc| {
            edges[offsets[arc.from]] = arc.edge;
            offsets[arc.from] += 1;
            nodes[arc.from].outgoing_modes |= arc.edge.modes;
            nodes[arc.edge.to].incoming_modes |= arc.edge.modes;
        }
        const spatial = try a.alloc(NodeId, nodes.len);
        for (spatial, 0..) |*id, i| id.* = @intCast(i);
        arrange(nodes, spatial, 0);
        return .{ .nodes = nodes, .roads = roads, .spatial = spatial };
    }

    pub fn nearest(network: Network, point: Point, mode: Mode) ?NodeId {
        if (!point.valid()) return null;
        var best: Nearest = .{};
        network.visit(network.spatial, point, types.modeBit(mode), 0, &best);
        return best.node;
    }

    const Nearest = struct { node: ?NodeId = null, squared: f64 = std.math.inf(f64) };

    fn visit(network: Network, ids: []const NodeId, point: Point, mask: u8, axis: u1, best: *Nearest) void {
        if (ids.len == 0) return;
        const mid = ids.len / 2;
        const id = ids[mid];
        const node = network.nodes[id];
        if ((node.outgoing_modes | node.incoming_modes) & mask != 0) {
            const squared = point.distanceSquared(node.point);
            if (squared < best.squared or (squared == best.squared and id < best.node.?)) {
                best.* = .{ .node = id, .squared = squared };
            }
        }
        const delta = coord(point, axis) - coord(node.point, axis);
        const left = ids[0..mid];
        const right = ids[mid + 1 ..];
        const near, const far = if (delta < 0) .{ left, right } else .{ right, left };
        network.visit(near, point, mask, axis ^ 1, best);
        if (delta * delta <= best.squared) network.visit(far, point, mask, axis ^ 1, best);
    }
};

const snap_m = 0.45;
const Segment = struct {
    from: NodeId,
    to: NodeId,
    road: u32,
    start: bool,
    end: bool,
    min_x: f64,

    fn lessThan(_: void, a: Segment, b: Segment) bool {
        if (a.min_x != b.min_x) return a.min_x < b.min_x;
        return a.from < b.from;
    }
};

const Cut = struct {
    segment: usize,
    t: f64,
    node: NodeId,

    fn lessThan(_: void, a: Cut, b: Cut) bool {
        if (a.segment != b.segment) return a.segment < b.segment;
        if (a.t != b.t) return a.t < b.t;
        return a.node < b.node;
    }
};

const Builder = struct {
    a: Allocator,
    vertices: std.ArrayList(struct { point: Point, parent: NodeId }) = .empty,
    segments: std.ArrayList(Segment) = .empty,
    cuts: std.ArrayList(Cut) = .empty,

    fn vertex(b: *Builder, point: Point) !NodeId {
        if (b.vertices.items.len == std.math.maxInt(NodeId)) return error.NetworkTooLarge;
        const id: NodeId = @intCast(b.vertices.items.len);
        try b.vertices.append(b.a, .{ .point = point, .parent = id });
        return id;
    }

    fn split(b: *Builder, roads: []const Road) !void {
        std.mem.sortUnstable(Segment, b.segments.items, {}, Segment.lessThan);
        for (b.segments.items, 0..) |seg, i| {
            try b.cuts.append(b.a, .{ .segment = i, .t = 0, .node = seg.from });
            try b.cuts.append(b.a, .{ .segment = i, .t = 1, .node = seg.to });
            const a0 = b.vertices.items[seg.from].point;
            const a1 = b.vertices.items[seg.to].point;
            const max_x = @max(a0.x, a1.x);
            const min_y = @min(a0.y, a1.y);
            const max_y = @max(a0.y, a1.y);
            for (b.segments.items[i + 1 ..], i + 1..) |other, j| {
                if (other.min_x > max_x + snap_m) break;
                if (seg.from == other.to or seg.to == other.from) continue;
                const b0 = b.vertices.items[other.from].point;
                const b1 = b.vertices.items[other.to].point;
                if (@min(b0.y, b1.y) > max_y + snap_m or @max(b0.y, b1.y) < min_y - snap_m) continue;

                const layer_a = roads[seg.road].layer;
                const layer_b = roads[other.road].layer;
                const same = layer_a == layer_b;
                if (same or layer_a != .surface) {
                    if (same or seg.start) try b.touch(seg.from, a0, j, b0, b1);
                    if (same or seg.end) try b.touch(seg.to, a1, j, b0, b1);
                }
                if (same or layer_b != .surface) {
                    if (same or other.start) try b.touch(other.from, b0, i, a0, a1);
                    if (same or other.end) try b.touch(other.to, b1, i, a0, a1);
                }
                // A surface crossing may have lost both junction vertices to simplification.
                // Require an actual endpoint contact for elevated or underground geometry.
                if (same and layer_a == .surface) try b.cross(i, a0, a1, j, b0, b1);
            }
        }

        std.mem.sortUnstable(Cut, b.cuts.items, {}, Cut.lessThan);
        if (b.cuts.items.len == 0) return;
        for (b.cuts.items[0 .. b.cuts.items.len - 1], b.cuts.items[1..]) |left, right| {
            if (left.segment == right.segment and @abs(left.t - right.t) <= 1e-10) {
                const a = b.root(left.node);
                const c = b.root(right.node);
                // Prefer an original vertex over a computed intersection.
                b.vertices.items[@max(a, c)].parent = @min(a, c);
            }
        }
    }

    fn touch(b: *Builder, id: NodeId, point: Point, segment: usize, start: Point, end: Point) !void {
        const dx = end.x - start.x;
        const dy = end.y - start.y;
        const t = std.math.clamp(((point.x - start.x) * dx + (point.y - start.y) * dy) / (dx * dx + dy * dy), 0, 1);
        if (point.distanceSquared(start.interpolate(end, t)) > snap_m * snap_m) return;
        try b.cuts.append(b.a, .{ .segment = segment, .t = snap(t, start, end), .node = id });
    }

    fn cross(b: *Builder, i: usize, a0: Point, a1: Point, j: usize, b0: Point, b1: Point) !void {
        const ax = a1.x - a0.x;
        const ay = a1.y - a0.y;
        const bx = b1.x - b0.x;
        const by = b1.y - b0.y;
        const det = ax * by - ay * bx;
        if (det == 0) return;
        const dx = b0.x - a0.x;
        const dy = b0.y - a0.y;
        const t = (dx * by - dy * bx) / det;
        const u = (dx * ay - dy * ax) / det;
        if (t <= 0 or t >= 1 or u <= 0 or u >= 1) return;
        const st = snap(t, a0, a1);
        const su = snap(u, b0, b1);
        // touch() already joined endpoints near this intersection.
        if (st == 0 or st == 1 or su == 0 or su == 1) return;
        const id = try b.vertex(a0.interpolate(a1, t));
        try b.cuts.append(b.a, .{ .segment = i, .t = t, .node = id });
        try b.cuts.append(b.a, .{ .segment = j, .t = u, .node = id });
    }

    fn root(b: *Builder, node: NodeId) NodeId {
        var id = node;
        while (b.vertices.items[id].parent != id) {
            const parent = b.vertices.items[id].parent;
            b.vertices.items[id].parent = b.vertices.items[parent].parent;
            id = b.vertices.items[id].parent;
        }
        return id;
    }

    fn finish(b: *Builder, a: Allocator, roads: []const Road) !Network {
        const unset = std.math.maxInt(NodeId);
        const ids = try b.a.alloc(NodeId, b.vertices.items.len);
        @memset(ids, unset);
        var work_nodes: std.ArrayList(Node) = .empty;
        var arcs: std.ArrayList(Arc) = .empty;

        var prev_segment: ?usize = null;
        var from: NodeId = undefined;
        for (b.cuts.items) |cut| {
            const representative = b.root(cut.node);
            if (ids[representative] == unset) {
                ids[representative] = @intCast(work_nodes.items.len);
                try work_nodes.append(b.a, .{ .point = b.vertices.items[representative].point });
            }
            const to = ids[representative];
            defer {
                from = to;
                prev_segment = cut.segment;
            }
            if (prev_segment != cut.segment or from == to) continue;
            const road_id = b.segments.items[cut.segment].road;
            const road = roads[road_id];
            const length = work_nodes.items[from].point.distance(work_nodes.items[to].point);
            if (length <= 0) continue;
            var forward: u8 = 0;
            var backward: u8 = 0;
            for ([_]Mode{ .walking, .cycling, .driving }) |mode| {
                if (types.speedKmh(road.class, mode) == 0) continue;
                if (mode == .walking or road.direction != .backward) forward |= types.modeBit(mode);
                if (mode == .walking or road.direction != .forward) backward |= types.modeBit(mode);
            }
            if (forward != 0) {
                try arcs.append(b.a, .{ .from = from, .edge = .{ .to = to, .road = road_id, .length = length, .modes = forward } });
            }
            if (backward != 0) {
                try arcs.append(b.a, .{ .from = to, .edge = .{ .to = from, .road = road_id, .length = length, .modes = backward } });
            }
        }

        return Network.pack(a, try a.dupe(Node, work_nodes.items), roads, arcs.items);
    }
};

fn snap(t: f64, a: Point, b: Point) f64 {
    const along = @min(t, 1 - t) * a.distance(b);
    if (along > snap_m) return t;
    return if (t <= 0.5) 0 else 1;
}

fn coord(point: Point, axis: u1) f64 {
    return if (axis == 0) point.x else point.y;
}

const SortAxis = struct {
    nodes: []const Node,
    axis: u1,

    fn lessThan(ctx: SortAxis, a: NodeId, b: NodeId) bool {
        const ca = coord(ctx.nodes[a].point, ctx.axis);
        const cb = coord(ctx.nodes[b].point, ctx.axis);
        if (ca != cb) return ca < cb;
        return a < b;
    }
};

fn arrange(nodes: []const Node, ids: []NodeId, axis: u1) void {
    if (ids.len < 2) return;
    std.mem.sortUnstable(NodeId, ids, SortAxis{ .nodes = nodes, .axis = axis }, SortAxis.lessThan);
    const mid = ids.len / 2;
    arrange(nodes, ids[0..mid], axis ^ 1);
    arrange(nodes, ids[mid + 1 ..], axis ^ 1);
}
