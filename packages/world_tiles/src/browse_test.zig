//! These tests cover changes to tile browsing through local reads or remote fetches.
//! Store owns the mutex protecting the shared fetch slots.
const std = @import("std");
const testing = std.testing;
const Coord = @import("mercator.zig").TileCoord;
const regions = @import("regions.zig");
const Http = @import("http.zig");
const store = @import("store.zig");
const Options = store.Options;
const Store = store.Store;
const kit = @import("store_testkit.zig");
const Replay = kit.Replay;
const neighbor = kit.neighbor;
const paris = kit.paris;
const paris_spec = kit.paris_spec;
const testStore = kit.testStore;
const tile_fixtures = kit.tile_fixtures;

const world = Coord{ .z = 2, .x = 2, .y = 1 };
const tokyo = Coord{ .z = 14, .x = 14552, .y = 6451 };

test "offline cache, overzoom hit, protected region, clear" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var s = try testStore(&tmp);
    defer s.deinit();
    try testing.expectError(error.Offline, s.load(world, null));
    try s.cache.put(tokyo, tile_fixtures.bytes("tokyo.pbf"));
    try testing.expect(s.cached(tokyo));
    try s.protect(tokyo);
    try s.cache.put(world, tile_fixtures.bytes("world.pbf"));
    try testing.expectEqual(tile_fixtures.bytes("world.pbf").len, try s.diskUsageBytes());
    try s.setMaxBytes(1);
    try s.clearTemporaryCache();
    try testing.expectEqual(0, try s.diskUsageBytes());
    try testing.expect(!s.cached(world));
    var tile = try s.load(.{ .z = 15, .x = 29105, .y = 12902 }, null);
    defer tile.deinit();
    try testing.expectEqual(6364, tile.layer("poi").?.features.len);
    const saved = try s.listProtected(testing.allocator);
    defer testing.allocator.free(saved);
    try testing.expectEqual(1, saved.len);
    try testing.expectEqual(tokyo, saved[0].coord);
    try testing.expectEqual(tile_fixtures.bytes("tokyo.pbf").len, saved[0].bytes);
    try s.removeProtected(tokyo);
    try testing.expectError(error.Offline, s.load(tokyo, null));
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

test "two Paris subscribers share one zero-budget fetch when the first pane closes" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var r = try Replay.init(&tmp);
    defer r.store.deinit();
    try r.store.setMaxBytes(0);
    r.store.setOffline(false);
    var flag = std.atomic.Value(bool).init(false);
    var first = try testing.io.concurrent(Replay.start, .{ &r, &flag });
    defer first.cancel(testing.io) catch {};
    try r.waitStarted();
    var second = try testing.io.concurrent(Replay.start, .{ &r, null });
    defer second.cancel(testing.io) catch {};
    // Synchronize on both subscribers joining the same job.
    for (0..1000) |_| {
        r.store.mutex.lockUncancelable(testing.io);
        var shared = false;
        for (&r.store.slots) |*slot| {
            if (slot.users == 2) shared = true;
        }
        r.store.mutex.unlock(testing.io);
        if (shared) break;
        try testing.io.sleep(.fromMilliseconds(1), .awake);
    } else return error.Timeout;
    flag.store(true, .release);
    try testing.expectError(error.Canceled, first.await(testing.io));
    r.proceed.set(testing.io);
    try second.await(testing.io);
    try testing.expectEqual(1, r.requests.load(.monotonic));
    try testing.expectEqual(0, try r.store.diskUsageBytes());
}

test "failed atomic cache replace still delivers a valid map" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var r = try Replay.init(&tmp);
    defer r.store.deinit();
    // A directory at the destination forces rename to fail on every platform.
    try r.store.cache.temporary.createDirPath(testing.io, "14-8296-5636.pbf");
    r.proceed.set(testing.io);
    r.store.setOffline(false);
    try r.start(null);
    try testing.expect(!r.store.cached(paris));
    try testing.expectEqual(0, try r.store.diskUsageBytes());
    var it = r.store.cache.temporary.iterate();
    while (try it.next(testing.io)) |file| {
        if (file.kind == .file) try testing.expectEqualStrings("template", file.name);
    }
}

test "offline name search reads protected POIs and streets only, with explicit ownership and cancellation" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var r = try Replay.init(&tmp);
    defer r.store.deinit();
    const s = &r.store;
    const m = @import("mercator.zig");
    const corner = m.unproject(.{ .x = 8296.0 / 16384.0, .y = 5636.0 / 16384.0 });
    const end = m.unproject(.{ .x = 8297.0 / 16384.0, .y = 5637.0 / 16384.0 });
    const spec = regions.Spec{ .bounds = .{ .west = corner.lon, .east = end.lon, .north = corner.lat, .south = end.lat }, .min_zoom = 14, .max_zoom = 14 };
    try s.cache.put(paris, tile_fixtures.bytes("paris.pbf"));
    const id = try s.saveRegion("Paris", spec);
    const gpa = testing.allocator;
    const none = try s.searchOffline(gpa, "Eiffel", .{});
    defer gpa.free(none);
    try testing.expectEqual(0, none.len);
    _ = try s.downloadRegion(id, .{});
    try s.clearTemporaryCache();
    const poi = try s.searchOffline(gpa, "eIFFel", .{ .region_id = id, .limit = 10 });
    defer gpa.free(poi);
    try testing.expect(poi.len > 0);
    try testing.expectEqual(.poi, poi[0].kind);
    const roads = try s.searchOffline(gpa, "avenue", .{ .limit = 100 });
    defer gpa.free(roads);
    for (roads) |hit| {
        if (hit.kind == .street) break;
    } else return error.MissingStreet;
    const flag = std.atomic.Value(bool).init(true);
    try testing.expectError(error.Canceled, s.searchOffline(gpa, "Paris", .{ .cancel = &flag }));
    try testing.expectEqual(0, r.metadata.load(.monotonic));
}

test "cache refuses a second owner before scanning or evicting and releases on close" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var id: u64 = undefined;
    {
        var a = try testStore(&tmp);
        defer a.deinit();
        id = try a.saveRegion("A", paris_spec);
        try a.cache.put(paris, tile_fixtures.bytes("paris.pbf"));
        _ = try a.downloadRegion(id, .{});
        try a.cache.put(neighbor, tile_fixtures.bytes("tokyo.pbf"));
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const len = try tmp.dir.realPath(testing.io, &buf);
        try testing.expectError(error.CacheInUse, Store.init(testing.allocator, testing.io, .{
            .cache_dir = buf[0..len],
            .max_bytes = 0,
            .offline_only = true,
        }));
        var tile = try a.loadCached(neighbor);
        defer tile.deinit();
    }
    var c = try testStore(&tmp);
    defer c.deinit();
    try testing.expect(c.regionCovers(id, paris));
    try testing.expect(c.cached(neighbor));
}

test "loopback store owns its URL and refuses production cache fallback" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const len = try tmp.dir.realPath(testing.io, &buf);
    var opts = Options{ .cache_dir = buf[0..len], .tilejson_url = Http.endpoint };
    try testing.expectError(error.InvalidTileJsonUrl, Store.init(testing.allocator, testing.io, opts));
    const local = "http://127.0.0.1:4567/planet";
    var url = local.*;
    opts.tilejson_url = &url;
    var s = try Store.init(testing.allocator, testing.io, opts);
    defer s.deinit();
    @memset(&url, 'x');
    const Stub = struct {
        fn serve(h: *Http, request: []const u8) ![]u8 {
            try testing.expectEqualStrings(local, request);
            return h.client.allocator.dupe(u8, "{\"tiles\":[\"http://localhost:4567/{z}/{x}/{y}.pbf\"]}");
        }
    };
    s.http.transport = Stub.serve;
    try s.cache.atomicWrite(s.cache.temporary, "template", Http.endpoint ++ "/v1/{z}/{x}/{y}.pbf");
    try testing.expectError(error.BadTemplate, s.load(paris, null));
}
