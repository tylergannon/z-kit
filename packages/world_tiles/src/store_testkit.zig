//! This testkit owns fixtures shared by the Store suites.
//! Store owns synchronization for each replayed request.
const std = @import("std");
const testing = std.testing;
const Io = std.Io;
const Coord = @import("mercator.zig").TileCoord;
const Http = @import("http.zig");
const Cancel = Http.Cancel;
const regions = @import("regions.zig");
const Store = @import("store.zig").Store;

pub const tile_fixtures = @import("tile_fixtures");
pub const paris = Coord{ .z = 14, .x = 8296, .y = 5636 };
pub const neighbor = Coord{ .z = 14, .x = 8297, .y = 5636 };

pub const paris_spec = regions.Spec{
    .bounds = .{ .west = 2.2944, .east = 2.2946, .south = 48.8582, .north = 48.8584 },
    .min_zoom = 14,
    .max_zoom = 19,
};
pub const two_spec = regions.Spec{
    .bounds = .{ .west = 2.2944, .east = 2.313, .south = 48.8582, .north = 48.8584 },
    .min_zoom = 14,
    .max_zoom = 14,
};

pub fn testStore(tmp: *testing.TmpDir) !Store {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const len = try tmp.dir.realPath(testing.io, &buf);
    return Store.init(testing.allocator, testing.io, .{ .cache_dir = buf[0..len], .offline_only = true });
}

pub const Replay = struct {
    store: Store,
    metadata: std.atomic.Value(usize) = .init(0),
    requests: std.atomic.Value(usize) = .init(0),
    started: Io.Event = .unset,
    proceed: Io.Event = .unset,
    invalid_json: bool = false,
    neighbor: bool = false,

    pub fn init(tmp: *testing.TmpDir) !Replay {
        var s = try testStore(tmp);
        s.http.transport = transport;
        return .{ .store = s };
    }

    fn transport(h: *Http, url: []const u8) ![]u8 {
        const s: *Store = @alignCast(@fieldParentPtr("http", h));
        const r: *Replay = @alignCast(@fieldParentPtr("store", s));
        const base = Http.endpoint ++ "/20261220_080001_pt/";
        if (std.mem.eql(u8, url, Http.endpoint)) {
            _ = r.metadata.fetchAdd(1, .monotonic);
            if (r.invalid_json) return s.gpa.dupe(u8, "{}");
            return s.gpa.dupe(u8, "{\"tiles\":[\"" ++ base ++ "{z}/{x}/{y}.pbf\"],\"maxzoom\":14}");
        }
        _ = r.requests.fetchAdd(1, .monotonic);
        r.started.set(s.io);
        try r.proceed.wait(s.io);
        if (r.neighbor and std.mem.eql(u8, url, base ++ "14/8297/5636.pbf")) return s.gpa.dupe(u8, tile_fixtures.bytes("portland.pbf"));
        if (std.mem.eql(u8, url, base ++ "14/8296/5636.pbf")) return s.gpa.dupe(u8, tile_fixtures.bytes("paris.pbf"));
        return error.NotFound;
    }

    pub fn start(r: *Replay, cancel: Cancel) !void {
        var tile = try r.store.load(paris, cancel);
        defer tile.deinit();
        try testing.expect(tile.layer("park") != null);
    }

    pub fn waitStarted(r: *Replay) !void {
        try r.started.waitTimeout(r.store.io, .{ .duration = .{ .raw = .fromSeconds(3), .clock = .awake } });
    }
};
