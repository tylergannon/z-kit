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

pub const Loopback = struct {
    buf: [256]u8,
    len: usize,
    origin_len: usize,
    port: u16,

    pub fn parse(url: []const u8) !Loopback {
        if (url.len > 256) return error.InvalidTileJsonUrl;
        for ([_][]const u8{ "http://127.0.0.1:", "http://[::1]:", "http://localhost:" }) |prefix| {
            if (!std.mem.startsWith(u8, url, prefix)) continue;
            const end = std.mem.findScalarPos(u8, url, prefix.len, '/') orelse url.len;
            const digits = url[prefix.len..end];
            if (digits.len == 0 or digits.len > 5 or digits[0] == '0') return error.InvalidTileJsonUrl;
            for (digits) |d| if (!std.ascii.isDigit(d)) return error.InvalidTileJsonUrl;
            const port = std.fmt.parseInt(u16, digits, 10) catch return error.InvalidTileJsonUrl;
            if (!validPath(url[end..])) return error.InvalidTileJsonUrl;
            var local = Loopback{ .buf = undefined, .len = url.len, .origin_len = end, .port = port };
            @memcpy(local.buf[0..url.len], url);
            return local;
        }
        return error.InvalidTileJsonUrl;
    }

    fn validPath(path: []const u8) bool {
        for (path) |b| if (b <= ' ' or b >= 127 or b == '#' or b == '\\') return false;
        return true;
    }

    fn matches(local_origin: []const u8, url: []const u8) bool {
        return std.mem.startsWith(u8, url, local_origin) and url.len > local_origin.len and
            url[local_origin.len] == '/' and validPath(url[local_origin.len..]);
    }
};

pub fn tileJsonUrl(h: *const Http) []const u8 {
    return if (h.local) |*l| l.buf[0..l.len] else endpoint;
}

pub fn origin(h: *const Http) ?[]const u8 {
    return if (h.local) |*l| l.buf[0..l.origin_len] else null;
}

pub const Template = struct {
    const suffix = "{z}/{x}/{y}.pbf";
    buf: [256]u8,
    len: usize,

    pub fn text(t: *const Template) []const u8 {
        return t.buf[0..t.len];
    }

    pub fn parse(s: []const u8, local_origin: ?[]const u8) !Template {
        if (s.len > 256 or !std.mem.endsWith(u8, s, "/" ++ suffix)) return error.BadTemplate;
        if (local_origin) |base| {
            if (!Loopback.matches(base, s)) return error.BadTemplate;
        } else {
            // Production accepts only OpenFreeMap's versioned XYZ paths.
            if (!std.mem.startsWith(u8, s, endpoint ++ "/") or s.len <= endpoint.len + 2 + suffix.len)
                return error.BadTemplate;
            for (s[endpoint.len + 1 .. s.len - suffix.len - 1]) |b| {
                if (!std.ascii.isAlphanumeric(b) and b != '_' and b != '-') return error.BadTemplate;
            }
        }
        var result = Template{ .buf = undefined, .len = s.len };
        @memcpy(result.buf[0..s.len], s);
        return result;
    }

    pub fn fromJson(gpa: std.mem.Allocator, json: []const u8, local_origin: ?[]const u8) !Template {
        const parsed = try std.json.parseFromSlice(struct { tiles: []const []const u8 }, gpa, json, .{ .ignore_unknown_fields = true });
        defer parsed.deinit();
        for (parsed.value.tiles) |s| return parse(s, local_origin) catch continue;
        return error.BadTemplate;
    }

    pub fn url(t: *const Template, buf: *[288]u8, c: Coord) []const u8 {
        return std.fmt.bufPrint(buf, "{s}{d}/{d}/{d}.pbf", .{ t.buf[0 .. t.len - suffix.len], c.z, c.x, c.y }) catch unreachable;
    }
};

client: std.http.Client,
local: ?Loopback = null,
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
    const metadata = std.mem.eql(u8, url, h.tileJsonUrl());
    if (h.local) |*local| return h.downloadLocal(local, url, metadata, budget);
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
    const res = try req.receiveHead(&.{});
    return h.readResponse(res.head, &req.reader, metadata, budget);
}

// Connect directly to loopback, bypassing DNS even for "localhost". Zig's
// HTTP hostname parser does not accept bracketed IPv6 literals.
fn downloadLocal(h: *Http, local: *const Loopback, url: []const u8, metadata: bool, budget: usize) ![]u8 {
    const base = local.buf[0..local.origin_len];
    if (!metadata and !Loopback.matches(base, url)) return error.BadTemplate;
    const path = if (url.len == base.len) "/" else url[base.len..];
    const io = h.client.io;
    const v4 = Io.net.IpAddress{ .ip4 = .loopback(local.port) };
    const v6 = Io.net.IpAddress{ .ip6 = .loopback(local.port) };
    const address = if (std.mem.startsWith(u8, base, "http://[::1]")) v6 else v4;
    const stream = address.connect(io, .{ .mode = .stream }) catch |err| blk: {
        if (err != error.ConnectionRefused or !std.mem.startsWith(u8, base, "http://localhost:")) return err;
        break :blk try v6.connect(io, .{ .mode = .stream });
    };
    defer stream.close(io);
    var out_buf: [1024]u8 = undefined;
    var out = stream.writer(io, &out_buf);
    try out.interface.print("GET {s} HTTP/1.1\r\nHost: {s}\r\nUser-Agent: {s}\r\nAccept-Encoding: {s}\r\nConnection: close\r\n\r\n", .{
        path, base["http://".len..], user_agent, if (metadata) "identity" else "gzip, identity",
    });
    try out.interface.flush();
    var in_buf: [16384]u8 = undefined;
    var input = stream.reader(io, &in_buf);
    var reader = std.http.Reader{ .in = &input.interface, .state = .ready, .interface = undefined, .max_head_len = in_buf.len, .side = .response };
    const head = try std.http.Client.Response.Head.parse(try reader.receiveHead());
    return h.readResponse(head, &reader, metadata, budget);
}

fn readResponse(h: *Http, head: std.http.Client.Response.Head, response: *std.http.Reader, metadata: bool, budget: usize) ![]u8 {
    const status = @backingInt(head.status);
    if (status == 429 or status >= 500) {
        var headers = head.iterateHeaders();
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
    if (head.content_length) |n| if (n > limit) return if (n > mvt.max_bytes or metadata) error.StreamTooLong else error.RegionTooLarge;
    var transfer: [128]u8 = undefined;
    // Preserve the original gzip member on disk. mvt.decode validates its
    // CRC and applies the decompressed size limit even on offline reads.
    const reader = response.bodyReader(&transfer, head.transfer_encoding, head.content_length);
    const data = reader.allocRemaining(h.client.allocator, .limited(limit)) catch |err| {
        if (err == error.StreamTooLong and !metadata and limit < mvt.max_bytes) return error.RegionTooLarge;
        return err;
    };
    errdefer h.client.allocator.free(data);
    if (head.content_length) |n| if (data.len != n) return error.Truncated;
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
    try std.testing.expectError(error.BadTemplate, Template.parse("https://example.org/{z}/{x}/{y}.pbf", null));
}

test "TileJSON override only accepts explicit HTTP loopback authorities" {
    const t = std.testing;
    for ([_][]const u8{
        "",                               "http://localhost",          "http://localhost:0",    "http://localhost:65536/",
        "https://127.0.0.1:443",          "http://127.0.0.2:8000",     "http://[::]:80/",       "http://localhost.evil:80/",
        "http://localhost:80@elsewhere/", "http://user@localhost:80/", "http://localhost:+80/", "http://localhost:80/\r\nBad",
        endpoint,
    }) |url| try t.expectError(error.InvalidTileJsonUrl, Loopback.parse(url));

    inline for (.{ "http://127.0.0.1:8000", "http://[::1]:8000", "http://localhost:8000" }) |base| {
        const local = try Loopback.parse(base ++ "/tile.json");
        const pin = local.buf[0..local.origin_len];
        _ = try Template.parse(base ++ "/{z}/{x}/{y}.pbf", pin);
        const template = try Template.fromJson(t.allocator, "{\"tiles\":[\"" ++ base ++ "/tiles/v1/{z}/{x}/{y}.pbf\"]}", pin);
        var buf: [288]u8 = undefined;
        try t.expectEqualStrings(base ++ "/tiles/v1/1/0/1.pbf", template.url(&buf, .{ .z = 1, .x = 0, .y = 1 }));
        try t.expectError(error.BadTemplate, Template.parse(base ++ "1/{z}/{x}/{y}.pbf", pin));
        try t.expectError(error.BadTemplate, Template.parse(base ++ "@elsewhere/{z}/{x}/{y}.pbf", pin));
        try t.expectError(error.BadTemplate, Template.parse(endpoint ++ "/v1/{z}/{x}/{y}.pbf", pin));
        try t.expectError(error.BadTemplate, Template.parse(template.text(), null));
    }
    _ = try Template.parse(endpoint ++ "/v1/{z}/{x}/{y}.pbf", null);
    try t.expectError(error.BadTemplate, Template.parse(endpoint ++ "/a/b/{z}/{x}/{y}.pbf", null));
}
