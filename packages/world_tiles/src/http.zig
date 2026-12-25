//! One shared connection pool. Every request has a deadline including DNS,
//! TCP, TLS and reading the body. The caller joins canceled tasks before return.
const std = @import("std");
const Io = std.Io;
const Coord = @import("mercator.zig").TileCoord;
const mvt = @import("mvt.zig");
const Http = @This();
pub const Cancel = ?*const std.atomic.Value(bool);
pub const endpoint = "https://tiles.openfreemap.org/planet";
pub const user_agent = "ZKitMaps/0.2 (+https://github.com/tylergannon/z-kit)";
pub const tick: Io.Timeout = .{ .duration = .{ .raw = .fromMilliseconds(25), .clock = .awake } };

pub const Template = struct {
    const suffix = "{z}/{x}/{y}.pbf";
    buf: [256]u8,
    len: usize,

    pub fn text(t: *const Template) []const u8 {
        return t.buf[0..t.len];
    }

    pub fn parse(s: []const u8) !Template {
        // Only accept the provider's versioned XYZ paths. Cache contents
        // and TileJSON cannot redirect requests to an arbitrary host.
        if (s.len > 256 or !std.mem.startsWith(u8, s, endpoint ++ "/") or
            !std.mem.endsWith(u8, s, "/" ++ suffix) or s.len <= endpoint.len + 2 + suffix.len)
            return error.BadTemplate;
        for (s[endpoint.len + 1 .. s.len - suffix.len - 1]) |b| {
            if (!std.ascii.isAlphanumeric(b) and b != '_' and b != '-') return error.BadTemplate;
        }
        var result = Template{ .buf = undefined, .len = s.len };
        @memcpy(result.buf[0..s.len], s);
        return result;
    }

    pub fn fromJson(gpa: std.mem.Allocator, json: []const u8) !Template {
        const parsed = try std.json.parseFromSlice(struct { tiles: []const []const u8 }, gpa, json, .{ .ignore_unknown_fields = true });
        defer parsed.deinit();
        for (parsed.value.tiles) |s| return parse(s) catch continue;
        return error.BadTemplate;
    }

    pub fn url(t: *const Template, buf: *[288]u8, c: Coord) []const u8 {
        return std.fmt.bufPrint(buf, "{s}{d}/{d}/{d}.pbf", .{ t.buf[0 .. t.len - suffix.len], c.z, c.x, c.y }) catch unreachable;
    }
};

client: std.http.Client,
timeout_ms: u32,
offline: std.atomic.Value(bool),
epoch: std.atomic.Value(u64) = .init(0),
lock: Io.Mutex = .init,
retry_at: i64 = 0,
failures: u3 = 0,
limited: bool = false,
permits: Io.Semaphore = .{ .permits = 4 },
transport: ?*const fn (*Http, []const u8) anyerror![]u8 = null,

pub fn setOffline(h: *Http, value: bool) void {
    h.offline.store(value, .release);
    if (value) _ = h.epoch.fetchAdd(1, .acq_rel);
}

pub fn check(h: *Http, cancel: Cancel, epoch: u64) !void {
    if (cancel) |flag| if (flag.load(.acquire)) return error.Canceled;
    if (h.offline.load(.acquire)) return error.Offline;
    if (epoch != h.epoch.load(.acquire)) return error.Canceled;
}

fn now(h: *Http) i64 {
    return Io.Timestamp.now(h.client.io, .awake).toMilliseconds();
}

fn ready(h: *Http) !void {
    try h.lock.lock(h.client.io);
    defer h.lock.unlock(h.client.io);
    if (h.now() < h.retry_at) return if (h.limited) error.RateLimited else error.Unavailable;
}

fn backoff(h: *Http, limited: bool, retry_seconds: u32) void {
    h.lock.lockUncancelable(h.client.io);
    defer h.lock.unlock(h.client.io);
    const delay = @as(u32, 1) << h.failures;
    h.failures = @min(6, h.failures +| 1);
    const seconds = @max(delay, if (limited) @max(5, retry_seconds) else retry_seconds);
    h.retry_at = @max(h.retry_at, h.now() + @as(i64, seconds) * 1000);
    h.limited = limited;
}

fn download(h: *Http, url: []const u8, budget: usize) ![]u8 {
    const metadata = std.mem.eql(u8, url, endpoint);
    var req = try h.client.request(.GET, try std.Uri.parse(url), .{
        .redirect_behavior = .unhandled,
        .headers = .{
            .user_agent = .{ .override = user_agent },
            .accept_encoding = .{ .override = if (metadata) "identity" else "gzip, identity" },
        },
    });
    defer req.deinit();
    // Don't have Request.deinit drain an unbounded rejected response.
    errdefer if (req.connection) |connection| {
        connection.closing = true;
    };
    try req.sendBodiless();
    var res = try req.receiveHead(&.{});
    const status = @backingInt(res.head.status);
    if (status == 429 or status >= 500) {
        var headers = res.head.iterateHeaders();
        var seconds: u32 = 0;
        while (headers.next()) |field| {
            if (std.ascii.eqlIgnoreCase(field.name, "retry-after")) seconds = std.fmt.parseInt(u32, field.value, 10) catch 0;
        }
        h.backoff(status == 429, seconds);
        return if (status == 429) error.RateLimited else error.Unavailable;
    }
    if (status == 404 or status == 204) return error.NotFound;
    if (status != 200) return error.HttpStatus;
    const limit: usize = if (metadata) 256 * 1024 else @min(budget, mvt.max_bytes);
    if (res.head.content_length) |n| if (n > limit) return if (n > mvt.max_bytes or metadata) error.StreamTooLong else error.RegionTooLarge;
    var transfer: [128]u8 = undefined;
    // Preserve the original gzip member on disk. mvt.decode validates its
    // CRC and applies the decompressed size limit even on offline reads.
    const reader = res.reader(&transfer);
    const data = reader.allocRemaining(h.client.allocator, .limited(limit)) catch |err| {
        if (err == error.StreamTooLong and !metadata and limit < mvt.max_bytes) return error.RegionTooLarge;
        return err;
    };
    errdefer h.client.allocator.free(data);
    if (res.head.content_length) |n| if (data.len != n) return error.Truncated;
    if (data.len == 0) return error.Truncated;
    return data;
}

fn run(h: *Http, url: []const u8, cancel: Cancel, epoch: u64, budget: usize, done: *Io.Event) anyerror![]u8 {
    defer done.set(h.client.io);
    try h.check(cancel, epoch);
    try h.ready();
    if (h.transport) |transport| return transport(h, url);
    return h.download(url, budget);
}

pub fn get(h: *Http, url: []const u8, cancel: Cancel, epoch: u64) ![]u8 {
    return h.getLimited(url, cancel, epoch, null, mvt.max_bytes);
}

pub fn getLimited(h: *Http, url: []const u8, cancel: Cancel, epoch: u64, stop: Cancel, budget: usize) ![]u8 {
    const io = h.client.io;
    while (true) {
        if (stop) |flag| if (flag.load(.acquire)) return error.Canceled;
        try h.check(cancel, epoch);
        h.permits.waitTimeout(io, tick) catch |err| switch (err) {
            error.Timeout => continue,
            else => return err,
        };
        break;
    }
    defer h.permits.post(io);
    if (stop) |flag| if (flag.load(.acquire)) return error.Canceled;
    try h.check(cancel, epoch);
    try h.ready();
    const deadline = h.now() + h.timeout_ms;
    var done: Io.Event = .unset;
    var task = try io.concurrent(run, .{ h, url, cancel, epoch, budget, &done });
    var joined = false;
    defer if (!joined) {
        if (task.cancel(io)) |data| h.client.allocator.free(data) else |_| {}
    };
    while (!done.isSet()) {
        if (stop) |flag| if (flag.load(.acquire)) return error.Canceled;
        try h.check(cancel, epoch);
        if (h.now() >= deadline) {
            h.backoff(false, 0);
            return error.Timeout;
        }
        done.waitTimeout(io, tick) catch |err| if (err != error.Timeout) return err;
    }
    try h.check(cancel, epoch);
    joined = true;
    const data = task.await(io) catch |err| {
        switch (err) {
            error.RegionTooLarge, error.Offline, error.Canceled, error.NotFound, error.RateLimited, error.Unavailable, error.OutOfMemory => {},
            else => h.backoff(false, 0),
        }
        return err;
    };
    h.lock.lockUncancelable(io);
    defer h.lock.unlock(io);
    if (h.now() >= h.retry_at) h.failures = 0;
    return data;
}

test "shared cooldown and Retry-After, then recovery" {
    var h = Http{
        .client = .{ .io = std.testing.io, .allocator = std.testing.allocator },
        .offline = .init(false),
        .timeout_ms = 100,
    };
    defer h.client.deinit();
    const before = h.now();
    h.backoff(true, 30);
    try std.testing.expect(h.retry_at >= before + 30000);
    try std.testing.expectError(error.RateLimited, h.ready());
    h.retry_at = before;
    try h.ready();
    h.backoff(false, 0);
    try std.testing.expectError(error.Unavailable, h.ready());
    try std.testing.expect(h.retry_at >= before + 2000);
    try std.testing.expectError(error.BadTemplate, Template.parse("https://example.org/{z}/{x}/{y}.pbf"));
}
