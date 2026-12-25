//! Store coordinates tile access for one cache directory.
//! Store is the sole owner of its mutex, revision checks, network epochs, and repair/publication transaction.
//!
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
