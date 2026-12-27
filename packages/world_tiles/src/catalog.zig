//! The manifest is the commit point. New payloads have unique names, so a
//! failed write never changes the visible map. All mutations under Store.mutex.
const std = @import("std");
const Cache = @import("cache.zig");
const r = @import("regions.zig");
const Coord = @import("mercator.zig").TileCoord;
const Allocator = std.mem.Allocator;
const Catalog = @This();
const filename = "areas-v1.json";
const manifest_limit = 16 * 1024 * 1024;

arena: std.heap.ArenaAllocator,
rows: []Row = &.{},
staged_bytes: u64 = 0,

pub const Row = struct {
    id: u64,
    generation: u64,
    name: []const u8,
    spec: r.Spec,
    updated_at: i64 = 0,
    updating: bool = false,
    failed: bool = false,
    /// Zero is absent, 1 is a manual pin, other versions are owned by regions.
    published: []u64,
    /// Per-coordinate validated bytes in an unpublished refresh.
    staged: []u32,
    /// Only populated during a refresh. Older manifests omit this field.
    checksums: []u64 = &.{},

    pub fn info(row: Row, cache: *Cache, running: bool) r.Info {
        var p = r.Progress{ .id = row.id, .generation = row.generation, .total_tiles = @intCast(row.published.len), .failed_tiles = @intFromBool(row.failed) };
        for (row.published, row.staged, 0..) |v, stage, i| {
            const size = if (row.updating) stage else if (v != 0) blk: {
                const coord = r.coordAt(row.spec, i);
                if (!cache.usable(coord)) {
                    p.failed_tiles = 1;
                    continue;
                }
                break :blk cache.protectedSize(coord);
            } else 0;
            if (size == 0) continue;
            p.bytes += size;
            p.done_tiles += 1;
        }
        if (p.complete()) p.failed_tiles = 0;
        var result = r.Info{
            .id = row.id,
            .spec = row.spec,
            .progress = p,
            .updated_at = row.updated_at,
            .updating = row.updating,
            .title_len = row.name.len,
            .state = if (running) .downloading else if (p.failed_tiles != 0) .failed else if (p.complete() and !row.updating) .ready else .paused,
        };
        @memcpy(result.title[0..row.name.len], row.name);
        return result;
    }

    pub fn next(row: Row) ?usize {
        for (row.published, row.staged, 0..) |v, size, i| {
            if (if (row.updating) size == 0 else v == 0) return i;
        }
        return null;
    }

    pub fn pending(row: Row, cache: *Cache) ?usize {
        if (row.updating) return row.next();
        for (row.published, 0..) |v, i| {
            if (v == 0 or !cache.usable(r.coordAt(row.spec, i))) return i;
        }
        return null;
    }

    pub fn covers(row: Row, c: Coord) bool {
        return row.published[r.indexOf(row.spec, c) orelse return false] != 0;
    }
};

const Disk = struct { version: u8 = 1, areas: []Row, damaged: []const Coord = &.{} };

fn checkName(name: []const u8) !void {
    if (name.len == 0 or name.len > r.max_name_bytes or !std.unicode.utf8ValidateSlice(name) or
        std.mem.trim(u8, name, " ").len == 0) return error.InvalidName;
    for (name) |ch| if (ch < 32 or ch == 127) return error.InvalidName;
}

fn operationId(c: *const Catalog, cache: *Cache) u64 {
    while (true) {
        var id: u64 = undefined;
        cache.io.random(std.mem.asBytes(&id));
        if (id < 2) continue;
        for (c.rows) |row| {
            if (id == row.id or id == row.generation or std.mem.findScalar(u64, row.published, id) != null) break;
        } else return id;
    }
}

fn fileSize(cache: *Cache, coord: Coord, version: u64) !?u64 {
    var buf: [48]u8 = undefined;
    const st = cache.protected.statFile(cache.io, Cache.protectedName(&buf, coord, version), .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    if (st.kind != .file or st.size == 0 or st.size > @import("mvt.zig").max_bytes) return null;
    return st.size;
}

pub fn init(cache: *Cache) !Catalog {
    var cat = Catalog{ .arena = .init(cache.gpa) };
    errdefer cat.deinit();
    const raw = cache.protected.readFileAlloc(cache.io, filename, cache.gpa, .limited(manifest_limit + 1)) catch |err| switch (err) {
        error.FileNotFound => return cat,
        else => return err,
    };
    defer cache.gpa.free(raw);
    const disk = try std.json.parseFromSliceLeaky(Disk, cat.arena.allocator(), raw, .{ .allocate = .alloc_always });
    if (disk.version != 1) return error.BadManifest;
    cat.rows = disk.areas;
    var unresolved = false;
    for (cat.rows, 0..) |*row, j| {
        try checkName(row.name);
        const estimate = try r.estimate(row.spec);
        if (row.id < 2 or row.generation < 2 or !estimate.allowed or
            row.published.len != estimate.total_tiles or row.staged.len != estimate.total_tiles) return error.BadManifest;
        if (row.checksums.len != 0 and (!row.updating or row.checksums.len != row.staged.len)) return error.BadManifest;
        if (row.updating and row.next() == null) return error.BadManifest;
        for (cat.rows[0..j]) |prev| if (prev.id == row.id or prev.generation == row.generation) return error.BadManifest;
        for (row.published, row.staged, 0..) |*v, *stage, i| {
            const coord = r.coordAt(row.spec, i);
            if (stage.* != 0) {
                if (!row.updating) return error.BadManifest;
                if ((try fileSize(cache, coord, row.generation) orelse 0) != stage.*) stage.* = 0;
                cat.staged_bytes += stage.*;
            }
            if (v.* == 0) continue;
            const size = try fileSize(cache, coord, v.*) orelse {
                unresolved = true;
                v.* = 0;
                if (!row.updating) row.failed = true;
                continue;
            };
            if (cache.protectedVersion(coord) == v.*) continue;
            if (cache.protectedVersion(coord) > 1) return error.BadManifest;
            try cache.offline.ensureUnusedCapacity(cache.gpa, 1);
            cache.publish(coord, size, v.*);
        }
    }
    for (disk.damaged) |coord| {
        if (cache.offline.getPtr(coord)) |entry| entry.damaged = true;
    }
    // A bad reference in a syntactically valid manifest can make the only
    // good copy look orphaned. Keep all candidates for recovery in that case.
    if (unresolved) return cat;
    // A process killed between writing a payload and publishing the manifest
    // can leave either the old or the new file. Reap only our exact names.
    var it = cache.protected.iterate();
    while (try it.next(cache.io)) |entry| {
        if (entry.kind != .file or !std.mem.startsWith(u8, entry.name, "area-")) continue;
        const end = std.mem.findScalarPos(u8, entry.name, 5, '-') orelse continue;
        const gen = std.fmt.parseInt(u64, entry.name[5..end], 16) catch continue;
        const coord = Cache.parseFilename(entry.name[end + 1 ..]) orelse continue;
        var buf: [48]u8 = undefined;
        if (gen < 2 or !std.mem.eql(u8, Cache.protectedName(&buf, coord, gen), entry.name) or cache.protectedVersion(coord) == gen) continue;
        for (cat.rows) |row| {
            if (!row.updating or row.generation != gen) continue;
            if (row.staged[r.indexOf(row.spec, coord) orelse continue] != 0) break;
        } else cache.protected.deleteFile(cache.io, entry.name) catch {};
    }
    return cat;
}

pub fn deinit(c: *Catalog) void {
    c.arena.deinit();
    c.* = undefined;
}

pub fn find(c: *const Catalog, id: u64) ?usize {
    for (c.rows, 0..) |row, i| if (row.id == id) return i;
    return null;
}

pub fn uses(c: *const Catalog, coord: Coord) bool {
    for (c.rows) |row| if (row.covers(coord)) return true;
    return false;
}

fn copy(c: *const Catalog, extra: usize) !Catalog {
    var out = Catalog{ .arena = .init(c.arena.child_allocator) };
    errdefer out.deinit();
    const a = out.arena.allocator();
    out.rows = try a.alloc(Row, c.rows.len + extra);
    for (c.rows, 0..) |row, i| {
        out.rows[i] = row;
        out.rows[i].name = try a.dupe(u8, row.name);
        out.rows[i].published = try a.dupe(u64, row.published);
        out.rows[i].staged = try a.dupe(u32, row.staged);
        out.rows[i].checksums = try a.dupe(u64, row.checksums);
    }
    return out;
}

fn persist(c: *const Catalog, cache: *Cache) !void {
    var damaged: std.ArrayList(Coord) = .empty;
    defer damaged.deinit(cache.gpa);
    var it = cache.offline.iterator();
    while (it.next()) |entry| {
        if (!entry.value_ptr.damaged) continue;
        // During an atomic refresh the cache still points at the old payload.
        for (c.rows) |row| {
            const i = r.indexOf(row.spec, entry.key_ptr.*) orelse continue;
            if (row.published[i] != entry.value_ptr.version) continue;
            try damaged.append(cache.gpa, entry.key_ptr.*);
            break;
        }
    }
    const json = try std.json.Stringify.valueAlloc(cache.gpa, Disk{ .areas = c.rows, .damaged = damaged.items }, .{});
    defer cache.gpa.free(json);
    if (json.len > manifest_limit) return error.ManifestTooLarge;
    try cache.atomicWrite(cache.protected, filename, json);
}

/// Retain membership so that repairing a shared tile repairs every area.
/// Even if the disk is read-only, stop claiming coverage in this process.
pub fn markDamaged(c: *Catalog, cache: *Cache, coord: Coord, revision: u64) void {
    const entry = cache.offline.getPtr(coord) orelse return;
    if (entry.revision != revision or entry.damaged) return;
    entry.damaged = true;
    if (c.uses(coord)) c.persist(cache) catch {};
}

const Replacement = union(enum) {
    refresh: *const Row,
    repair: struct { coord: Coord, bytes: u64 },

    fn size(change: Replacement, coord: Coord) ?u64 {
        switch (change) {
            .refresh => |row| return row.staged[r.indexOf(row.spec, coord) orelse return null],
            .repair => |tile| return if (std.meta.eql(tile.coord, coord)) tile.bytes else null,
        }
    }
};

// Compute each area's entire published footprint after the switch. During
// another refresh its progress only accounts for staging, not published data.
fn checkSharedBudget(c: *const Catalog, cache: *Cache, change: Replacement) !void {
    for (c.rows) |row| {
        if (change == .repair and !row.covers(change.repair.coord)) continue;
        var total: u64 = 0;
        var affected = false;
        for (row.published, 0..) |version, i| {
            if (version == 0) continue;
            const coord = r.coordAt(row.spec, i);
            if (change.size(coord)) |size| {
                total += size;
                affected = true;
            } else total += cache.protectedSize(coord);
        }
        if (affected and total > r.max_bytes) return error.RegionTooLarge;
    }
}

pub fn repair(c: *Catalog, cache: *Cache, coord: Coord, revision: u64, bytes: []const u8) !void {
    const entry = cache.offline.get(coord) orelse return;
    if (entry.revision != revision) return;
    try c.checkSharedBudget(cache, .{ .repair = .{ .coord = coord, .bytes = bytes.len } });
    try cache.repair(coord, revision, bytes);
    if (entry.damaged and c.uses(coord)) c.persist(cache) catch |err| {
        // The new file is valid, but restart will still see the damage marker.
        // Keep the new size and revision while leaving all owners retryable.
        cache.offline.getPtr(coord).?.damaged = true;
        return err;
    };
}

fn commit(c: *Catalog, cache: *Cache, next: Catalog) !void {
    try next.persist(cache);
    c.deinit();
    c.* = next;
    for (c.rows) |row| {
        for (row.staged) |size| c.staged_bytes += size;
    }
}

pub fn create(c: *Catalog, cache: *Cache, name: []const u8, spec: r.Spec) !u64 {
    try checkName(name);
    const e = try r.estimate(spec);
    if (e.total_tiles > r.max_tiles) return error.TooManyTiles;
    if (!e.allowed) return error.RegionTooLarge;
    var next = try c.copy(1);
    errdefer next.deinit();
    const a = next.arena.allocator();
    const id = c.operationId(cache);
    const row = &next.rows[c.rows.len];
    row.* = .{ .id = id, .generation = id, .name = try a.dupe(u8, name), .spec = spec, .published = try a.alloc(u64, e.total_tiles), .staged = try a.alloc(u32, e.total_tiles) };
    @memset(row.published, 0);
    @memset(row.staged, 0);
    try c.commit(cache, next);
    return id;
}

pub fn rename(c: *Catalog, cache: *Cache, id: u64, name: []const u8) !void {
    try checkName(name);
    const idx = c.find(id) orelse return error.RegionNotFound;
    var next = try c.copy(0);
    errdefer next.deinit();
    next.rows[idx].name = try next.arena.allocator().dupe(u8, name);
    try c.commit(cache, next);
}

pub fn update(c: *Catalog, cache: *Cache, id: u64) !void {
    const idx = c.find(id) orelse return error.RegionNotFound;
    if (c.rows[idx].updating or c.rows[idx].next() != null) return error.RegionIncomplete;
    var next = try c.copy(0);
    errdefer next.deinit();
    const row = &next.rows[idx];
    row.generation = c.operationId(cache);
    row.updating = true;
    row.checksums = try next.arena.allocator().alloc(u64, row.staged.len);
    @memset(row.checksums, 0);
    row.failed = false;
    try c.commit(cache, next);
}

fn unlink(cache: *Cache, coord: Coord, version: u64) void {
    if (version <= 1) return;
    var buf: [48]u8 = undefined;
    cache.protected.deleteFile(cache.io, Cache.protectedName(&buf, coord, version)) catch {};
}

pub fn discard(c: *Catalog, cache: *Cache, id: u64, update_only: bool) !void {
    const idx = c.find(id) orelse return error.RegionNotFound;
    if (update_only and !c.rows[idx].updating) return error.NoUpdate;
    var next = try c.copy(0);
    errdefer next.deinit();
    const old = next.rows[idx];
    if (update_only) {
        next.rows[idx].staged = try next.arena.allocator().alloc(u32, old.staged.len);
        @memset(next.rows[idx].staged, 0);
        next.rows[idx].updating = false;
        next.rows[idx].checksums = &.{};
        next.rows[idx].generation = c.operationId(cache);
        next.rows[idx].failed = false;
    } else {
        next.rows[idx] = next.rows[next.rows.len - 1];
        next.rows = next.rows[0 .. next.rows.len - 1];
    }
    // old's slices are owned by the new arena until the next transaction.
    try c.commit(cache, next);
    for (old.published, old.staged, 0..) |v, stage, i| {
        const coord = r.coordAt(old.spec, i);
        if (stage != 0) unlink(cache, coord, old.generation);
        if (!update_only and v > 1 and !c.uses(coord)) {
            cache.forgetProtected(coord);
            unlink(cache, coord, v);
        }
    }
}

pub fn recordFailure(c: *Catalog, cache: *Cache, idx: usize) !void {
    var next = try c.copy(0);
    errdefer next.deinit();
    next.rows[idx].failed = true;
    try c.commit(cache, next);
}

/// Compare the on-disk payload with the bytes that passed decode. This also
/// catches damage while the process stayed alive but the download was paused.
fn intact(cache: *Cache, row: Row, i: usize) !bool {
    var buf: [48]u8 = undefined;
    const name = Cache.protectedName(&buf, r.coordAt(row.spec, i), row.generation);
    const file = cache.protected.openFile(cache.io, name, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };
    defer file.close(cache.io);
    const stat = try file.stat(cache.io);
    if (stat.kind != .file or stat.size != row.staged[i]) return false;
    const bytes = try cache.gpa.alloc(u8, row.staged[i]);
    defer cache.gpa.free(bytes);
    if (try file.readPositionalAll(cache.io, bytes, 0) != bytes.len) return false;
    if (row.checksums.len != 0) return std.hash.Wyhash.hash(0, bytes) == row.checksums[i];
    // A refresh paused before checksums were introduced still needs validation.
    var tile = @import("mvt.zig").decodeForMap(cache.gpa, bytes, "en") catch |err| {
        if (err == error.OutOfMemory) return err;
        return false;
    };
    defer tile.deinit();
    return tile.layers.len != 0;
}

/// bytes have been decoded and validated outside the lock. Existing protected
/// tiles share a version. Refreshed bytes stay invisible until all tiles pass.
pub fn accept(c: *Catalog, cache: *Cache, idx: usize, i: usize, bytes: []const u8, reuse: bool) !void {
    if (bytes.len == 0) return error.InvalidTile;
    const old = c.rows[idx];
    const coord = r.coordAt(old.spec, i);
    const replaced = if (!old.updating and old.published[i] != 0 and cache.usable(coord)) cache.protectedSize(coord) else 0;
    if (old.info(cache, false).progress.bytes - replaced + bytes.len > r.max_bytes) return error.RegionTooLarge;
    var next = try c.copy(0);
    errdefer next.deinit();
    const row = &next.rows[idx];
    row.failed = false;
    var buf: [48]u8 = undefined;
    const gen = row.generation;
    const existing = cache.protectedVersion(coord);
    if (reuse and (row.updating or existing == 0)) return error.StaleTile;
    if (!reuse) try cache.atomicWrite(cache.protected, Cache.protectedName(&buf, coord, gen), bytes);
    errdefer if (!reuse) unlink(cache, coord, gen);
    var damaged = false;
    if (row.updating) {
        row.staged[i] = @intCast(bytes.len);
        if (row.checksums.len != 0) row.checksums[i] = std.hash.Wyhash.hash(0, bytes);
        if (row.next() == null) {
            // Keep the current map and all good staged tiles. Only damaged
            // entries need fetching again, including after a process restart.
            for (row.staged, 0..) |*size, j| {
                if (j != i and !try intact(cache, row.*, j)) {
                    size.* = 0;
                    damaged = true;
                }
            }
        }
    } else row.published[i] = if (reuse) existing else gen;
    const complete = row.next() == null;
    if (complete) row.updated_at = std.Io.Timestamp.now(cache.io, .real).toSeconds();
    if (row.updating and complete) {
        try c.checkSharedBudget(cache, .{ .refresh = row });
        const staged = row.staged;
        const previous = try next.arena.allocator().dupe(u64, row.published);
        var stale: std.ArrayList(struct { coord: Coord, generation: u64 }) = .empty;
        defer stale.deinit(cache.gpa);
        // Switch all overlapping memberships together, in one atomic rename.
        for (row.published, 0..) |*version, j| {
            const tile = r.coordAt(row.spec, j);
            version.* = gen;
            for (next.rows) |other| {
                const at = r.indexOf(other.spec, tile) orelse continue;
                if (other.published[at] != 0) other.published[at] = gen;
                // A paused, older refresh must not roll this tile back when
                // it resumes. Discard its staged copy only after committing.
                if (other.id != row.id and other.staged[at] != 0) {
                    try stale.append(cache.gpa, .{ .coord = tile, .generation = other.generation });
                    other.staged[at] = 0;
                }
            }
        }
        row.staged = try next.arena.allocator().alloc(u32, staged.len);
        @memset(row.staged, 0);
        row.updating = false;
        row.checksums = &.{};
        try cache.offline.ensureUnusedCapacity(cache.gpa, @intCast(staged.len));
        try c.commit(cache, next);
        for (stale.items) |item| unlink(cache, item.coord, item.generation);
        for (staged, previous, 0..) |size, version, j| {
            const tile = r.coordAt(row.spec, j);
            cache.publish(tile, size, gen);
            unlink(cache, tile, version);
        }
    } else {
        const publish = !row.updating and !reuse;
        if (publish) try cache.offline.ensureUnusedCapacity(cache.gpa, 1);
        try c.commit(cache, next);
        if (publish) cache.publish(coord, bytes.len, gen);
        if (damaged) for (row.staged, 0..) |size, j| {
            if (size == 0) unlink(cache, r.coordAt(row.spec, j), gen);
        };
    }
    cache.remove(coord) catch {};
}
