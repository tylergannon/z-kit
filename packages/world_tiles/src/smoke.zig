//! Opt-in live check. The test target never imports this file.
const std = @import("std");
const store = @import("store.zig");
pub fn main(init: std.process.Init) !void {
    const path = try store.defaultCacheDir(init.gpa, init.environ_map);
    defer init.gpa.free(path);
    var s = try store.Store.init(init.gpa, init.io, .{ .cache_dir = path });
    defer s.deinit();
    const coord: @import("mercator.zig").TileCoord = .{ .z = 14, .x = 2608, .y = 5859 };
    var t = try s.load(coord, null);
    defer t.deinit();
    s.setOffline(true);
    var hit = try s.load(coord, null);
    defer hit.deinit();
    if (t.layer("transportation") == null or t.layers.len != hit.layers.len) return error.InvalidTile;
    std.debug.print("{d} layers, {d} bytes cached, offline reload succeeded\n", .{ t.layers.len, try s.diskUsageBytes() });
}
