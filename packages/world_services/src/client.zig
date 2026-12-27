const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const Error = Allocator.Error || Io.Cancelable || error{
    Offline,
    Timeout,
    RateLimited,
    Unavailable,
    InvalidInput,
    InvalidResponse,
    ResponseTooLarge,
    NoRoute,
};

/// A borrowed flag must stay alive until the service call returns.
pub const CancelFlag = std.atomic.Value(bool);

/// Optional owner for callers that do not already have a cancellation flag.
pub const Cancellation = struct {
    flag: CancelFlag = .init(false),

    pub fn cancel(self: *Cancellation) void {
        self.flag.store(true, .release);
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

        /// Endpoint strings are borrowed for the lifetime of the client.
        /// Photon appends /api/ or /reverse to this base URL.
        photon_url: []const u8 = "https://photon.komoot.io",
        /// Full interpreter URL, with the query parameters added by the client.
        overpass_url: []const u8 = "https://overpass-api.de/api/interpreter",
        /// Route prefixes through the profile segment. The selected routing
        /// graph comes from the OSRM deployment, independent of the path token.
        osrm_driving_url: []const u8 = "https://router.project-osrm.org/route/v1/driving",
        osrm_walking_url: []const u8 = "https://routing.openstreetmap.de/routed-foot/route/v1/driving",
        osrm_cycling_url: []const u8 = "https://routing.openstreetmap.de/routed-bike/route/v1/driving",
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

    /// Serialize calls on a worker. Turning offline cancels and joins admitted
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

    fn checkLocked(self: *const Client, token: ?*const CancelFlag) Error!void {
        if (self.offline_only) return error.Offline;
        try self.checkCancellation(token);
    }

    pub fn checkCancellation(self: *const Client, token: ?*const CancelFlag) Io.Cancelable!void {
        if (token) |flag| if (flag.load(.acquire)) return error.Canceled;
        try self.io.checkCancel();
    }

    /// Used by the service modules. Response bytes belong to the supplied
    /// request allocator. The client keeps its own size-capped cache copies.
    pub fn get(self: *Client, allocator: Allocator, service: Service, url: []const u8, token: ?*const CancelFlag) Error!Response {
        return self.getWith(allocator, service, url, token, httpGet, self);
    }

    fn getWith(
        self: *Client,
        allocator: Allocator,
        service: Service,
        url: []const u8,
        token: ?*const CancelFlag,
        transport: Transport,
        context: *anyopaque,
    ) Error!Response {
        const deadline = self.nowMs() + @max(1, if (service == .overpass)
            self.options.overpass_timeout_ms
        else
            self.options.timeout_ms);
        try self.mutex.lock(self.io);
        const state = &self.states[@backingInt(service)];
        var waited_for_admission = false;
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
                waited_for_admission = true;
                try self.waitLocked(wake, token);
            }
        }

        const outcome = self.fetchWithRetry(allocator, service, url, deadline, token, transport, context);
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        defer {
            const spacing: i64 = if (service == .overpass) 2_000 else 1_000;
            state.next_ms = @max(state.next_ms, self.nowMs() + spacing);
            state.busy = false;
            self.active -= 1;
            self.changed.broadcast(self.io);
        }
        const response = outcome catch |err| {
            try self.checkLocked(token);
            // A queued caller gets only the time left in its request budget.
            // A deadline reached with that shorter budget isn't a service failure.
            if (err == error.Unavailable or err == error.InvalidResponse or
                (err == error.Timeout and !waited_for_admission))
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

    fn waitLocked(self: *Client, until_ms: i64, token: ?*const CancelFlag) Io.Cancelable!void {
        const wake = if (token != null) @min(until_ms, self.nowMs() + 40) else until_ms;
        self.changed.waitTimeout(self.io, &self.mutex, .{ .deadline = .{
            .raw = .{ .nanoseconds = @as(i96, wake) * std.time.ns_per_ms },
            .clock = .awake,
        } }) catch |err| switch (err) {
            error.Timeout => {},
            error.Canceled => return error.Canceled,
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

    fn fetchWithRetry(
        self: *Client,
        allocator: Allocator,
        service: Service,
        url: []const u8,
        deadline_ms: i64,
        token: ?*const CancelFlag,
        transport: Transport,
        context: *anyopaque,
    ) Error!Response {
        const response = try self.fetchBounded(allocator, url, deadline_ms, token, transport, context);
        if (service != .overpass or (response.status != 502 and response.status != 504)) return response;

        const retry_after_ms = @as(i64, response.retry_after_seconds orelse 0) * std.time.ms_per_s;
        const retry_at = self.nowMs() + @max(1_500, retry_after_ms);
        if (retry_at >= deadline_ms) return response;
        allocator.free(response.body);

        // Keep the service slot across the pause so competing requests cannot
        // send before Retry-After. Offline changes can still wake this waiter.
        {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            const state = &self.states[@backingInt(Service.overpass)];
            state.next_ms = @max(state.next_ms, retry_at);
            while (true) {
                try self.checkLocked(token);
                const now = self.nowMs();
                if (now >= deadline_ms) return error.Timeout;
                if (now >= retry_at) break;
                try self.waitLocked(retry_at, token);
            }
        }
        return self.fetchBounded(allocator, url, deadline_ms, token, transport, context);
    }

    fn fetchBounded(
        self: *Client,
        allocator: Allocator,
        url: []const u8,
        deadline_ms: i64,
        token: ?*const CancelFlag,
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
        select.concurrent(.response, runTransport, .{ self, deadline_ms, token, transport, context, allocator, url }) catch
            return error.Unavailable;
        return switch (try select.await()) {
            .response => |response| response,
            .interrupted => |reason| reason,
        };
    }

    fn runTransport(
        self: *Client,
        deadline_ms: i64,
        token: ?*const CancelFlag,
        transport: Transport,
        context: *anyopaque,
        allocator: Allocator,
        url: []const u8,
    ) Error!Response {
        {
            try self.mutex.lock(self.io);
            defer self.mutex.unlock(self.io);
            try self.checkLocked(token);
            if (self.nowMs() >= deadline_ms) return error.Timeout;
        }
        return transport(context, allocator, url);
    }

    fn monitor(self: *Client, deadline_ms: i64, token: ?*const CancelFlag) Error {
        self.mutex.lock(self.io) catch |err| return err;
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
        const transfer = response.head.transfer_encoding;
        var transfer_buffer: [64]u8 = undefined;
        const reader = response.reader(&transfer_buffer);
        if (result.status != 200 and result.status != 400) return result;
        if (encoding != .identity) return error.Unavailable;
        if (transfer == .chunked and content_length != null) return error.InvalidResponse;
        result.body = try readResponseBody(allocator, reader, content_length);
        return result;
    }

    fn readResponseBody(allocator: Allocator, reader: *Io.Reader, content_length: ?u64) Error![]u8 {
        const limit = 4 * 1024 * 1024;
        if (content_length) |length| if (length > limit) return error.ResponseTooLarge;
        const body = reader.allocRemaining(allocator, .limited(limit)) catch |err| switch (err) {
            error.ReadFailed => return error.Unavailable,
            error.StreamTooLong => return error.ResponseTooLarge,
            error.OutOfMemory => return error.OutOfMemory,
        };
        errdefer allocator.free(body);
        // The std HTTP reader can return EOF before Content-Length is satisfied.
        if (content_length) |length| if (body.len != length) return error.InvalidResponse;
        return body;
    }

    fn networkError(err: anyerror) Error {
        return switch (err) {
            error.Canceled, error.OutOfMemory => |known| known,
            error.Timeout, error.ConnectionTimedOut => error.Timeout,
            else => error.Unavailable,
        };
    }
};

test "an early EOF rejects a JSON body shorter than Content-Length" {
    const testing = std.testing;
    const json = "{\"features\":[]}";
    for ([_]usize{ json.len, json.len + 100 }) |length| {
        var source: Io.Reader = .fixed(json);
        var http: std.http.Reader = .{
            .in = &source,
            .state = .received_head,
            .interface = undefined,
            .max_head_len = 4096,
            .side = .response,
        };
        var buffer: [64]u8 = undefined;
        const reader = http.bodyReader(&buffer, .none, length);
        const result = Client.readResponseBody(testing.allocator, reader, length);
        if (length == json.len) {
            const body = try result;
            defer testing.allocator.free(body);
            try testing.expectEqualStrings(json, body);
        } else {
            try testing.expectError(error.InvalidResponse, result);
        }
    }
}

const FakeTransport = struct {
    calls: std.atomic.Value(usize) = .init(0),
    started: Io.Event = .unset,
    finished: Io.Event = .unset,
    block: bool = false,
    block_retry: bool = false,
    status: u16 = 200,
    retry_status: ?u16 = null,
    retry_after_seconds: ?u32 = 45,
    failure: ?Error = null,
    service: Service = .overpass,

    fn send(context: *anyopaque, allocator: Allocator, url: []const u8) Error!Response {
        const self: *FakeTransport = @ptrCast(@alignCast(context));
        const call = self.calls.fetchAdd(1, .monotonic);
        self.started.set(std.testing.io);
        defer self.finished.set(std.testing.io);
        if (self.block or (call == 1 and self.block_retry)) {
            var blocked: Io.Event = .unset;
            try blocked.wait(std.testing.io);
        }
        if (self.failure) |err| return err;
        return .{
            .status = if (call == 0) self.status else self.retry_status orelse self.status,
            .retry_after_seconds = self.retry_after_seconds,
            .body = try allocator.dupe(u8, url),
        };
    }

    fn request(client: *Client, fake: *FakeTransport, token: ?*const CancelFlag) Error!Response {
        return client.getWith(std.testing.allocator, fake.service, "fixture", token, send, fake);
    }

    fn waitForRetryPause(client: *Client) !void {
        const deadline = client.nowMs() + 1_000;
        while (client.nowMs() < deadline) {
            {
                try client.mutex.lock(client.io);
                defer client.mutex.unlock(client.io);
                const state = &client.states[@backingInt(Service.overpass)];
                if (state.busy and state.next_ms > client.nowMs()) return;
            }
            try client.io.sleep(.fromMilliseconds(1), .awake);
        }
        return error.NoRetryPause;
    }
};

test "Overpass retries a gateway failure once after the polite pause" {
    const testing = std.testing;
    for ([_]u16{ 502, 504 }) |status| {
        var client = Client.init(testing.allocator, testing.io, .{});
        defer client.deinit();
        var fake: FakeTransport = .{ .status = status, .retry_status = 200, .retry_after_seconds = null };
        const start = client.nowMs();
        const response = try FakeTransport.request(&client, &fake, null);
        defer testing.allocator.free(response.body);
        try testing.expectEqual(@as(u16, 200), response.status);
        try testing.expectEqual(@as(usize, 2), fake.calls.load(.monotonic));
        try testing.expect(client.nowMs() - start >= 1_500);
        try testing.expectEqual(@as(usize, 0), client.active);
    }
}

test "a persistent Overpass gateway failure stops after its retry and enters backoff" {
    const testing = std.testing;
    var client = Client.init(testing.allocator, testing.io, .{});
    defer client.deinit();
    var fake: FakeTransport = .{ .status = 502, .retry_after_seconds = null };
    try testing.expectError(error.Unavailable, FakeTransport.request(&client, &fake, null));
    try testing.expectError(error.Unavailable, FakeTransport.request(&client, &fake, null));
    try testing.expectEqual(@as(usize, 2), fake.calls.load(.monotonic));
}

test "the Overpass retry shares the first attempt's deadline" {
    const testing = std.testing;
    const budget_ms = 2_000;
    var client = Client.init(testing.allocator, testing.io, .{ .overpass_timeout_ms = budget_ms });
    defer client.deinit();
    var fake: FakeTransport = .{ .status = 502, .retry_after_seconds = null, .block_retry = true };
    const start = client.nowMs();
    try testing.expectError(error.Timeout, FakeTransport.request(&client, &fake, null));
    try testing.expect(client.nowMs() - start < budget_ms + 1_000);
    try testing.expectEqual(@as(usize, 2), fake.calls.load(.monotonic));
    try testing.expectEqual(@as(usize, 0), client.active);
}

test "an Overpass Retry-After outside the deadline prevents the automatic retry" {
    const testing = std.testing;
    var client = Client.init(testing.allocator, testing.io, .{});
    defer client.deinit();
    var fake: FakeTransport = .{ .status = 504, .retry_after_seconds = 30 };
    const start = client.nowMs();
    try testing.expectError(error.Timeout, FakeTransport.request(&client, &fake, null));
    try testing.expectEqual(@as(usize, 1), fake.calls.load(.monotonic));
    try testing.expect(client.states[@backingInt(Service.overpass)].retry_ms >= start + 30_000);
}

test "rate limits, invalid responses, and other services bypass the Overpass retry" {
    const testing = std.testing;
    const cases = [_]struct { fake: FakeTransport, expected: Error }{
        .{ .fake = .{ .status = 429, .retry_after_seconds = null }, .expected = error.RateLimited },
        .{ .fake = .{ .failure = error.InvalidResponse }, .expected = error.InvalidResponse },
        .{ .fake = .{ .service = .photon, .status = 502, .retry_after_seconds = null }, .expected = error.Unavailable },
    };
    for (cases) |case| {
        var client = Client.init(testing.allocator, testing.io, .{});
        defer client.deinit();
        var fake = case.fake;
        try testing.expectError(case.expected, FakeTransport.request(&client, &fake, null));
        try testing.expectEqual(@as(usize, 1), fake.calls.load(.monotonic));
    }
}

test "borrowed cancellation and offline mode interrupt the Overpass retry pause" {
    const testing = std.testing;
    for ([_]bool{ false, true }) |offline| {
        var client = Client.init(testing.allocator, testing.io, .{});
        defer client.deinit();
        var fake: FakeTransport = .{ .status = 502, .retry_after_seconds = null };
        var flag = CancelFlag.init(false);
        var task = try testing.io.concurrent(FakeTransport.request, .{ &client, &fake, if (offline) null else &flag });
        defer if (task.cancel(testing.io)) |response| {
            testing.allocator.free(response.body);
        } else |_| {};
        try FakeTransport.waitForRetryPause(&client);
        const interrupted_at = client.nowMs();
        if (offline) client.setOffline(true) else flag.store(true, .monotonic);
        try testing.expectError(if (offline) error.Offline else error.Canceled, task.await(testing.io));
        try testing.expect(client.nowMs() - interrupted_at < 1_000);
        try testing.expectEqual(@as(usize, 1), fake.calls.load(.monotonic));
        try testing.expectEqual(@as(usize, 0), client.active);
    }
}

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

test "a queued caller's shorter deadline does not enter transport backoff" {
    const testing = std.testing;
    var client = Client.init(testing.allocator, testing.io, .{ .timeout_ms = 400 });
    defer client.deinit();
    var fake: FakeTransport = .{ .block = true, .service = .photon };
    const state = &client.states[@backingInt(Service.photon)];
    state.next_ms = client.nowMs() + 100;
    try testing.expectError(error.Timeout, FakeTransport.request(&client, &fake, null));
    try testing.expect(fake.finished.isSet());
    try testing.expectEqual(@as(u4, 0), state.failures);
    try testing.expect(state.retry_ms <= client.nowMs());
}

test "a borrowed worker flag cancels a request waiting for admission" {
    const testing = std.testing;
    var client = Client.init(testing.allocator, testing.io, .{});
    defer client.deinit();
    var fake: FakeTransport = .{ .service = .photon };
    var flag = std.atomic.Value(bool).init(false);
    client.states[@backingInt(Service.photon)].next_ms = client.nowMs() + 8_000;
    var task = try testing.io.concurrent(FakeTransport.request, .{ &client, &fake, &flag });
    defer if (task.cancel(testing.io)) |reply| {
        testing.allocator.free(reply.body);
    } else |_| {};
    // Wait until the worker parks on admission before changing its flag.
    const wait_deadline = client.nowMs() + 2_000;
    while (client.changed.state.load(.monotonic).waiters == 0) {
        if (client.nowMs() >= wait_deadline) return error.WorkerNotWaiting;
        try testing.io.sleep(.fromMilliseconds(1), .awake);
    }
    const canceled_at = client.nowMs();
    flag.store(true, .monotonic);
    try testing.expectError(error.Canceled, task.await(testing.io));
    try testing.expect(client.nowMs() - canceled_at < 2_000);
    try testing.expectEqual(@as(usize, 0), fake.calls.load(.monotonic));
    try testing.expectEqual(@as(usize, 0), client.active);
}

test "a borrowed worker flag cancels and joins an active transport" {
    const testing = std.testing;
    var client = Client.init(testing.allocator, testing.io, .{});
    defer client.deinit();
    var fake: FakeTransport = .{ .block = true, .service = .photon };
    var flag = std.atomic.Value(bool).init(false);
    var task = try testing.io.concurrent(FakeTransport.request, .{ &client, &fake, &flag });
    defer if (task.cancel(testing.io)) |reply| {
        testing.allocator.free(reply.body);
    } else |_| {};
    try fake.started.wait(testing.io);
    const canceled_at = client.nowMs();
    flag.store(true, .monotonic);
    try testing.expectError(error.Canceled, task.await(testing.io));
    try testing.expect(client.nowMs() - canceled_at < 2_000);
    try testing.expect(fake.finished.isSet());
    try testing.expectEqual(@as(usize, 0), client.active);
    try testing.expect(client.states[@backingInt(Service.photon)].retry_ms <= canceled_at);
    try testing.expectError(error.Canceled, FakeTransport.request(&client, &fake, &flag));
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
