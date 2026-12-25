//! These tests cover changes to recovery from damage in protected tile storage.
//! Store owns the revision checks that coordinate repair with publication.
const std = @import("std");
const testing = std.testing;
const Cache = @import("cache.zig");
const regions = @import("regions.zig");
const kit = @import("store_testkit.zig");
const Replay = kit.Replay;
const neighbor = kit.neighbor;
const paris = kit.paris;
const paris_spec = kit.paris_spec;
const testStore = kit.testStore;
const tile_fixtures = kit.tile_fixtures;
const two_spec = kit.two_spec;

test "protected corruption survives an offline miss, then repairs atomically with no temporary budget" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    {
        var s = try testStore(&tmp);
        defer s.deinit();
        try s.cache.put(paris, "broken");
        try s.protect(paris);
        try testing.expectEqual(6, try s.protectedUsageBytes());
    }
    {
        var r = try Replay.init(&tmp);
        defer r.store.deinit();
        try r.store.setMaxBytes(0);
        try testing.expectError(error.Offline, r.start(null));
        try testing.expectEqual(0, r.metadata.load(.monotonic));
        try testing.expectEqual(6, try r.store.protectedUsageBytes());
        r.proceed.set(testing.io);
        r.store.setOffline(false);
        try r.start(null);
        try testing.expectEqual(1, r.requests.load(.monotonic));
        try testing.expectEqual(tile_fixtures.bytes("paris.pbf").len, try r.store.protectedUsageBytes());
        try testing.expectEqual(0, try r.store.diskUsageBytes());
        try r.store.clearTemporaryCache();
    }
    var r = try Replay.init(&tmp);
    defer r.store.deinit();
    try r.start(null);
    try testing.expectEqual(0, r.requests.load(.monotonic));
    const saved = try r.store.listProtected(testing.allocator);
    defer testing.allocator.free(saved);
    try testing.expectEqual(1, saved.len);
    try testing.expectEqual(tile_fixtures.bytes("paris.pbf").len, saved[0].bytes);
    try testing.expectEqual(saved[0].bytes, try r.store.protectedUsageBytes());
    try r.store.removeProtected(paris);
    try testing.expectEqual(0, try r.store.protectedUsageBytes());
}

test "late repair cannot resurrect a removed region or replace a newer protected copy" {
    for ([_]bool{ false, true }) |replace| {
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        var r = try Replay.init(&tmp);
        defer r.store.deinit();
        try r.store.cache.put(paris, "invalid");
        try r.store.protect(paris);
        r.store.setOffline(false);
        var job = try testing.io.concurrent(Replay.start, .{ &r, null });
        defer job.cancel(testing.io) catch {};
        try r.waitStarted();
        try r.store.removeProtected(paris);
        if (replace) {
            // A different payload makes stale overwrites observable.
            try r.store.cache.put(paris, tile_fixtures.bytes("tokyo.pbf"));
            try r.store.protect(paris);
        }
        r.proceed.set(testing.io);
        try job.await(testing.io);
        try testing.expectEqual(replace, r.store.cached(paris));
        if (replace) {
            var tile = try r.store.loadCached(paris);
            defer tile.deinit();
            try testing.expectEqual(6364, tile.layer("poi").?.features.len);
        } else {
            try testing.expectEqual(0, try r.store.protectedUsageBytes());
        }
    }
}

test "corrupted stage over restart never replaces a good map" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var id: u64 = undefined;
    {
        var r = try Replay.init(&tmp);
        defer r.store.deinit();
        const s = &r.store;
        id = try s.saveRegion("A", two_spec);
        try s.cache.put(paris, tile_fixtures.bytes("tokyo.pbf"));
        try s.cache.put(neighbor, tile_fixtures.bytes("tokyo.pbf"));
        _ = try s.downloadRegion(id, .{});
        try s.updateRegion(id);
        s.setOffline(false);
        r.proceed.set(testing.io);
        const p = try s.downloadRegion(id, .{ .max_tiles = 1 });
        var buf: [48]u8 = undefined;
        const damaged = try testing.allocator.alloc(u8, @intCast(p.bytes));
        defer testing.allocator.free(damaged);
        @memset(damaged, 0xff);
        try s.cache.protected.writeFile(s.io, .{ .sub_path = Cache.protectedName(&buf, paris, p.generation), .data = damaged });
    }
    var r = try Replay.init(&tmp);
    defer r.store.deinit();
    const s = &r.store;
    var prior = try s.loadCached(paris);
    defer prior.deinit();
    try testing.expectEqual(6364, prior.layer("poi").?.features.len);
    s.setOffline(false);
    r.neighbor = true;
    r.proceed.set(testing.io);
    const done = try s.downloadRegion(id, .{});
    try testing.expectEqual(2, r.requests.load(.monotonic));
    try testing.expect(done.complete() and s.regionCovers(id, paris));
    s.setOffline(true);
    var now = try s.loadCached(paris);
    defer now.deinit();
}

test "unresolved manifest references preserve the original tile for recovery" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var id: u64 = undefined;
    {
        var s = try testStore(&tmp);
        defer s.deinit();
        id = try s.saveRegion("Paris", paris_spec);
        try s.cache.put(paris, tile_fixtures.bytes("paris.pbf"));
        _ = try s.downloadRegion(id, .{});
    }
    const path = "protected/areas-v1.json";
    const manifest = try tmp.dir.readFileAlloc(testing.io, path, testing.allocator, .limited(64000));
    defer testing.allocator.free(manifest);
    const start = std.mem.find(u8, manifest, "\"published\":[") orelse return error.Format;
    const last = (std.mem.findScalarPos(u8, manifest, start, ']') orelse return error.Format) - 1;
    const old = manifest[last];
    manifest[last] = if (old == '9') '8' else old + 1;
    try tmp.dir.writeFile(testing.io, .{ .sub_path = path, .data = manifest });
    {
        var s = try testStore(&tmp);
        defer s.deinit();
        try testing.expect(!s.regionCovers(id, paris));
    }
    manifest[last] = old;
    try tmp.dir.writeFile(testing.io, .{ .sub_path = path, .data = manifest });
    var s = try testStore(&tmp);
    defer s.deinit();
    try testing.expect(s.regionCovers(id, paris));
    var tile = try s.loadCached(paris);
    defer tile.deinit();
}

test "known damage invalidates every sharing area until a validated repair, even after restart" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var a: u64 = undefined;
    var b: u64 = undefined;
    {
        var s = try testStore(&tmp);
        defer s.deinit();
        a = try s.saveRegion("A", paris_spec);
        b = try s.saveRegion("B", paris_spec);
        try s.cache.put(paris, tile_fixtures.bytes("paris.pbf"));
        _ = try s.downloadRegion(a, .{});
        _ = try s.downloadRegion(b, .{});
        var buf: [48]u8 = undefined;
        try s.cache.protected.writeFile(s.io, .{ .sub_path = Cache.protectedName(&buf, paris, a), .data = "bad" });
    }
    {
        var s = try testStore(&tmp);
        defer s.deinit();
        try testing.expectError(error.Offline, s.loadCached(paris));
        try testing.expect(!s.covers(paris.z, paris.x, paris.y));
        try testing.expect(!s.regionCovers(a, paris) and !s.regionCovers(b, paris));
        try testing.expectError(error.Offline, s.downloadRegion(a, .{}));
        const rows = try s.listRegions(testing.allocator);
        defer testing.allocator.free(rows);
        for (rows) |row| {
            try testing.expect(row.state == .failed);
            try testing.expect(!row.progress.complete() and row.progress.bytes == 0);
        }
    }
    {
        var r = try Replay.init(&tmp);
        defer r.store.deinit();
        const s = &r.store;
        try testing.expect(!s.regionCovers(a, paris) and !s.regionCovers(b, paris));
        s.setOffline(false);
        r.proceed.set(testing.io);
        try testing.expect((try s.downloadRegion(b, .{})).complete());
        try testing.expectEqual(1, r.requests.load(.monotonic));
        try testing.expect(s.regionCovers(a, paris) and s.regionCovers(b, paris));
    }
    var s = try testStore(&tmp);
    defer s.deinit();
    try testing.expect(s.regionCovers(a, paris) and s.regionCovers(b, paris));
    var tile = try s.loadCached(paris);
    defer tile.deinit();
}

test "shared refresh and repair cannot push an overlapping area over its byte limit" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var r = try Replay.init(&tmp);
    defer r.store.deinit();
    const s = &r.store;
    const a = try s.saveRegion("A", two_spec);
    const b = try s.saveRegion("B", paris_spec);
    const original = tile_fixtures.bytes("portland.pbf");
    try s.cache.put(paris, original);
    try s.cache.put(neighbor, original);
    _ = try s.downloadRegion(a, .{});
    _ = try s.downloadRegion(b, .{});
    // Model the remainder of a full area in the size index without writing
    // another 49 MB of fixtures. The replacement Paris PBF is larger.
    s.cache.publish(neighbor, regions.max_bytes - original.len, a);
    try testing.expectEqual(regions.max_bytes, try s.protectedUsageBytes());
    try s.updateRegion(b);
    r.proceed.set(testing.io);
    s.setOffline(false);
    try testing.expectError(error.RegionTooLarge, s.downloadRegion(b, .{}));
    try testing.expectEqual(regions.max_bytes, try s.protectedUsageBytes());
    const old = try s.cache.read(paris);
    defer testing.allocator.free(old);
    try testing.expectEqualSlices(u8, original, old);
    try s.cancelRegion(b);
    s.catalog.markDamaged(&s.cache, paris, s.cache.protectedRevision(paris).?);
    try testing.expectError(error.RegionTooLarge, s.downloadRegion(b, .{}));
    try testing.expectEqual(regions.max_bytes, try s.protectedUsageBytes());
    try testing.expect(!s.regionCovers(b, paris));
    try s.deleteRegion(a);
    try testing.expect((try s.downloadRegion(b, .{})).complete());
    try testing.expectEqual(tile_fixtures.bytes("paris.pbf").len, try s.protectedUsageBytes());
}

test "refused repair manifest keeps shared coverage failed and retryable across restart" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var a: u64 = undefined;
    var b: u64 = undefined;
    {
        var r = try Replay.init(&tmp);
        defer r.store.deinit();
        const s = &r.store;
        a = try s.saveRegion("A", paris_spec);
        b = try s.saveRegion("B", paris_spec);
        try s.cache.put(paris, tile_fixtures.bytes("tokyo.pbf"));
        _ = try s.downloadRegion(a, .{});
        _ = try s.downloadRegion(b, .{});
        var buf: [48]u8 = undefined;
        const dir = s.cache.protected;
        try dir.writeFile(s.io, .{ .sub_path = Cache.protectedName(&buf, paris, a), .data = "bad" });
        try testing.expectError(error.Offline, s.loadCached(paris));
        try testing.expect(!s.regionCovers(a, paris) and !s.regionCovers(b, paris));
        const name = "areas-v1.json";
        try dir.rename(name, dir, "untouched", testing.io);
        try dir.createDirPath(testing.io, name);
        s.setOffline(false);
        r.proceed.set(testing.io);
        var tile = try s.load(paris, null);
        defer tile.deinit();
        try testing.expect(tile.layer("park") != null);
        const visible = try s.listRegions(testing.allocator);
        defer testing.allocator.free(visible);
        try testing.expect(!s.regionCovers(a, paris) and !s.regionCovers(b, paris));
        for (visible) |area| try testing.expectEqual(regions.State.failed, area.state);
        try dir.deleteDir(testing.io, name);
        try dir.rename("untouched", dir, name, testing.io);
    }
    var r = try Replay.init(&tmp);
    defer r.store.deinit();
    const s = &r.store;
    const visible = try s.listRegions(testing.allocator);
    defer testing.allocator.free(visible);
    for (visible) |area| try testing.expectEqual(regions.State.failed, area.state);
    try testing.expectError(error.Offline, s.loadCached(paris));
    s.setOffline(false);
    r.proceed.set(testing.io);
    const p = try s.downloadRegion(b, .{ .max_tiles = 1 });
    try testing.expectEqual(1, r.requests.load(.monotonic));
    try testing.expect(p.complete() and s.regionCovers(a, paris) and s.regionCovers(b, paris));
}
