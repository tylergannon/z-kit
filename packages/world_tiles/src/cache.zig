//! Single-owner disk cache. Store serializes access, including atomic commits.
//! The LRU index lives only in memory and is reconstructed from mtimes.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Coord = @import("mercator.zig").TileCoord;
const mvt = @import("mvt.zig");
const Cache = @This();

const Entry = struct {
    coord: Coord,
    size: u64,
    mtime: i96,
    node: std.DoublyLinkedList.Node = .{},

    fn older(_: void, a: *Entry, b: *Entry) bool {
        return a.mtime < b.mtime;
    }
};

gpa: Allocator,
io: Io,
owner: Io.File,
temporary: Io.Dir,
protected: Io.Dir,
index: std.AutoHashMapUnmanaged(Coord, *Entry) = .empty,
offline: std.AutoHashMapUnmanaged(Coord, OfflineEntry) = .empty,
offline_bytes: u64 = 0,
revision: u64 = 0,
lru: std.DoublyLinkedList = .{},
usage: u64 = 0,
cap: u64,
generation: u64 = 0,

pub fn init(gpa: Allocator, io: Io, path: []const u8, cap: u64) !Cache {
    const root = try Io.Dir.cwd().createDirPathOpen(io, path, .{});
    defer root.close(io);
    // Even startup mutates the directory (LRU eviction and orphan cleanup).
    // Keep a stable lock file across restarts. Unlinking it could allow two
    // owners to lock distinct inodes under the same path.
    var cache: Cache = blk: {
        const owner = root.createFile(io, "owner.lock", .{
            .truncate = false,
            .lock = .exclusive,
            .lock_nonblocking = true,
        }) catch |err| switch (err) {
            error.WouldBlock => return error.CacheInUse,
            else => return err,
        };
        errdefer owner.close(io);
        const temporary = try root.createDirPathOpen(io, "temporary", .{ .open_options = .{ .iterate = true, .follow_symlinks = false } });
        errdefer temporary.close(io);
        const protected = try root.createDirPathOpen(io, "protected", .{ .open_options = .{ .iterate = true, .follow_symlinks = false } });
        break :blk .{ .gpa = gpa, .io = io, .owner = owner, .temporary = temporary, .protected = protected, .cap = cap };
    };
    errdefer cache.deinit();
    try cache.scan(cache.temporary, false);
    try cache.scan(cache.protected, true);
    return cache;
}

pub fn deinit(c: *Cache) void {
    var it = c.index.valueIterator();
    while (it.next()) |e| c.gpa.destroy(e.*);
    c.index.deinit(c.gpa);
    c.offline.deinit(c.gpa);
    c.temporary.close(c.io);
    c.protected.close(c.io);
    c.owner.close(c.io);
    c.* = undefined;
}

fn filename(buf: *[48]u8, coord: Coord) []const u8 {
    return std.fmt.bufPrint(buf, "{d}-{d}-{d}.pbf", .{ coord.z, coord.x, coord.y }) catch unreachable;
}

pub fn parseFilename(name: []const u8) ?Coord {
    if (!std.mem.endsWith(u8, name, ".pbf")) return null;
    var it = std.mem.splitScalar(u8, name[0 .. name.len - 4], '-');
    const coord = Coord{
        .z = std.fmt.parseInt(u8, it.next() orelse return null, 10) catch return null,
        .x = std.fmt.parseInt(u32, it.next() orelse return null, 10) catch return null,
        .y = std.fmt.parseInt(u32, it.next() orelse return null, 10) catch return null,
    };
    var buf: [48]u8 = undefined;
    if (coord.z > 14 or !coord.valid() or !std.mem.eql(u8, name, filename(&buf, coord))) return null;
    return coord;
}

fn scan(c: *Cache, dir: Io.Dir, protected: bool) !void {
    var sorted: std.ArrayList(*Entry) = .empty;
    defer sorted.deinit(c.gpa);
    var it = dir.iterate();
    while (try it.next(c.io)) |file| {
        if (file.kind != .file) continue;
        // std.Io.File.Atomic uses 16 hex digits for staging files.
        if (file.name.len == 16 and std.mem.findNone(u8, file.name, "0123456789abcdef") == null) {
            try dir.deleteFile(c.io, file.name);
            continue;
        }
        const coord = parseFilename(file.name) orelse continue;
        const stat = try dir.statFile(c.io, file.name, .{ .follow_symlinks = false });
        if (protected) {
            // Even malformed files retain their offline membership.
            try c.offline.ensureUnusedCapacity(c.gpa, 1);
            c.recordProtected(coord, stat.size);
            continue;
        }
        if (stat.size == 0 or stat.size > mvt.max_bytes or stat.size > c.cap) {
            try dir.deleteFile(c.io, file.name);
            continue;
        }
        const entry = try c.add(coord, stat.size, stat.mtime.nanoseconds);
        try sorted.append(c.gpa, entry);
    }
    if (protected) return;
    std.mem.sortUnstable(*Entry, sorted.items, {}, Entry.older);
    for (sorted.items) |e| c.lru.append(&e.node);
    try c.trim(c.cap, max_entries);
}

fn add(c: *Cache, coord: Coord, size: u64, mtime: i96) !*Entry {
    const e = try c.gpa.create(Entry);
    errdefer c.gpa.destroy(e);
    e.* = .{ .coord = coord, .size = size, .mtime = mtime };
    try c.index.putNoClobber(c.gpa, coord, e);
    c.usage += size;
    return e;
}

fn forget(c: *Cache, e: *Entry) void {
    c.usage -= e.size;
    c.lru.remove(&e.node);
    _ = c.index.remove(e.coord);
    c.gpa.destroy(e);
}

fn removeFile(dir: Io.Dir, io: Io, name: []const u8) !void {
    dir.deleteFile(io, name) catch |err| if (err != error.FileNotFound) return err;
}

pub fn remove(c: *Cache, coord: Coord) !void {
    const e = c.index.get(coord) orelse return;
    var buf: [48]u8 = undefined;
    try removeFile(c.temporary, c.io, filename(&buf, coord));
    c.forget(e);
}

const max_entries = 65536; // also bound the index for empty ocean tiles
fn trim(c: *Cache, limit: u64, entries: usize) !void {
    while (c.usage > limit or c.index.count() > entries) {
        const oldest: *Entry = @alignCast(@fieldParentPtr("node", c.lru.first.?));
        try c.remove(oldest.coord);
    }
}

pub fn setCap(c: *Cache, bytes: u64) !void {
    try c.trim(bytes, if (bytes == 0) 0 else max_entries);
    c.cap = bytes;
}

pub fn clear(c: *Cache) !void {
    c.generation +%= 1;
    try c.trim(0, 0);
    try removeFile(c.temporary, c.io, "template");
    c.index.clearAndFree(c.gpa);
}

pub fn atomicWrite(c: *Cache, dir: Io.Dir, name: []const u8, bytes: []const u8) !void {
    var af = try dir.createFileAtomic(c.io, name, .{ .replace = true });
    defer af.deinit(c.io);
    try af.file.writeStreamingAll(c.io, bytes);
    try af.replace(c.io);
}

pub fn put(c: *Cache, coord: Coord, bytes: []const u8) !void {
    if (bytes.len == 0 or bytes.len > c.cap or bytes.len > mvt.max_bytes or c.contains(coord)) return;
    try c.trim(c.cap - bytes.len, max_entries - 1);
    const e = try c.add(coord, bytes.len, 0);
    c.lru.append(&e.node);
    errdefer c.forget(e);
    var buf: [48]u8 = undefined;
    try c.atomicWrite(c.temporary, filename(&buf, coord), bytes);
}

pub fn contains(c: *Cache, coord: Coord) bool {
    return c.index.contains(coord) or c.offline.contains(coord);
}

const OfflineEntry = struct { bytes: u64, revision: u64, version: u64 = 1, damaged: bool = false };

pub fn usable(c: *Cache, coord: Coord) bool {
    const entry = c.offline.get(coord) orelse return false;
    return !entry.damaged;
}

/// Version 1 denotes a standalone, manually protected tile. Region files
/// include the operation ID so a replacement can be staged out of view.
pub fn protectedName(buf: *[48]u8, coord: Coord, version: u64) []const u8 {
    if (version == 1) return filename(buf, coord);
    return std.fmt.bufPrint(buf, "area-{x}-{d}-{d}-{d}.pbf", .{ version, coord.z, coord.x, coord.y }) catch unreachable;
}

pub fn protectedVersion(c: *Cache, coord: Coord) u64 {
    return if (c.offline.get(coord)) |entry| entry.version else 0;
}

pub fn protectedSize(c: *Cache, coord: Coord) u64 {
    return if (c.offline.get(coord)) |entry| entry.bytes else 0;
}

pub fn publish(c: *Cache, coord: Coord, size: u64, version: u64) void {
    c.offline_bytes -= c.protectedSize(coord);
    c.recordProtected(coord, size);
    c.offline.getPtr(coord).?.version = version;
}

pub fn forgetProtected(c: *Cache, coord: Coord) void {
    if (c.offline.fetchRemove(coord)) |e| c.offline_bytes -= e.value.bytes;
}

fn recordProtected(c: *Cache, coord: Coord, bytes: u64) void {
    c.revision +%= 1;
    c.offline.putAssumeCapacity(coord, .{ .bytes = bytes, .revision = c.revision });
    c.offline_bytes += bytes;
}

pub fn protectedRevision(c: *Cache, coord: Coord) ?u64 {
    return (c.offline.get(coord) orelse return null).revision;
}

/// Replace only the same damaged file. A user may have removed the region
/// or saved a newer copy while the request was in flight.
pub fn repair(c: *Cache, coord: Coord, revision: u64, bytes: []const u8) !void {
    const previous = c.offline.get(coord) orelse return;
    if (previous.revision != revision) return;
    var buf: [48]u8 = undefined;
    try c.atomicWrite(c.protected, protectedName(&buf, coord, previous.version), bytes);
    c.publish(coord, bytes.len, previous.version);
}

/// Move a browsed tile into the separate offline budget without copying.
pub fn protect(c: *Cache, coord: Coord) !void {
    if (c.offline.contains(coord)) return;
    const e = c.index.get(coord) orelse return error.Offline;
    var buf: [48]u8 = undefined;
    const name = filename(&buf, coord);
    try c.offline.ensureUnusedCapacity(c.gpa, 1);
    try c.temporary.rename(name, c.protected, name, c.io);
    c.recordProtected(coord, e.size);
    c.forget(e);
}

pub const ProtectedTile = struct { coord: Coord, bytes: u64 };

pub fn listProtected(c: *Cache, gpa: Allocator) ![]ProtectedTile {
    const result = try gpa.alloc(ProtectedTile, c.offline.count());
    var it = c.offline.iterator();
    for (result) |*tile| {
        const entry = it.next().?;
        tile.* = .{ .coord = entry.key_ptr.*, .bytes = entry.value_ptr.bytes };
    }
    return result;
}

pub fn removeProtected(c: *Cache, coord: Coord) !void {
    var buf: [48]u8 = undefined;
    try removeFile(c.protected, c.io, filename(&buf, coord));
    if (c.offline.fetchRemove(coord)) |e| c.offline_bytes -= e.value.bytes;
}

pub fn read(c: *Cache, coord: Coord) ![]u8 {
    const version = c.protectedVersion(coord);
    if (version != 0 and !c.usable(coord)) return error.Offline;
    const entry = if (version == 0) c.index.get(coord) else null;
    if (entry == null and version == 0) return error.Offline;
    const dir = if (entry == null) c.protected else c.temporary;
    var buf: [48]u8 = undefined;
    const name = if (version == 0) filename(&buf, coord) else protectedName(&buf, coord, version);
    const file = dir.openFile(c.io, name, .{ .follow_symlinks = false }) catch |err| {
        if (err != error.FileNotFound) return err;
        if (entry) |e| c.forget(e);
        return error.Offline;
    };
    defer file.close(c.io);
    const stat = try file.stat(c.io);
    if (stat.kind != .file or stat.size == 0 or stat.size > mvt.max_bytes or
        (entry != null and entry.?.size != stat.size))
    {
        try c.remove(coord);
        return error.Offline;
    }
    const bytes = try c.gpa.alloc(u8, @intCast(stat.size));
    errdefer c.gpa.free(bytes);
    if (try file.readPositionalAll(c.io, bytes, 0) != bytes.len) return error.Truncated;
    if (entry) |e| {
        c.lru.remove(&e.node);
        c.lru.append(&e.node);
        file.setTimestampsNow(c.io) catch {};
    }
    return bytes;
}
