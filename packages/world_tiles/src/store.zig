//! Share one stable Store per cache directory. Use a thread-safe allocator
//! and concurrent Io. Join all worker jobs before deinit.
const std = @import("std");
const Io = std.Io;
const mvt = @import("mvt.zig");
const Coord = @import("mercator.zig").TileCoord;
const Cache = @import("cache.zig");
const Catalog = @import("catalog.zig");
const regions = @import("regions.zig");
const Http = @import("http.zig");
const Cancel = Http.Cancel;
pub const user_agent = Http.user_agent;
pub const ProtectedTile = Cache.ProtectedTile;

pub const Options = struct {
    cache_dir: []const u8,
    max_bytes: u64 = 256 * 1024 * 1024,
    offline_only: bool = false,
    /// Test servers only. Exact HTTP loopback authority with an explicit port.
    tilejson_url: ?[]const u8 = null,
    /// Retain this language in addition to name, name:en and name:latin.
    /// Use null to retain all translations.
    language: ?[]const u8 = "en",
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
    catalog: Catalog,
    runs: ?*Run = null,
    batch: Io.Semaphore = .{ .permits = 1 },
    http: Http,
    mutex: Io.Mutex = .init,
    language: ?[]const u8,
    slots: [4]Slot = @splat(.{}),
    changed: Io.Condition = .init,
    template: ?Http.Template = null,
    resolving: bool = false,

    pub fn init(gpa: std.mem.Allocator, io: Io, options: Options) !Store {
        const local = if (options.tilejson_url) |url| try Http.Loopback.parse(url) else null;
        const language = if (options.language) |code| try gpa.dupe(u8, code) else null;
        errdefer if (language) |code| gpa.free(code);
        var cache = try Cache.init(gpa, io, options.cache_dir, options.max_bytes);
        errdefer cache.deinit();
        const catalog = try Catalog.init(&cache);
        return .{
            .gpa = gpa,
            .language = language,
            .io = io,
            .cache = cache,
            .catalog = catalog,
            .http = .{
                .client = .{ .allocator = gpa, .io = io },
                .local = local,
                .timeout_ms = options.timeout_ms,
                .offline = .init(options.offline_only),
            },
        };
    }

    pub fn deinit(s: *Store) void {
        s.http.client.deinit();
        std.debug.assert(s.runs == null);
        s.catalog.deinit();
        s.cache.deinit();
        if (s.language) |code| s.gpa.free(code);
        s.* = undefined;
    }

    pub fn searchOffline(s: *Store, gpa: std.mem.Allocator, query: []const u8, options: regions.SearchOptions) ![]regions.Hit {
        return @import("search.zig").search(s, gpa, query, options);
    }

    pub fn saveRegion(s: *Store, name: []const u8, spec: regions.Spec) !u64 {
        try s.mutex.lock(s.io);
        defer s.mutex.unlock(s.io);
        return s.catalog.create(&s.cache, name, spec);
    }

    pub fn listRegions(s: *Store, gpa: std.mem.Allocator) ![]regions.Info {
        try s.mutex.lock(s.io);
        defer s.mutex.unlock(s.io);
        const result = try gpa.alloc(regions.Info, s.catalog.rows.len);
        for (s.catalog.rows, result) |row, *out| out.* = row.info(&s.cache, s.active(row.id) != null);
        return result;
    }

    pub fn renameRegion(s: *Store, id: u64, name: []const u8) !void {
        try s.mutex.lock(s.io);
        defer s.mutex.unlock(s.io);
        try s.catalog.rename(&s.cache, id, name);
    }

    pub fn deleteRegion(s: *Store, id: u64) !void {
        try s.mutex.lock(s.io);
        defer s.mutex.unlock(s.io);
        try s.catalog.discard(&s.cache, id, false);
        if (s.active(id)) |run_| run_.stop.store(true, .release);
    }

    /// Discard a partial first download, or just the unpublished refresh.
    pub fn cancelRegion(s: *Store, id: u64) !void {
        try s.mutex.lock(s.io);
        defer s.mutex.unlock(s.io);
        const row = s.catalog.rows[s.catalog.find(id) orelse return error.RegionNotFound];
        if (!row.updating and row.next() == null) return error.RegionComplete;
        try s.catalog.discard(&s.cache, id, row.updating);
        if (s.active(id)) |run_| run_.stop.store(true, .release);
    }

    /// Prepare a new generation. The prior map remains visible throughout.
    pub fn updateRegion(s: *Store, id: u64) !void {
        try s.mutex.lock(s.io);
        defer s.mutex.unlock(s.io);
        if (s.active(id) != null) return error.RegionBusy;
        try s.catalog.update(&s.cache, id);
        s.template = null;
    }

    pub fn covers(s: *Store, z: u8, x: u32, y: u32) bool {
        const c = Coord{ .z = z, .x = x, .y = y };
        if (!c.valid()) return false;
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        return s.cache.usable(c.source());
    }

    pub fn regionCovers(s: *Store, id: u64, coord: Coord) bool {
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        const idx = s.catalog.find(id) orelse return false;
        return s.catalog.rows[idx].covers(coord) and s.cache.usable(coord.source());
    }

    const Run = struct {
        id: u64,
        generation: u64,
        epoch: u64,
        cancel: Cancel,
        stop: std.atomic.Value(bool) = .init(false),
        next: ?*Run,

        fn check(job: *Run) !void {
            if (job.stop.load(.acquire)) return error.Canceled;
            if (job.cancel) |flag| if (flag.load(.acquire)) return error.Canceled;
        }

        fn index(job: *Run, s: *Store) !usize {
            try job.check();
            const idx = s.catalog.find(job.id) orelse return error.Canceled;
            if (s.catalog.rows[idx].generation != job.generation) return error.StaleGeneration;
            return idx;
        }
    };

    fn active(s: *Store, id: u64) ?*Run {
        var it = s.runs;
        while (it) |job| : (it = job.next) if (job.id == id) return job;
        return null;
    }

    pub fn pauseRegion(s: *Store, id: u64) void {
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        if (s.active(id)) |job| job.stop.store(true, .release);
    }

    fn begin(s: *Store, id: u64, options: regions.DownloadOptions, job: *Run) !regions.Progress {
        try s.mutex.lock(s.io);
        defer s.mutex.unlock(s.io);
        const row = s.catalog.rows[s.catalog.find(id) orelse return error.RegionNotFound];
        if (options.expected_generation) |gen| if (gen != row.generation) return error.StaleGeneration;
        if (s.active(id) != null) return error.RegionBusy;
        job.* = .{ .id = id, .generation = row.generation, .epoch = s.http.epoch.load(.acquire), .cancel = options.cancel, .next = s.runs };
        try job.check();
        s.runs = job;
        return row.info(&s.cache, true).progress;
    }

    fn finish(s: *Store, job: *Run) void {
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        var link = &s.runs;
        while (link.* != job) link = &link.*.?.next;
        link.* = job.next;
    }

    fn validated(s: *Store, data: []const u8) !void {
        var tile = try mvt.decodeForMap(s.gpa, data, s.language);
        defer tile.deinit();
        if (tile.layers.len == 0) return error.InvalidTile;
    }

    fn step(s: *Store, job: *Run) !regions.Progress {
        // Serialise only the current tile across area jobs. A pause releases
        // the permit promptly. Browse requests can use the other HTTP lanes.
        while (true) {
            try job.check();
            s.batch.waitTimeout(s.io, Http.tick) catch |err| switch (err) {
                error.Timeout => continue,
                else => return err,
            };
            break;
        }
        defer s.batch.post(s.io);

        try s.mutex.lock(s.io);
        var locked = true;
        defer if (locked) s.mutex.unlock(s.io);
        const row = s.catalog.rows[try job.index(s)];
        // Another area may have refreshed a shared tile while we waited.
        const progress = row.info(&s.cache, true).progress;
        const i = row.pending(&s.cache) orelse return progress;
        const c = regions.coordAt(row.spec, i);
        const revision = s.cache.protectedRevision(c);
        const generation = s.cache.generation;
        const local = if (row.updating) null else s.cache.read(c) catch |err| switch (err) {
            error.Offline => null,
            else => return err,
        };
        defer if (local) |data| s.gpa.free(data);
        s.mutex.unlock(s.io);
        locked = false;

        const good = if (local) |data| blk: {
            s.validated(data) catch |err| {
                if (err == error.OutOfMemory) return err;
                break :blk false;
            };
            break :blk true;
        } else false;
        var remote: ?[]u8 = null;
        defer if (remote) |data| s.gpa.free(data);
        if (!good) {
            if (!row.updating and revision != null) {
                try s.mutex.lock(s.io);
                defer s.mutex.unlock(s.io);
                s.catalog.markDamaged(&s.cache, c, revision.?);
            }
            try job.check();
            try s.http.check(job.cancel, job.epoch);
            if (progress.bytes >= regions.max_bytes) return error.RegionTooLarge;
            const template = try s.resolve(job.cancel, job.epoch, generation, &job.stop);
            var buf: [288]u8 = undefined;
            try job.check();
            remote = try s.http.getLimited(template.url(&buf, c), job.cancel, job.epoch, &job.stop, @intCast(regions.max_bytes - progress.bytes));
            try job.check();
            try s.validated(remote.?);
        }
        try s.mutex.lock(s.io);
        locked = true;
        const idx = try job.index(s);
        if (!good) try s.http.check(job.cancel, job.epoch);
        if (s.cache.protectedRevision(c) != revision) return error.StaleTile;
        const data = remote orelse local.?;
        if (!row.updating and !good and revision != null) try s.catalog.repair(&s.cache, c, revision.?, data);
        try s.catalog.accept(&s.cache, idx, i, data, !row.updating and revision != null);
        return s.catalog.rows[idx].info(&s.cache, true).progress;
    }

    /// Synchronous worker operation. Stop at the first error. Every completed
    /// step is persisted before notification. Pass max_tiles=1 to drive it
    /// from worker completions, or use progress for synchronous batch updates.
    pub fn downloadRegion(s: *Store, id: u64, options: regions.DownloadOptions) !regions.Progress {
        var job: Run = undefined;
        var progress = try s.begin(id, options, &job);
        defer s.finish(&job);
        for (0..options.max_tiles) |_| {
            if (progress.complete()) break;
            progress = s.step(&job) catch |err| {
                if (err != error.Canceled and err != error.Offline and err != error.StaleGeneration) {
                    s.mutex.lockUncancelable(s.io);
                    if (job.index(s)) |idx| {
                        s.catalog.recordFailure(&s.cache, idx) catch {};
                        progress.failed_tiles = 1;
                    } else |_| {}
                    s.mutex.unlock(s.io);
                    if (progress.failed_tiles != 0) if (options.progress) |cb| cb(options.context, progress);
                }
                return err;
            };
            if (options.progress) |cb| cb(options.context, progress);
        }
        return progress;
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

    /// Includes unpublished update payloads. No directory walk.
    pub fn protectedUsageBytes(s: *Store) !u64 {
        try s.mutex.lock(s.io);
        defer s.mutex.unlock(s.io);
        return s.cache.offline_bytes + s.catalog.staged_bytes;
    }

    /// Caller owns the returned list. Offline regions share source tiles.
    pub fn listProtected(s: *Store, gpa: std.mem.Allocator) ![]ProtectedTile {
        try s.mutex.lock(s.io);
        defer s.mutex.unlock(s.io);
        return s.cache.listProtected(gpa);
    }

    /// Explicit offline-region deletion only, after the last region lets go.
    pub fn removeProtected(s: *Store, coord: Coord) !void {
        if (!coord.valid()) return error.InvalidCoord;
        try s.mutex.lock(s.io);
        defer s.mutex.unlock(s.io);
        if (s.catalog.uses(coord.source())) return error.TileInUse;
        try s.cache.removeProtected(coord.source());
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
        var revision: ?u64 = null;
        const data = blk: {
            try s.mutex.lock(s.io);
            defer s.mutex.unlock(s.io);
            revision = s.cache.protectedRevision(c);
            break :blk s.cache.read(c) catch |err| {
                if (err == error.Offline or err == error.Truncated) {
                    if (revision) |rev| s.catalog.markDamaged(&s.cache, c, rev);
                    return error.Offline;
                }
                return err;
            };
        };
        defer s.gpa.free(data);
        return mvt.decodeForMap(s.gpa, data, s.language) catch |err| {
            if (err == error.OutOfMemory) return err;
            try s.mutex.lock(s.io);
            defer s.mutex.unlock(s.io);
            if (revision) |rev| s.catalog.markDamaged(&s.cache, c, rev) else try s.cache.remove(c);
            return error.Offline;
        };
    }

    fn wait(s: *Store) !void {
        s.changed.waitTimeout(s.io, &s.mutex, Http.tick) catch |err| if (err != error.Timeout) return err;
    }

    // One task owns each active source tile, independently of which pane
    // asked first. The last subscriber joins it, so Store teardown has no
    // detached tasks. No result stays in the store once the waiters leave.
    const Slot = struct {
        coord: ?Coord = null,
        epoch: u64 = 0,
        generation: u64 = 0,
        protected_revision: ?u64 = null,
        users: usize = 0,
        abort: std.atomic.Value(bool) = .init(false),
        task: Io.Future(void) = undefined,
        result: ?anyerror!mvt.Tile = null,
    };

    // Called with mutex held. A slot with zero users and a coordinate is
    // being joined, and cannot be reused yet.
    fn subscribe(s: *Store, c: Coord, cancel: Cancel, epoch: u64) !*Slot {
        while (true) {
            try s.http.check(cancel, epoch);
            var available: ?*Slot = null;
            for (&s.slots) |*slot| {
                if (slot.coord) |other| {
                    if (slot.users > 0 and slot.epoch == epoch and std.meta.eql(c, other)) {
                        slot.users += 1;
                        return slot;
                    }
                } else available = slot;
            }
            if (available) |slot| {
                slot.* = .{
                    .coord = c,
                    .users = 1,
                    .epoch = epoch,
                    .generation = s.cache.generation,
                    .protected_revision = s.cache.protectedRevision(c),
                };
                errdefer slot.coord = null;
                slot.task = try s.io.concurrent(run, .{ s, slot });
                return slot;
            }
            try s.wait();
        }
    }

    fn run(s: *Store, slot: *Slot) void {
        const result = s.fetchTile(slot);
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        slot.result = result;
        s.changed.broadcast(s.io);
    }

    fn unsubscribe(s: *Store, slot: *Slot) void {
        slot.users -= 1;
        if (slot.users != 0) return;
        slot.abort.store(true, .release);
        s.mutex.unlock(s.io);
        slot.task.await(s.io);
        if (slot.result.?) |tile| {
            var owned = tile;
            owned.deinit();
        } else |_| {}
        s.mutex.lockUncancelable(s.io);
        slot.* = .{};
        s.changed.broadcast(s.io);
    }

    fn resolve(s: *Store, cancel: Cancel, epoch: u64, generation: u64, stop: Cancel) !Http.Template {
        try s.mutex.lock(s.io);
        defer s.mutex.unlock(s.io);
        while (s.resolving) {
            if (stop) |flag| if (flag.load(.acquire)) return error.Canceled;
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
            break :blk s.fetchTemplate(cancel, epoch, stop);
        };
        if (fetched) |t| {
            s.template = t;
            if (generation == s.cache.generation and s.cache.cap != 0) s.cache.atomicWrite(s.cache.temporary, "template", t.text()) catch {};
            return t;
        } else |err| {
            if (err == error.Offline or err == error.Canceled or err == error.OutOfMemory) return err;
            const saved = s.cache.temporary.readFileAlloc(s.io, "template", s.gpa, .limited(257)) catch return err;
            defer s.gpa.free(saved);
            s.template = Http.Template.parse(saved, s.http.origin()) catch return err;
            if (err == error.RateLimited or err == error.Unavailable or err == error.Timeout) return err;
            return s.template.?;
        }
    }

    fn fetchTemplate(s: *Store, cancel: Cancel, epoch: u64, stop: Cancel) !Http.Template {
        const json = try s.http.getLimited(s.http.tileJsonUrl(), cancel, epoch, stop, 256 * 1024);
        defer s.gpa.free(json);
        return Http.Template.fromJson(s.gpa, json, s.http.origin());
    }

    fn fetchTile(s: *Store, slot: *Slot) !mvt.Tile {
        const c = slot.coord.?;
        const cancel = &slot.abort;
        const epoch = slot.epoch;
        // A previous load may have committed while this job waited for a slot.
        var repair: ?u64 = null;
        if (s.cached(c)) {
            if (s.loadCached(c)) |tile| return tile else |err| switch (err) {
                error.OutOfMemory, error.Canceled => return err,
                error.Offline => repair = slot.protected_revision,
                else => {},
            }
        }
        const template = try s.resolve(cancel, epoch, slot.generation, null);
        var buf: [288]u8 = undefined;
        const data = try s.http.get(template.url(&buf, c), cancel, epoch);
        defer s.gpa.free(data);
        try s.http.check(cancel, epoch);
        var tile = try mvt.decodeForMap(s.gpa, data, s.language);
        errdefer tile.deinit();
        try s.mutex.lock(s.io);
        defer s.mutex.unlock(s.io);
        try s.http.check(cancel, epoch);
        // A full or read-only disk must not hide a good network response.
        if (repair) |revision| {
            s.catalog.repair(&s.cache, c, revision, data) catch {};
        } else if (slot.generation == s.cache.generation) {
            s.cache.put(c, data) catch {};
        }
        return tile;
    }

    /// Call from a worker. Canceled, Offline, Timeout, NotFound, RateLimited
    /// and Unavailable remain distinct. The caller owns the returned handle.
    pub fn load(s: *Store, coord: Coord, cancel: Cancel) !mvt.Tile {
        if (!coord.valid()) return error.InvalidCoord;
        const c = coord.source();
        const epoch = s.http.epoch.load(.acquire);
        if (cancel) |flag| if (flag.load(.acquire)) return error.Canceled;
        if (s.loadCached(c)) |hit| {
            if (cancel) |flag| if (flag.load(.acquire)) {
                var discard = hit;
                discard.deinit();
                return error.Canceled;
            };
            return hit;
        } else |err| switch (err) {
            error.OutOfMemory, error.Canceled => return err,
            else => {},
        }
        try s.mutex.lock(s.io);
        defer s.mutex.unlock(s.io);
        const slot = try s.subscribe(c, cancel, epoch);
        defer s.unsubscribe(slot);
        while (slot.result == null) {
            try s.http.check(cancel, epoch);
            try s.wait();
        }
        try s.http.check(cancel, epoch);
        return (try slot.result.?).retain();
    }
};

const tile_fixtures = @import("tile_fixtures");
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

const Replay = struct {
    store: Store,
    metadata: std.atomic.Value(usize) = .init(0),
    requests: std.atomic.Value(usize) = .init(0),
    started: Io.Event = .unset,
    proceed: Io.Event = .unset,
    invalid_json: bool = false,
    neighbor: bool = false,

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
        if (r.neighbor and std.mem.eql(u8, url, base ++ "14/8297/5636.pbf")) return s.gpa.dupe(u8, tile_fixtures.bytes("portland.pbf"));
        if (std.mem.eql(u8, url, base ++ "14/8296/5636.pbf")) return s.gpa.dupe(u8, tile_fixtures.bytes("paris.pbf"));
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

const paris_spec = regions.Spec{
    .bounds = .{ .west = 2.2944, .east = 2.2946, .south = 48.8582, .north = 48.8584 },
    .min_zoom = 14,
    .max_zoom = 19,
};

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

const two_spec = regions.Spec{
    .bounds = .{ .west = 2.2944, .east = 2.313, .south = 48.8582, .north = 48.8584 },
    .min_zoom = 14,
    .max_zoom = 14,
};
const neighbor = Coord{ .z = 14, .x = 8297, .y = 5636 };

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
