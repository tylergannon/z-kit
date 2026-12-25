const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const Error = Allocator.Error || error{
    Offline,
    Cancelled,
    Timeout,
    RateLimited,
    Unavailable,
    InvalidInput,
    InvalidResponse,
    ResponseTooLarge,
    NoRoute,
};

/// One-shot token. Keep it alive until the request returns.
pub const Cancellation = struct {
    cancelled: std.atomic.Value(bool) = .init(false),

    pub fn cancel(self: *Cancellation) void {
        self.cancelled.store(true, .release);
    }

    pub fn isCancelled(self: *const Cancellation) bool {
        return self.cancelled.load(.acquire);
    }
};

pub const Service = enum {
    photon,
    osrm,
    overpass,

    fn cacheTtl(self: Service) i64 {
        return switch (self) {
            .photon => 5 * 60_000,
            .osrm => 2 * 60_000,
            .overpass => 10 * 60_000,
        };
    }
};

pub const Response = struct {
    status: u16,
    retry_after_seconds: ?u32 = null,
    body: []const u8 = &.{},
    from_cache: bool = false,
};

/// One session client. Keep at a stable address once used. Requests may run on
/// concurrent worker tasks. Allocator and I/O must support concurrent use.
pub const Client = struct {
    allocator: Allocator,
    io: Io,
    http: std.http.Client,
    options: Options,
    mutex: Io.Mutex = .init,
    changed: Io.Condition = .init,
    offline_only: bool,
    active: usize = 0,
    states: [3]State = @splat(.{}),
    cache: [16]?Entry = @splat(null),
    cache_cursor: usize = 0,

    pub const user_agent = "ZKitMaps/0.2";

    pub const Options = struct {
        offline_only: bool = false,
        timeout_ms: u32 = 8_000,
        overpass_timeout_ms: u32 = 12_000,
    };

    const State = struct {
        busy: bool = false,
        next_ms: i64 = std.math.minInt(i64),
        retry_ms: i64 = std.math.minInt(i64),
        failures: u4 = 0,
        last_error: Error = error.Unavailable,
    };

    const Entry = struct {
        url: []const u8,
        response: Response,
        expires_ms: i64,
    };

    pub fn init(allocator: Allocator, io: Io, options: Options) Client {
        return .{
            .allocator = allocator,
            .io = io,
            .http = .{ .allocator = allocator, .io = io },
            .options = options,
            .offline_only = options.offline_only,
        };
    }

    /// Call after all worker tasks using this client have finished.
    pub fn deinit(self: *Client) void {
        std.debug.assert(self.active == 0);
        self.clearCache();
        self.http.deinit();
        self.* = undefined;
    }

    /// Call from a single owner. Turning offline cancels and joins admitted
    /// network requests before returning. Subsequent requests cannot enter HTTP.
    pub fn setOffline(self: *Client, offline_only: bool) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.offline_only = offline_only;
        self.changed.broadcast(self.io);
        if (offline_only) {
            while (self.active != 0) self.changed.waitUncancelable(self.io, &self.mutex);
        }
    }

    pub fn clearCache(self: *Client) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        for (&self.cache) |*slot| {
            if (slot.*) |entry| self.freeEntry(entry);
            slot.* = null;
        }
    }

    fn freeEntry(self: *Client, entry: Entry) void {
        self.allocator.free(entry.url);
        self.allocator.free(entry.response.body);
    }

    fn nowMs(self: *const Client) i64 {
        return Io.Clock.awake.now(self.io).toMilliseconds();
    }

    fn checkLocked(self: *const Client, token: ?*const Cancellation) Error!void {
        if (self.offline_only) return error.Offline;
        if (token) |cancel| if (cancel.isCancelled()) return error.Cancelled;
        self.io.checkCancel() catch return error.Cancelled;
    }

    pub fn checkCancellation(self: *const Client, token: ?*const Cancellation) Error!void {
        if (token) |cancel| if (cancel.isCancelled()) return error.Cancelled;
        self.io.checkCancel() catch return error.Cancelled;
    }

    /// Used by the service modules. Response bytes belong to the supplied
    /// request allocator. The client keeps its own size-capped cache copies.
    pub fn get(self: *Client, allocator: Allocator, service: Service, url: []const u8, token: ?*const Cancellation) Error!Response {
        return self.getWith(allocator, service, url, token, httpGet, self);
    }

    fn getWith(
        self: *Client,
        allocator: Allocator,
        service: Service,
        url: []const u8,
        token: ?*const Cancellation,
        transport: Transport,
        context: *anyopaque,
    ) Error!Response {
        const deadline = self.nowMs() + @max(1, if (service == .overpass)
            self.options.overpass_timeout_ms
        else
            self.options.timeout_ms);
        self.mutex.lock(self.io) catch return error.Cancelled;
        const state = &self.states[@backingInt(service)];
        {
            defer self.mutex.unlock(self.io);
            while (true) {
                try self.checkLocked(token);
                const now = self.nowMs();
                for (self.cache) |slot| {
                    const entry = slot orelse continue;
                    if (entry.expires_ms > now and std.mem.eql(u8, entry.url, url)) {
                        var result = entry.response;
                        result.body = try allocator.dupe(u8, result.body);
                        result.from_cache = true;
                        return result;
                    }
                }
                if (state.retry_ms > now) return state.last_error;
                if (now >= deadline) return error.Timeout;
                if (!state.busy and now >= state.next_ms) {
                    state.busy = true;
                    self.active += 1;
                    break;
                }
                const wake = if (state.busy) deadline else @min(deadline, state.next_ms);
                try self.waitLocked(wake, token);
            }
        }

        const outcome = self.fetchBounded(allocator, url, deadline, token, transport, context);
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        defer {
            state.next_ms = self.nowMs() + if (service == .overpass) @as(i64, 2_000) else @as(i64, 1_000);
            state.busy = false;
            self.active -= 1;
            self.changed.broadcast(self.io);
        }
        const response = outcome catch |err| {
            try self.checkLocked(token);
            if (err == error.Timeout or err == error.Unavailable)
                self.backoff(state, err, null);
            return err;
        };
        errdefer allocator.free(response.body);
        try self.checkLocked(token);
        switch (response.status) {
            200 => {},
            400 => if (service != .osrm) return error.Unavailable,
            406, 429 => {
                self.backoff(state, error.RateLimited, response.retry_after_seconds);
                return error.RateLimited;
            },
            408, 504 => {
                self.backoff(state, error.Timeout, response.retry_after_seconds);
                return error.Timeout;
            },
            else => {
                self.backoff(state, error.Unavailable, response.retry_after_seconds);
                return error.Unavailable;
            },
        }
        return response;
    }

    fn waitLocked(self: *Client, until_ms: i64, token: ?*const Cancellation) Error!void {
        const wake = if (token != null) @min(until_ms, self.nowMs() + 40) else until_ms;
        self.changed.waitTimeout(self.io, &self.mutex, .{ .deadline = .{
            .raw = .{ .nanoseconds = @as(i96, wake) * std.time.ns_per_ms },
            .clock = .awake,
        } }) catch |err| switch (err) {
            error.Timeout => {},
            error.Canceled => return error.Cancelled,
        };
    }

    fn backoff(self: *Client, state: *State, err: Error, retry_after_seconds: ?u32) void {
        const local_seconds: i64 = if (err == error.RateLimited) 30 else @as(i64, 2) << @min(state.failures, 5);
        state.failures +|= 1;
        state.retry_ms = self.nowMs() + 1_000 * @max(local_seconds, retry_after_seconds orelse 0);
        state.last_error = err;
    }

    /// Only store a body after the service parser has accepted it.
    pub fn cacheSuccess(self: *Client, service: Service, url: []const u8, response: Response) void {
        if (response.status != 200 or response.from_cache) return;
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.offline_only) return;
        self.states[@backingInt(service)].failures = 0;
        if (response.body.len > 128 * 1024) return;
        const key = self.allocator.dupe(u8, url) catch return;
        const body = self.allocator.dupe(u8, response.body) catch {
            self.allocator.free(key);
            return;
        };
        const slot = &self.cache[self.cache_cursor];
        if (slot.*) |entry| self.freeEntry(entry);
        slot.* = .{
            .url = key,
            .response = .{ .status = response.status, .body = body },
            .expires_ms = self.nowMs() + service.cacheTtl(),
        };
        self.cache_cursor = (self.cache_cursor + 1) % self.cache.len;
    }

    pub fn reportParseFailure(self: *Client, service: Service, err: Error) void {
        if (err != error.Timeout and err != error.Unavailable and err != error.InvalidResponse) return;
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.backoff(&self.states[@backingInt(service)], err, null);
    }

    const Transport = *const fn (*anyopaque, Allocator, []const u8) Error!Response;

    fn fetchBounded(
        self: *Client,
        allocator: Allocator,
        url: []const u8,
        deadline_ms: i64,
        token: ?*const Cancellation,
        transport: Transport,
        context: *anyopaque,
    ) Error!Response {
        const Outcome = union(enum) { response: Error!Response, interrupted: Error };
        var pending: [2]Outcome = undefined;
        var select = Io.Select(Outcome).init(self.io, &pending);
        defer while (select.cancel()) |loser| switch (loser) {
            .response => |result| if (result) |response| {
                allocator.free(response.body);
            } else |_| {},
            .interrupted => {},
        };
        select.concurrent(.interrupted, monitor, .{ self, deadline_ms, token }) catch return error.Unavailable;
        select.concurrent(.response, runTransport, .{ self, token, transport, context, allocator, url }) catch
            return error.Unavailable;
        return switch (select.await() catch return error.Cancelled) {
            .response => |response| response,
            .interrupted => |reason| reason,
        };
    }

    fn runTransport(
        self: *Client,
        token: ?*const Cancellation,
        transport: Transport,
        context: *anyopaque,
        allocator: Allocator,
        url: []const u8,
    ) Error!Response {
        {
            self.mutex.lock(self.io) catch return error.Cancelled;
            defer self.mutex.unlock(self.io);
            try self.checkLocked(token);
        }
        return transport(context, allocator, url);
    }

    fn monitor(self: *Client, deadline_ms: i64, token: ?*const Cancellation) Error {
        self.mutex.lock(self.io) catch return error.Cancelled;
        defer self.mutex.unlock(self.io);
        while (true) {
            self.checkLocked(token) catch |err| return err;
            if (self.nowMs() >= deadline_ms) return error.Timeout;
            self.waitLocked(deadline_ms, token) catch |err| return err;
        }
    }

    fn httpGet(context: *anyopaque, allocator: Allocator, url: []const u8) Error!Response {
        const self: *Client = @ptrCast(@alignCast(context));
        const uri = std.Uri.parse(url) catch return error.InvalidInput;
        var request = self.http.request(.GET, uri, .{
            .keep_alive = false,
            .redirect_behavior = .unhandled,
            .headers = .{
                .user_agent = .{ .override = user_agent },
                .accept_encoding = .{ .override = "identity" },
            },
            .extra_headers = &.{.{ .name = "Accept", .value = "application/json" }},
        }) catch |err| return networkError(err);
        defer request.deinit();
        request.sendBodiless() catch return error.Unavailable;
        var response = request.receiveHead(&.{}) catch |err| return networkError(err);
        var result: Response = .{ .status = @backingInt(response.head.status) };
        var headers = response.head.iterateHeaders();
        while (headers.next()) |header| {
            if (std.ascii.eqlIgnoreCase(header.name, "Retry-After"))
                result.retry_after_seconds = std.fmt.parseInt(u32, header.value, 10) catch null;
        }
        // Initialize the body reader even on rejection so request.deinit()
        // can close immediately instead of trying to drain a slow error page.
        const content_length = response.head.content_length;
        const encoding = response.head.content_encoding;
        var transfer_buffer: [64]u8 = undefined;
        const reader = response.reader(&transfer_buffer);
        if (result.status != 200 and result.status != 400) return result;
        if (encoding != .identity) return error.Unavailable;
        const limit = 4 * 1024 * 1024;
        if (content_length) |length| if (length > limit) return error.ResponseTooLarge;
        result.body = reader.allocRemaining(allocator, .limited(limit)) catch |err| switch (err) {
            error.ReadFailed => return networkError(response.bodyErr() orelse error.ReadFailed),
            error.StreamTooLong => return error.ResponseTooLarge,
            error.OutOfMemory => return error.OutOfMemory,
        };
        return result;
    }

    fn networkError(err: anyerror) Error {
        return switch (err) {
            error.Canceled => error.Cancelled,
            error.Timeout, error.ConnectionTimedOut => error.Timeout,
            error.OutOfMemory => error.OutOfMemory,
            else => error.Unavailable,
        };
    }
};

const FakeTransport = struct {
    calls: std.atomic.Value(usize) = .init(0),
    started: Io.Event = .unset,
    finished: Io.Event = .unset,
    block: bool = false,
    status: u16 = 200,

    fn send(context: *anyopaque, allocator: Allocator, url: []const u8) Error!Response {
        const self: *FakeTransport = @ptrCast(@alignCast(context));
        _ = self.calls.fetchAdd(1, .monotonic);
        self.started.set(std.testing.io);
        defer self.finished.set(std.testing.io);
        if (self.block) {
            var blocked: Io.Event = .unset;
            blocked.wait(std.testing.io) catch return error.Cancelled;
        }
        return .{
            .status = self.status,
            .retry_after_seconds = 45,
            .body = try allocator.dupe(u8, url),
        };
    }

    fn request(client: *Client, fake: *FakeTransport, token: ?*const Cancellation) Error!Response {
        return client.getWith(std.testing.allocator, .overpass, "fixture", token, send, fake);
    }
};

test "offline gate, cache hit and retry-after need zero transport calls" {
    const testing = std.testing;
    const allocator = testing.allocator;
    var client = Client.init(allocator, testing.io, .{ .offline_only = true });
    defer client.deinit();
    var fake: FakeTransport = .{};
    try testing.expectError(error.Offline, FakeTransport.request(&client, &fake, null));
    try testing.expectEqual(@as(usize, 0), fake.calls.load(.monotonic));

    client.setOffline(false);
    const reply = try FakeTransport.request(&client, &fake, null);
    defer allocator.free(reply.body);
    client.cacheSuccess(.overpass, "fixture", reply);
    const cached = try FakeTransport.request(&client, &fake, null);
    defer allocator.free(cached.body);
    try testing.expect(cached.from_cache);
    try testing.expectEqualStrings(reply.body, cached.body);
    const state = &client.states[@backingInt(Service.overpass)];
    try testing.expect(state.next_ms > client.nowMs());
    try testing.expectEqual(@as(usize, 1), fake.calls.load(.monotonic));

    client.clearCache();
    state.next_ms = client.nowMs();
    fake.status = 429;
    try testing.expectError(error.RateLimited, FakeTransport.request(&client, &fake, null));
    try testing.expect(state.retry_ms >= client.nowMs() + 43_000);
    try testing.expectError(error.RateLimited, FakeTransport.request(&client, &fake, null));
    try testing.expectEqual(@as(usize, 2), fake.calls.load(.monotonic));
}

test "deadline cancels stalled transport and applies backoff" {
    const testing = std.testing;
    var client = Client.init(testing.allocator, testing.io, .{ .overpass_timeout_ms = 100 });
    defer client.deinit();
    var fake: FakeTransport = .{ .block = true };
    try testing.expectError(error.Timeout, FakeTransport.request(&client, &fake, null));
    try testing.expectEqual(@as(usize, 0), client.active);
    const before = fake.calls.load(.monotonic);
    try testing.expectError(error.Timeout, FakeTransport.request(&client, &fake, null));
    try testing.expectEqual(before, fake.calls.load(.monotonic));
}

test "explicit cancellation joins the interrupted transport" {
    const testing = std.testing;
    var client = Client.init(testing.allocator, testing.io, .{});
    defer client.deinit();
    var fake: FakeTransport = .{ .block = true };
    var token: Cancellation = .{};
    var task = try testing.io.concurrent(FakeTransport.request, .{ &client, &fake, &token });
    defer if (task.cancel(testing.io)) |reply| {
        testing.allocator.free(reply.body);
    } else |_| {};
    try fake.started.wait(testing.io);
    token.cancel();
    try testing.expectError(error.Cancelled, task.await(testing.io));
    try testing.expect(fake.finished.isSet());
    try testing.expectEqual(@as(usize, 0), client.active);
    try testing.expectError(error.Cancelled, FakeTransport.request(&client, &fake, &token));
    try testing.expectEqual(@as(usize, 1), fake.calls.load(.monotonic));
}

test "offline switch joins an admitted request and blocks future admission" {
    const testing = std.testing;
    var client = Client.init(testing.allocator, testing.io, .{});
    defer client.deinit();
    var fake: FakeTransport = .{ .block = true };
    var task = try testing.io.concurrent(FakeTransport.request, .{ &client, &fake, null });
    defer if (task.cancel(testing.io)) |reply| {
        testing.allocator.free(reply.body);
    } else |_| {};
    try fake.started.wait(testing.io);
    client.setOffline(true);
    try testing.expect(fake.finished.isSet());
    try testing.expectError(error.Offline, task.await(testing.io));
    try testing.expectEqual(@as(usize, 0), client.active);
    try testing.expectError(error.Offline, FakeTransport.request(&client, &fake, null));
    try testing.expectEqual(@as(usize, 1), fake.calls.load(.monotonic));
}
