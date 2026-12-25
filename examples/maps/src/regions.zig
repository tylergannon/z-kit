//! Offline region packs. Each region is packed in several strips, and every strip
//! is its own submission to one `MultiAction`, so regions download side by side,
//! each with its own progress, and one can be cancelled without touching the rest.
//!
//! The app is offline, so a "download" here packs that part of the bundled map
//! on a worker thread. `Config.region_delay_ms` adds a wait per strip so the
//! progress can be seen.
//!
//! Event handlers write one input, `wanted`. A watch turns that into dispatches
//! and removals; `status` is derived from the submissions themselves.
const std = @import("std");
const g = @import("reactive_graph");
const geo = @import("geo.zig");
const mapdata = @import("mapdata.zig");
const Map = mapdata.Map;

pub const Region = struct {
    name: []const u8,
    blurb: []const u8,
    south: f64,
    west: f64,
    north: f64,
    east: f64,
};

pub const list = [_]Region{
    .{ .name = "Pearl District", .blurb = "North of Burnside, west of Broadway", .south = 45.5230, .west = -122.6880, .north = 45.5300, .east = -122.6790 },
    .{ .name = "Old Town Chinatown", .blurb = "North of Burnside, Broadway to the river", .south = 45.5230, .west = -122.6790, .north = 45.5300, .east = -122.6660 },
    .{ .name = "Downtown Core", .blurb = "South of Burnside, around Pioneer Square", .south = 45.5150, .west = -122.6880, .north = 45.5230, .east = -122.6740 },
    .{ .name = "Waterfront", .blurb = "South of Burnside, 3rd Avenue to the river", .south = 45.5150, .west = -122.6740, .north = 45.5230, .east = -122.6660 },
};
pub const count = list.len;
/// Strips per region: the unit of progress.
pub const strips = 6;

/// What one worker job is handed.
pub const Strip = struct {
    map: *const Map,
    rect: geo.Rect,
    delay_ms: u32,
};

pub const Pack = struct {
    places: u32 = 0,
    streets: u32 = 0,
    shapes: u32 = 0,
    bytes: u32 = 0,

    fn add(a: *Pack, b: Pack) void {
        a.places += b.places;
        a.streets += b.streets;
        a.shapes += b.shapes;
        a.bytes += b.bytes;
    }
};

const Jobs = g.MultiAction(Strip, Pack);

/// The input: whether a region should be on this device. `serial` changes with
/// every new request, so "download again" is a different value from "still wanted".
pub const Want = struct { on: bool = false, serial: u16 = 0 };

pub const Status = union(enum) {
    none,
    loading: struct { done: u8, total: u8 },
    ready: Pack,
    failed,
};

pub const Regions = struct {
    map: *const Map,
    delay_ms: u32,
    jobs: Jobs,
    wanted: g.RwSignal([count]Want),
    status: [count]g.Memo(Status),
    /// At least one region is ready or failed, so "Clear finished" has something to do.
    any_finished: g.Memo(bool),
    /// How many regions are packing right now.
    busy: g.Memo(u8),
    /// Regions whose parts could not all be started. Written only by `sync`.
    refused: g.RwSignal([count]bool),
    slots: [count]Slot,
    /// What the watch last asked the MultiAction for. Touched only by `sync`.
    have: [count]Want = @splat(.{}),
    subs: [count][strips]?Jobs.Submission = @splat(@splat(null)),

    const Slot = struct { regions: *Regions, index: u8 };

    /// `regions` must stay at this address.
    pub fn init(regions: *Regions, owner: g.Owner, worker: *g.Worker, map: *const Map, delay_ms: u32) !void {
        regions.* = .{
            .map = map,
            .delay_ms = delay_ms,
            .jobs = try .new(owner, worker, pack),
            .wanted = try .new(owner, @splat(.{})),
            .refused = try .new(owner, @splat(false)),
            .status = undefined,
            .any_finished = undefined,
            .busy = undefined,
            .slots = undefined,
        };
        for (&regions.slots, &regions.status, 0..) |*slot, *status, i| {
            slot.* = .{ .regions = regions, .index = @intCast(i) };
            status.* = try .new(owner, slot, computeStatus);
        }
        regions.any_finished = try .new(owner, regions, computeAnyFinished);
        regions.busy = try .new(owner, regions, computeBusy);
        // Immediate, so a request made before the first turn of the loop is not missed.
        _ = try g.watch(owner, regions, wantedOf, sync, true);
    }

    fn wantedOf(regions: *Regions) anyerror![count]Want {
        return regions.wanted.get();
    }

    /// Makes the MultiAction's history match `wanted`: retire the strips of a
    /// region that is no longer wanted (which cancels the unfinished ones and
    /// frees the finished ones), and dispatch the strips of a newly wanted one.
    fn sync(regions: *Regions, wanted: [count]Want, _: ?[count]Want) anyerror!void {
        for (wanted, &regions.have, &regions.subs, 0..) |want, *have, *subs, i| {
            if (std.meta.eql(want, have.*)) continue;
            // No read guard on the history is held here, so a removal cannot be refused.
            for (subs) |*slot| {
                if (slot.*) |sub| _ = try regions.jobs.remove(sub);
                slot.* = null;
            }
            have.* = want;
            var refused = false;
            if (want.on) {
                const whole = regions.rect(i);
                const step = (whole.x1 - whole.x0) / strips;
                for (subs, 0..) |*slot, n| {
                    const x0 = whole.x0 + step * @as(f32, @floatFromInt(n));
                    slot.* = regions.jobs.dispatch(.{
                        .map = regions.map,
                        .rect = .{ .x0 = x0, .y0 = whole.y0, .x1 = x0 + step, .y1 = whole.y1 },
                        .delay_ms = regions.delay_ms,
                    }) catch |err| switch (err) {
                        error.Disposed => return err,
                        else => {
                            refused = true;
                            break;
                        },
                    };
                }
                // A pack that cannot start whole does not start at all: the parts that
                // did get going are retired, and the region shows as failed, to try again.
                if (refused) for (subs) |*slot| {
                    if (slot.*) |sub| _ = try regions.jobs.remove(sub);
                    slot.* = null;
                };
            }
            if ((try regions.refused.getUntracked())[i] != refused) {
                var guard = try regions.refused.write();
                defer guard.deinit();
                guard.value[i] = refused;
                try guard.commit();
            }
        }
    }

    pub fn rect(regions: *const Regions, index: usize) geo.Rect {
        const region = list[index];
        const a = regions.map.fromLatLon(.{ .lat = region.north, .lon = region.west });
        const b = regions.map.fromLatLon(.{ .lat = region.south, .lon = region.east });
        return .{ .x0 = a.x, .y0 = a.y, .x1 = b.x, .y1 = b.y };
    }

    fn computeStatus(slot: *Slot) anyerror!Status {
        const regions = slot.regions;
        const want = (try regions.wanted.get())[slot.index];
        if (!want.on) return .none;
        const refused = (try regions.refused.get())[slot.index];
        // Tracks the history, so this runs again once the strips are dispatched.
        {
            var history = try regions.jobs.submissions.read();
            history.deinit();
        }
        if (!std.meta.eql(want, regions.have[slot.index])) return .{ .loading = .{ .done = 0, .total = strips } };
        if (refused) return .failed;
        var done: u8 = 0;
        var total: Pack = .{};
        var failed = false;
        for (regions.subs[slot.index]) |maybe| {
            const sub = maybe orelse continue;
            if (try sub.pending.get()) continue;
            var value = try sub.value.read();
            defer value.deinit();
            const outcome = value.value.* orelse continue;
            switch (outcome) {
                .ok => |piece| {
                    done += 1;
                    total.add(piece);
                },
                .err => failed = true,
            }
        }
        if (failed) return .failed;
        if (done == strips) return .{ .ready = total };
        return .{ .loading = .{ .done = done, .total = strips } };
    }

    fn computeBusy(regions: *Regions) anyerror!u8 {
        var n: u8 = 0;
        for (regions.status) |status| {
            if (try status.get() == .loading) n += 1;
        }
        return n;
    }

    fn computeAnyFinished(regions: *Regions) anyerror!bool {
        for (regions.status) |status| switch (try status.get()) {
            .ready, .failed => return true,
            else => {},
        };
        return false;
    }

    // ---- inputs: what event handlers may call ----

    /// Starts, or starts again, packing a region.
    pub fn download(regions: *Regions, index: usize) !void {
        var guard = try regions.wanted.write();
        defer guard.deinit();
        guard.value[index] = .{ .on = true, .serial = guard.value[index].serial +% 1 };
        try guard.commit();
    }

    /// Cancels a region that is still packing, or removes one that is on the device.
    pub fn remove(regions: *Regions, index: usize) !void {
        var guard = try regions.wanted.write();
        defer guard.deinit();
        if (!guard.value[index].on) return;
        guard.value[index].on = false;
        try guard.commit();
    }

    /// Drops every region that is ready or failed. Ones still packing carry on.
    pub fn clearFinished(regions: *Regions) !void {
        var finished: [count]bool = undefined;
        for (regions.status, &finished) |status, *flag| flag.* = switch (try status.getUntracked()) {
            .ready, .failed => true,
            else => false,
        };
        var guard = try regions.wanted.write();
        defer guard.deinit();
        for (&guard.value.*, finished) |*want, flag| {
            if (flag) want.on = false;
        }
        try guard.commit();
    }
};

/// The worker side: measure what the strip holds, as the pack would store it.
fn pack(control: g.Control, strip: *const Strip) anyerror!Pack {
    var waited: u32 = 0;
    while (waited < strip.delay_ms) : (waited += 10) {
        try control.check();
        try control.io.sleep(.fromMilliseconds(@min(10, strip.delay_ms - waited)), .awake);
    }
    const map = strip.map;
    var out: Pack = .{};
    for (map.places) |place| {
        if (!strip.rect.contains(place.at)) continue;
        out.places += 1;
        out.bytes += @intCast(24 + place.name.len + place.street.len + place.hours.len + place.website.len + place.phone.len);
    }
    try control.check();
    for (map.lines) |line| {
        const inside = pointsInside(strip.rect, line.points);
        if (inside == 0) continue;
        out.streets += 1;
        out.bytes += @intCast(8 + line.name.len + inside * 8);
    }
    try control.check();
    for (map.areas) |area| {
        var inside: usize = 0;
        for (area.rings) |ring| inside += pointsInside(strip.rect, ring);
        if (inside == 0) continue;
        out.shapes += 1;
        out.bytes += @intCast(8 + area.name.len + inside * 8);
    }
    return out;
}

fn pointsInside(rect: geo.Rect, points: []const geo.Point) usize {
    var n: usize = 0;
    for (points) |p| n += @intFromBool(rect.contains(p));
    return n;
}

const testing = @import("testing.zig");
const t = std.testing;

test "regions pack side by side, cancel alone, and clearing keeps the history bounded" {
    var map = try Map.load(t.allocator, Map.embedded);
    defer map.deinit();
    var host: testing.Host = undefined;
    host.init();
    defer host.deinit();
    const owner = try g.Owner.new(&host.rt);
    defer owner.deinit();
    var regions: Regions = undefined;
    try regions.init(owner, &host.worker, &map, 5);

    try regions.download(0);
    try regions.download(1);
    try host.turn();
    try t.expect(try regions.status[0].get() == .loading);
    try t.expect(try regions.status[1].get() == .loading);
    try t.expect(try regions.status[2].get() == .none);
    // Cancel one mid-way: the other still finishes.
    try regions.remove(1);
    try host.settle();
    try t.expect(try regions.status[1].get() == .none);
    const ready = try regions.status[0].get();
    try t.expect(ready == .ready and ready.ready.places > 20 and ready.ready.streets > 20 and ready.ready.bytes > 1000);
    try t.expect(try regions.any_finished.get());

    // Clearing retires the finished strips: the history is empty again.
    try regions.clearFinished();
    try host.settle();
    try t.expect(try regions.status[0].get() == .none);
    try t.expect(!try regions.any_finished.get());
    {
        var history = try regions.jobs.submissions.read();
        defer history.deinit();
        try t.expectEqual(0, history.value.slice().len);
    }

    // Many rounds do not grow the graph: every round retires what it made.
    try regions.download(2);
    try host.settle();
    try regions.clearFinished();
    try host.settle();
    const nodes = host.rt.stats.nodes;
    const owners = host.rt.stats.owners;
    for (0..20) |_| {
        try regions.download(2);
        try regions.download(3);
        try host.settle();
        try regions.clearFinished();
        try host.settle();
    }
    try t.expectEqual(nodes, host.rt.stats.nodes);
    try t.expectEqual(owners, host.rt.stats.owners);
}

test "a pack whose parts cannot all start fails whole, and can be tried again" {
    var map = try Map.load(t.allocator, Map.embedded);
    defer map.deinit();
    var host: testing.Host = undefined;
    host.init();
    defer host.deinit();
    const owner = try g.Owner.new(&host.rt);
    defer owner.deinit();
    var regions: Regions = undefined;
    try regions.init(owner, &host.worker, &map, 5);
    try host.settle();

    // The worker runs out of memory part-way through starting the six parts.
    host.flaky.left.store(2, .monotonic);
    try regions.download(0);
    try regions.download(1);
    try host.turn();
    host.flaky.left.store(std.math.maxInt(i64), .monotonic);
    try host.settle();
    try t.expect(try regions.status[0].get() == .failed);
    try t.expect(try regions.status[1].get() == .failed);
    try t.expectEqual(0, host.worker.count);
    {
        var history = try regions.jobs.submissions.read();
        defer history.deinit();
        try t.expectEqual(0, history.value.slice().len);
    }
    // Another region is not held up, and Try Again works.
    try regions.download(2);
    try regions.download(0);
    try host.settle();
    try t.expect(try regions.status[2].get() == .ready);
    try t.expect(try regions.status[0].get() == .ready);
    try t.expect(try regions.status[1].get() == .failed);
}
