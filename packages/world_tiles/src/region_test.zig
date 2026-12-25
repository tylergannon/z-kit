//! These tests cover changes to the offline region download lifecycle.
//! Store owns region publication under its mutex.
const std = @import("std");
const testing = std.testing;
const Cache = @import("cache.zig");
const regions = @import("regions.zig");
const Store = @import("store.zig").Store;
const kit = @import("store_testkit.zig");
const Replay = kit.Replay;
const neighbor = kit.neighbor;
const paris = kit.paris;
const paris_spec = kit.paris_spec;
const testStore = kit.testStore;
const tile_fixtures = kit.tile_fixtures;
const two_spec = kit.two_spec;

test "overlapping regions share a validated download despite zero temporary cap, restart and deletion" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var b: u64 = undefined;
    {
        var r = try Replay.init(&tmp);
        defer r.store.deinit();
        const s = &r.store;
        try s.setMaxBytes(0);
        const a = try s.saveRegion("Paris", paris_spec);
        b = try s.saveRegion("Paris", paris_spec);
        try testing.expect(a != b);
        try s.renameRegion(b, "Champ de Mars");
        try testing.expectError(error.Offline, s.downloadRegion(a, .{}));
        try testing.expectEqual(0, r.metadata.load(.monotonic));
        s.setOffline(false);
        r.proceed.set(testing.io);
        const p = try s.downloadRegion(a, .{});
        try testing.expect(p.complete());
        try testing.expectEqual(1, p.done_tiles);
        try testing.expectEqual(tile_fixtures.bytes("paris.pbf").len, p.bytes);
        try testing.expect(s.covers(19, 8296 * 32 + 1, 5636 * 32 + 3));
        try testing.expect(!s.covers(14, 8297, 5636));
        try testing.expect(s.regionCovers(a, paris));
        try testing.expect(!s.regionCovers(b, paris));
        s.setOffline(true);
        const q = try s.downloadRegion(b, .{});
        try testing.expect(q.complete());
        try testing.expectEqual(1, r.requests.load(.monotonic));
        try testing.expectEqual(q.bytes, try s.protectedUsageBytes());
        try testing.expectError(error.TileInUse, s.removeProtected(paris));
        try s.deleteRegion(a);
        try s.clearTemporaryCache();
        try testing.expectEqual(0, try s.diskUsageBytes());
    }
    {
        var s = try testStore(&tmp);
        defer s.deinit();
        const list = try s.listRegions(testing.allocator);
        defer testing.allocator.free(list);
        try testing.expectEqual(1, list.len);
        try testing.expectEqualStrings("Champ de Mars", list[0].name());
        try testing.expectEqual(regions.State.ready, list[0].state);
        try testing.expect(list[0].updated_at > 0);
        try testing.expect(s.regionCovers(b, paris));
        var tile = try s.load(paris, null);
        defer tile.deinit();
        try testing.expect(tile.layer("park") != null);
        try s.deleteRegion(b);
        try testing.expect(!s.covers(14, 8296, 5636));
        try testing.expectEqual(0, try s.protectedUsageBytes());
    }
    var s = try testStore(&tmp);
    defer s.deinit();
    try testing.expectError(error.Offline, s.load(paris, null));
}

test "stale queued work and cancelled refresh leave the original generation readable" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var r = try Replay.init(&tmp);
    defer r.store.deinit();
    const s = &r.store;
    const id = try s.saveRegion("Tour", paris_spec);
    try s.cache.put(paris, tile_fixtures.bytes("tokyo.pbf"));
    const p = try s.downloadRegion(id, .{});
    try s.updateRegion(id);
    try testing.expectError(error.StaleGeneration, s.downloadRegion(id, .{ .expected_generation = p.generation }));
    try testing.expectError(error.Offline, s.downloadRegion(id, .{}));
    try s.cancelRegion(id);
    try testing.expect(s.regionCovers(id, paris));
    try s.updateRegion(id);
    s.setOffline(false);
    r.proceed.set(testing.io);
    const fresh = try s.downloadRegion(id, .{});
    try testing.expect(fresh.generation != p.generation);
    try testing.expectEqual(tile_fixtures.bytes("paris.pbf").len, fresh.bytes);
    var tile = try s.loadCached(paris);
    defer tile.deinit();
    try testing.expect(tile.layer("park") != null);
    try s.deleteRegion(id);
    const other = try s.saveRegion("Tour", paris_spec);
    try testing.expect(id != other);
    try testing.expectError(error.RegionNotFound, s.downloadRegion(id, .{}));
    try s.cancelRegion(other);
}

test "progress callback can pause and reenter, restart resumes exactly the missing tile" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var id: u64 = undefined;
    const Hook = struct {
        store: *Store,
        count: u32 = 0,
        fn observe(ctx: ?*anyopaque, p: regions.Progress) void {
            const h: *@This() = @ptrCast(@alignCast(ctx.?));
            h.count = p.done_tiles;
            h.store.pauseRegion(p.id);
        }
    };
    {
        var r = try Replay.init(&tmp);
        defer r.store.deinit();
        try testing.expectEqual(2, (try regions.estimate(two_spec)).total_tiles);
        id = try r.store.saveRegion("Paris", two_spec);
        var hook = Hook{ .store = &r.store };
        r.store.setOffline(false);
        r.proceed.set(testing.io);
        try testing.expectError(error.Canceled, r.store.downloadRegion(id, .{ .progress = Hook.observe, .context = &hook }));
        try testing.expectEqual(1, hook.count);
        try testing.expect(r.store.regionCovers(id, paris));
        try testing.expect(!r.store.regionCovers(id, neighbor));
    }
    var r = try Replay.init(&tmp);
    defer r.store.deinit();
    const list = try r.store.listRegions(testing.allocator);
    defer testing.allocator.free(list);
    try testing.expectEqual(regions.State.paused, list[0].state);
    try testing.expectEqual(1, list[0].progress.done_tiles);
    r.store.setOffline(false);
    r.neighbor = true;
    r.proceed.set(testing.io);
    const complete = try r.store.downloadRegion(id, .{ .max_tiles = 1, .expected_generation = list[0].progress.generation });
    try testing.expect(complete.complete());
    try testing.expectEqual(1, r.requests.load(.monotonic));
}

test "failed update retains old files across restart and publishes both replacements together" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var id: u64 = undefined;
    var overlap: u64 = undefined;
    {
        var r = try Replay.init(&tmp);
        defer r.store.deinit();
        const s = &r.store;
        id = try s.saveRegion("Both", two_spec);
        overlap = try s.saveRegion("Shared", paris_spec);
        try s.cache.put(paris, tile_fixtures.bytes("tokyo.pbf"));
        try s.cache.put(neighbor, tile_fixtures.bytes("tokyo.pbf"));
        const first = try s.downloadRegion(id, .{});
        _ = try s.downloadRegion(overlap, .{});
        try s.updateRegion(id);
        s.setOffline(false);
        r.proceed.set(testing.io);
        try testing.expectError(error.NotFound, s.downloadRegion(id, .{}));
        const list = try s.listRegions(testing.allocator);
        defer testing.allocator.free(list);
        try testing.expect(list[0].updating and list[0].state == .failed);
        try testing.expectEqual(1, list[0].progress.failed_tiles);
        try testing.expectEqual(1, list[0].progress.done_tiles);
        try testing.expectEqual(first.bytes + tile_fixtures.bytes("paris.pbf").len, try s.protectedUsageBytes());
        try s.clearTemporaryCache();
    }
    {
        var r = try Replay.init(&tmp);
        defer r.store.deinit();
        const s = &r.store;
        var old = try s.load(paris, null);
        defer old.deinit();
        try testing.expectEqual(6364, old.layer("poi").?.features.len);
        try testing.expect(s.regionCovers(id, paris) and s.regionCovers(id, neighbor));
        r.neighbor = true;
        r.proceed.set(testing.io);
        s.setOffline(false);
        const final = try s.downloadRegion(id, .{});
        try testing.expectEqual(1, r.requests.load(.monotonic));
        try testing.expect(final.complete() and final.failed_tiles == 0);
        try testing.expectEqual(tile_fixtures.bytes("paris.pbf").len + tile_fixtures.bytes("portland.pbf").len, try s.protectedUsageBytes());
        try s.deleteRegion(id);
    }
    var s = try testStore(&tmp);
    defer s.deinit();
    try testing.expect(s.regionCovers(overlap, paris));
    var tile = try s.load(paris, null);
    defer tile.deinit();
    try testing.expect(tile.layer("park") != null);
    try testing.expect(!s.cached(neighbor));
}

test "cancel and delete during held replies never resurrect an old area" {
    for (0..3) |scenario| {
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        var r = try Replay.init(&tmp);
        defer r.store.deinit();
        const s = &r.store;
        s.setOffline(false);
        const a = try s.saveRegion("A", paris_spec);
        const b = try s.saveRegion("B", paris_spec);
        var flag = std.atomic.Value(bool).init(false);
        var first = try testing.io.concurrent(Store.downloadRegion, .{ s, a, .{ .cancel = &flag } });
        defer _ = first.cancel(testing.io) catch null;
        try r.waitStarted();
        var second = try testing.io.concurrent(Store.downloadRegion, .{ s, b, .{} });
        defer _ = second.cancel(testing.io) catch null;
        try s.clearTemporaryCache();
        switch (scenario) {
            0 => try s.deleteRegion(a),
            1 => s.pauseRegion(a),
            else => flag.store(true, .release),
        }
        try testing.expectError(error.Canceled, first.await(testing.io));
        r.proceed.set(testing.io);
        try testing.expect((try second.await(testing.io)).complete());
        try testing.expect(!s.regionCovers(a, paris) and s.regionCovers(b, paris));
        if (scenario != 0) try s.cancelRegion(a);
        try testing.expect(s.regionCovers(b, paris));
    }
}

test "oversize plans, invalid names and failed storage cannot report a saved tile" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var r = try Replay.init(&tmp);
    defer r.store.deinit();
    const s = &r.store;
    var big = regions.Spec{ .bounds = .{ .west = -180, .east = 180, .north = 90, .south = -90 }, .min_zoom = 2, .max_zoom = 5 };
    try testing.expectError(error.RegionTooLarge, s.saveRegion("large", big));
    big.max_zoom = 14;
    try testing.expectError(error.TooManyTiles, s.saveRegion("large", big));
    try testing.expectError(error.InvalidName, s.saveRegion("  ", paris_spec));
    try testing.expectEqual(0, r.metadata.load(.monotonic));
    const id = try s.saveRegion("A", paris_spec);
    var buf: [48]u8 = undefined;
    try s.cache.protected.createDirPath(s.io, Cache.protectedName(&buf, paris, id));
    s.setOffline(false);
    r.proceed.set(testing.io);
    if (s.downloadRegion(id, .{})) |_| return error.ExpectedSaveFailure else |_| {}
    const list = try s.listRegions(testing.allocator);
    defer testing.allocator.free(list);
    try testing.expectEqual(0, list[0].progress.done_tiles);
    try testing.expectEqual(1, list[0].progress.failed_tiles);
    try testing.expect(!s.covers(14, 8296, 5636));
}

test "publishing a shared refresh invalidates older staged copies before resume" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var r = try Replay.init(&tmp);
    defer r.store.deinit();
    const s = &r.store;
    r.neighbor = true;
    r.proceed.set(testing.io);
    s.setOffline(false);
    const a = try s.saveRegion("Paris", two_spec);
    const b = try s.saveRegion("Tour", paris_spec);
    const original = try s.downloadRegion(a, .{});
    _ = try s.downloadRegion(b, .{});
    try s.updateRegion(a);
    const partial = try s.downloadRegion(a, .{ .max_tiles = 1 });
    try testing.expectEqual(1, partial.done_tiles);
    try testing.expectEqual(original.bytes + partial.bytes, try s.protectedUsageBytes());
    try s.updateRegion(b);
    _ = try s.downloadRegion(b, .{});
    try testing.expectEqual(original.bytes, try s.protectedUsageBytes());
    const list = try s.listRegions(testing.allocator);
    defer testing.allocator.free(list);
    try testing.expect(list[0].updating and list[0].progress.done_tiles == 0);
    try testing.expect(s.regionCovers(a, paris));
    const before = r.requests.load(.monotonic);
    try testing.expect((try s.downloadRegion(a, .{})).complete());
    try testing.expectEqual(before + 2, r.requests.load(.monotonic));
    try testing.expectEqual(original.bytes, try s.protectedUsageBytes());
}
