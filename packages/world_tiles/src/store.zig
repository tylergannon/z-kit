//! Share one stable Store per cache directory. Use a thread-safe allocator
//! and concurrent Io. Join all worker jobs before deinit.
const std = @import("std");
const Io = std.Io;
const mvt = @import("mvt.zig");
const Coord = @import("mercator.zig").TileCoord;
const Cache = @import("cache.zig");
const Http = @import("http.zig");
const Cancel = Http.Cancel;
pub const user_agent = Http.user_agent;

pub const Options = struct {
    cache_dir: []const u8,
    max_bytes: u64 = 256 * 1024 * 1024,
    offline_only: bool = false,
    timeout_ms: u32 = 8000,
};

pub fn defaultCacheDir(gpa: std.mem.Allocator, env: *const std.process.Environ.Map) ![]u8 {
    if (env.get("XDG_CACHE_HOME")) |base| {
        if (std.fs.path.isAbsolute(base)) return std.fs.path.join(gpa, &.{ base, "z-kit-maps", "tiles" });
    }
    const home = env.get("HOME") orelse return error.NoHomeDirectory;
    if (!std.fs.path.isAbsolute(home)) return error.NoHomeDirectory;
    return std.fs.path.join(gpa, &.{ home, ".cache", "z-kit-maps", "tiles" });
}

pub const Store = struct {
    gpa: std.mem.Allocator,
    io: Io,
    cache: Cache,
    http: Http,
    mutex: Io.Mutex = .init,
    slots: [4]?Coord = @splat(null),
    changed: Io.Condition = .init,
    template: ?Http.Template = null,
    resolving: bool = false,

    pub fn init(gpa: std.mem.Allocator, io: Io, options: Options) !Store {
        return .{
            .gpa = gpa,
            .io = io,
            .cache = try Cache.init(gpa, io, options.cache_dir, options.max_bytes),
            .http = .{
                .client = .{ .allocator = gpa, .io = io },
                .timeout_ms = options.timeout_ms,
                .offline = .init(options.offline_only),
            },
        };
    }

    pub fn deinit(s: *Store) void {
        s.http.client.deinit();
        s.cache.deinit();
        s.* = undefined;
    }

    pub fn setOffline(s: *Store, offline: bool) void {
        s.http.setOffline(offline);
    }

    pub fn setMaxBytes(s: *Store, bytes: u64) !void {
        try s.mutex.lock(s.io);
        defer s.mutex.unlock(s.io);
        try s.cache.setCap(bytes);
    }

    /// Temporary PBF payload bytes only. Protected areas have their own budget.
    pub fn diskUsageBytes(s: *Store) !u64 {
        try s.mutex.lock(s.io);
        defer s.mutex.unlock(s.io);
        return s.cache.usage;
    }

    pub fn clearTemporaryCache(s: *Store) !void {
        try s.mutex.lock(s.io);
        defer s.mutex.unlock(s.io);
        try s.cache.clear();
    }

    pub fn protect(s: *Store, coord: Coord) !void {
        if (!coord.valid()) return error.InvalidCoord;
        try s.mutex.lock(s.io);
        defer s.mutex.unlock(s.io);
        try s.cache.protect(coord.source());
    }

    pub fn cached(s: *Store, coord: Coord) bool {
        if (!coord.valid()) return false;
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        return s.cache.contains(coord.source());
    }

    pub fn loadCached(s: *Store, coord: Coord) !mvt.Tile {
        if (!coord.valid()) return error.InvalidCoord;
        const c = coord.source();
        const data = blk: {
            try s.mutex.lock(s.io);
            defer s.mutex.unlock(s.io);
            break :blk try s.cache.read(c);
        };
        defer s.gpa.free(data);
        return mvt.decode(s.gpa, data) catch |err| {
            if (err == error.OutOfMemory) return err;
            try s.mutex.lock(s.io);
            defer s.mutex.unlock(s.io);
            try s.cache.remove(c);
            return error.Offline;
        };
    }

    fn wait(s: *Store) !void {
        s.changed.waitTimeout(s.io, &s.mutex, Http.tick) catch |err| if (err != error.Timeout) return err;
    }

    const Reservation = struct { slot: usize, generation: u64 };

    fn reserve(s: *Store, c: Coord, cancel: Cancel, epoch: u64) !?Reservation {
        try s.mutex.lock(s.io);
        defer s.mutex.unlock(s.io);
        while (true) {
            try s.http.check(cancel, epoch);
            if (s.cache.index.contains(c)) return null;
            var available: ?usize = null;
            for (s.slots, 0..) |slot, i| {
                if (slot) |other| {
                    if (std.meta.eql(c, other)) break;
                } else available = i;
            } else if (available) |i| {
                s.slots[i] = c;
                return .{ .slot = i, .generation = s.cache.generation };
            }
            try s.wait();
        }
    }

    fn release(s: *Store, slot: usize) void {
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        s.slots[slot] = null;
        s.changed.broadcast(s.io);
    }

    fn resolve(s: *Store, cancel: Cancel, epoch: u64, generation: u64) !Http.Template {
        try s.mutex.lock(s.io);
        defer s.mutex.unlock(s.io);
        while (s.resolving) {
            try s.http.check(cancel, epoch);
            try s.wait();
        }
        if (s.template) |t| return t;
        s.resolving = true;
        defer {
            s.resolving = false;
            s.changed.broadcast(s.io);
        }
        const fetched = blk: {
            s.mutex.unlock(s.io);
            defer s.mutex.lockUncancelable(s.io);
            break :blk s.fetchTemplate(cancel, epoch);
        };
        if (fetched) |t| {
            s.template = t;
            if (generation == s.cache.generation and s.cache.cap != 0) s.cache.atomicWrite("template", t.text()) catch {};
            return t;
        } else |err| {
            if (err == error.Offline or err == error.Canceled or err == error.OutOfMemory) return err;
            const saved = s.cache.temporary.readFileAlloc(s.io, "template", s.gpa, .limited(257)) catch return err;
            defer s.gpa.free(saved);
            s.template = Http.Template.parse(saved) catch return err;
            if (err == error.RateLimited or err == error.Unavailable or err == error.Timeout) return err;
            return s.template.?;
        }
    }

    fn fetchTemplate(s: *Store, cancel: Cancel, epoch: u64) !Http.Template {
        const json = try s.http.get(Http.endpoint, cancel, epoch);
        defer s.gpa.free(json);
        return Http.Template.fromJson(s.gpa, json);
    }

    /// Call from a worker. Canceled, Offline, Timeout, NotFound, RateLimited
    /// and Unavailable remain distinct. The caller owns the returned tile.
    pub fn load(s: *Store, coord: Coord, cancel: Cancel) !mvt.Tile {
        if (!coord.valid()) return error.InvalidCoord;
        const c = coord.source();
        const epoch = s.http.epoch.load(.acquire);
        if (cancel) |flag| if (flag.load(.acquire)) return error.Canceled;
        if (s.loadCached(c)) |tile| return tile else |err| if (err != error.Offline) return err;
        const r = try s.reserve(c, cancel, epoch) orelse return s.loadCached(c);
        defer s.release(r.slot);
        const template = try s.resolve(cancel, epoch, r.generation);
        var buf: [288]u8 = undefined;
        const data = try s.http.get(template.url(&buf, c), cancel, epoch);
        defer s.gpa.free(data);
        try s.http.check(cancel, epoch);
        var tile = try mvt.decode(s.gpa, data);
        errdefer tile.deinit();
        try s.mutex.lock(s.io);
        defer s.mutex.unlock(s.io);
        try s.http.check(cancel, epoch);
        if (r.generation == s.cache.generation) try s.cache.put(c, data);
        return tile;
    }
};

const testing = std.testing;
const world = Coord{ .z = 2, .x = 2, .y = 1 };
const tokyo = Coord{ .z = 14, .x = 14552, .y = 6451 };
const paris = Coord{ .z = 14, .x = 8296, .y = 5636 };
fn testStore(tmp: *testing.TmpDir) !Store {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const len = try tmp.dir.realPath(testing.io, &buf);
    return Store.init(testing.allocator, testing.io, .{ .cache_dir = buf[0..len], .offline_only = true });
}

test "offline cache, overzoom hit, protected region, clear" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var s = try testStore(&tmp);
    defer s.deinit();
    try testing.expectError(error.Offline, s.load(world, null));
    try s.cache.put(tokyo, @embedFile("tokyo.pbf"));
    try testing.expect(s.cached(tokyo));
    try s.protect(tokyo);
    try s.cache.put(world, @embedFile("world.pbf"));
    try testing.expectEqual(@embedFile("world.pbf").len, try s.diskUsageBytes());
    try s.setMaxBytes(1);
    try s.clearTemporaryCache();
    try testing.expectEqual(0, try s.diskUsageBytes());
    try testing.expect(!s.cached(world));
    var tile = try s.load(.{ .z = 15, .x = 29105, .y = 12902 }, null);
    defer tile.deinit();
    try testing.expectEqual(6364, tile.layer("poi").?.features.len);
}

test "exact LRU eviction, restart, a malformed cache hit and zero budget" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    {
        var s = try testStore(&tmp);
        defer s.deinit();
        try s.setMaxBytes(8);
        try s.cache.put(world, "1111");
        try s.cache.put(tokyo, "2222");
        const hit = try s.cache.read(world);
        defer s.gpa.free(hit);
        try s.cache.put(paris, "3333");
        try testing.expect(s.cached(world) and s.cached(paris) and !s.cached(tokyo));
        try testing.expectEqual(8, try s.diskUsageBytes());
        try s.cache.temporary.writeFile(s.io, .{ .sub_path = "0123456789abcdef", .data = "abandoned" });
    }
    var s = try testStore(&tmp);
    defer s.deinit();
    try testing.expectError(error.FileNotFound, s.cache.temporary.statFile(s.io, "0123456789abcdef", .{}));
    try testing.expectEqual(8, try s.diskUsageBytes());
    try testing.expectError(error.Offline, s.load(world, null));
    try testing.expectEqual(4, try s.diskUsageBytes());
    try s.setMaxBytes(0);
    try s.cache.put(world, "oversize");
    try testing.expectEqual(0, try s.diskUsageBytes());
}

const Replay = struct {
    store: Store,
    metadata: std.atomic.Value(usize) = .init(0),
    requests: std.atomic.Value(usize) = .init(0),
    started: Io.Event = .unset,
    proceed: Io.Event = .unset,
    invalid_json: bool = false,

    fn init(tmp: *testing.TmpDir) !Replay {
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
        if (std.mem.eql(u8, url, base ++ "14/8296/5636.pbf")) return s.gpa.dupe(u8, @embedFile("paris.pbf"));
        return error.NotFound;
    }

    fn start(r: *Replay, cancel: Cancel) !void {
        var tile = try r.store.load(paris, cancel);
        defer tile.deinit();
        try testing.expect(tile.layer("park") != null);
    }

    fn waitStarted(r: *Replay) !void {
        try r.started.waitTimeout(r.store.io, .{ .duration = .{ .raw = .fromSeconds(3), .clock = .awake } });
    }
};

test "no transport offline, one metadata and tile fetch for concurrent misses, fallback after restart" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    {
        var r = try Replay.init(&tmp);
        defer r.store.deinit();
        try testing.expectError(error.Offline, r.start(null));
        try testing.expectEqual(0, r.metadata.load(.monotonic));
        r.store.setOffline(false);
        var first = try testing.io.concurrent(Replay.start, .{ &r, null });
        defer first.cancel(testing.io) catch {};
        try r.waitStarted();
        var second = try testing.io.concurrent(Replay.start, .{ &r, null });
        defer second.cancel(testing.io) catch {};
        r.proceed.set(testing.io);
        try first.await(testing.io);
        try second.await(testing.io);
        try testing.expectEqual(1, r.requests.load(.monotonic));
        try testing.expectError(error.NotFound, r.store.load(world, null));
        try testing.expectEqual(1, r.metadata.load(.monotonic));
        try r.store.cache.remove(paris);
    }
    var r = try Replay.init(&tmp);
    defer r.store.deinit();
    r.invalid_json = true;
    r.proceed.set(testing.io);
    r.store.setOffline(false);
    try r.start(null);
    try testing.expectEqual(1, r.metadata.load(.monotonic));
    try testing.expectEqual(1, r.requests.load(.monotonic));
}

test "timeout joins a stalled transport and suppresses immediate retries" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var r = try Replay.init(&tmp);
    defer r.store.deinit();
    r.store.setOffline(false);
    r.store.http.timeout_ms = 100;
    try testing.expectError(error.Timeout, r.start(null));
    try testing.expectError(error.Unavailable, r.start(null));
    try testing.expectEqual(1, r.requests.load(.monotonic));
    try testing.expect(!r.store.cached(paris));
}

test "cancel, offline toggle, and clear during an in-flight tile request" {
    for (0..3) |scenario| {
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        var r = try Replay.init(&tmp);
        defer r.store.deinit();
        r.store.setOffline(false);
        var flag = std.atomic.Value(bool).init(true);
        try testing.expectError(error.Canceled, r.start(&flag));
        try testing.expectEqual(0, r.metadata.load(.monotonic));
        flag.store(false, .release);
        var job = try testing.io.concurrent(Replay.start, .{ &r, &flag });
        defer job.cancel(testing.io) catch {};
        try r.waitStarted();
        switch (scenario) {
            0 => {
                flag.store(true, .release);
                try testing.expectError(error.Canceled, job.await(testing.io));
            },
            1 => {
                r.store.setOffline(true);
                try testing.expectError(error.Offline, job.await(testing.io));
            },
            else => {
                try r.store.clearTemporaryCache();
                r.proceed.set(testing.io);
                try job.await(testing.io);
            },
        }
        try testing.expectEqual(0, try r.store.diskUsageBytes());
    }
}
