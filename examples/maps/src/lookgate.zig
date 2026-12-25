//! One look on screen at a time.
//!
//! The user chooses a look (light or dark, and a map style) and the choice is
//! saved and acted on at once: the maps start drawing it. What the window
//! wears is a second value, `shown`, and everything that paints reads that
//! one: the window's colours, the Overview, the ground, the names. It changes
//! to the chosen look in a single write, once every map on screen says it can
//! show the new look whole, so no frame has the window in one look and a map
//! in the other, or a map in both.
//!
//! Nothing here polls. The gate looks again when the choice changes, when a
//! map says pictures arrived, when a map leaves, and once when the longest
//! wait is up.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const prefs = @import("prefs.zig");

const Look = prefs.Look;

pub const Gate = struct {
    want: g.Memo(Look),
    shown: g.RwSignal(Look),
    members: [max_members]?Member = @splat(null),
    /// The look being waited for, and since when.
    pending: ?Look = null,
    since: i64 = 0,
    timer: c.guint = 0,

    pub const max_members = 4;
    /// Longest a chosen look waits for the maps before it is shown anyway.
    pub const longest_wait = 3000 * std.time.us_per_ms;

    /// A map on screen. `ready` says whether it can show `look` whole now, or
    /// has nothing more to wait for. Called on the window's thread only.
    pub const Member = struct {
        ctx: *anyopaque,
        ready: *const fn (ctx: *anyopaque, look: Look, now: i64) bool,
    };

    /// `gate` must stay at this address until `deinit`. `shown` should start as the chosen look.
    pub fn start(gate: *Gate, owner: g.Owner, want: g.Memo(Look), shown: g.RwSignal(Look)) !void {
        gate.* = .{ .want = want, .shown = shown };
        _ = try g.watch(owner, gate, wanted, onWanted, true);
    }

    pub fn deinit(gate: *Gate) void {
        gate.rest();
    }

    fn wanted(gate: *Gate) anyerror!Look {
        return gate.want.get();
    }

    fn onWanted(gate: *Gate, _: Look, _: ?Look) anyerror!void {
        try gate.check();
    }

    pub fn join(gate: *Gate, member: Member) void {
        for (&gate.members) |*slot| if (slot.* == null) {
            slot.* = member;
            return;
        };
    }

    /// A map going away is no longer waited for: the others are asked again
    /// straight after, from the main loop rather than from inside its teardown.
    pub fn leave(gate: *Gate, ctx: *anyopaque) void {
        for (&gate.members) |*slot| if (slot.*) |member| {
            if (member.ctx == ctx) slot.* = null;
        };
        if (gate.pending != null) gate.arm(0);
    }

    /// Shows the chosen look if every map is ready for it, or the wait is over.
    pub fn check(gate: *Gate) !void {
        try gate.checkAt(c.g_get_monotonic_time());
    }

    fn checkAt(gate: *Gate, now: i64) !void {
        const want = try gate.want.getUntracked();
        if (std.meta.eql(want, try gate.shown.getUntracked())) {
            // Chosen and shown agree, or the user went back before the change was
            // ready: the look that was on its way is dropped and never shown.
            return gate.rest();
        }
        if (gate.pending == null or !std.meta.eql(gate.pending.?, want)) {
            gate.pending = want;
            gate.since = now;
            gate.arm(longest_wait);
        }
        if (now - gate.since < longest_wait) {
            for (gate.members) |slot| if (slot) |member| {
                if (!member.ready(member.ctx, want, now)) return;
            };
        }
        gate.rest();
        try gate.shown.set(want);
    }

    fn rest(gate: *Gate) void {
        gate.pending = null;
        if (gate.timer != 0) _ = c.g_source_remove(gate.timer);
        gate.timer = 0;
    }

    fn arm(gate: *Gate, wait_us: i64) void {
        if (gate.timer != 0) _ = c.g_source_remove(gate.timer);
        gate.timer = c.g_timeout_add(@intCast(@divTrunc(wait_us, 1000) + 1), onTimer, gate);
    }

    /// Removed in `rest`, so the gate is alive.
    fn onTimer(data: ?*anyopaque) callconv(.c) c.gboolean {
        const gate: *Gate = @ptrCast(@alignCast(data.?));
        gate.timer = 0;
        const now = c.g_get_monotonic_time();
        gate.checkAt(now) catch {};
        // Still waiting (this was the early look after a map left): the long stop stays armed.
        if (gate.pending != null and gate.timer == 0) gate.arm(@max(0, gate.since + longest_wait - now));
        return 0;
    }
};

const t = std.testing;

const Fake = struct {
    can: bool = false,
    asked: u32 = 0,

    fn ready(ctx: *anyopaque, _: Look, _: i64) bool {
        const fake: *Fake = @ptrCast(@alignCast(ctx));
        fake.asked += 1;
        return fake.can;
    }

    fn member(fake: *Fake) Gate.Member {
        return .{ .ctx = fake, .ready = ready };
    }
};

const Rig = struct {
    host: @import("testing.zig").Host,
    owner: g.Owner,
    chosen: prefs.Prefs,
    shown: g.RwSignal(Look),
    gate: Gate,

    fn init(rig: *Rig) !void {
        rig.host.init();
        rig.owner = try g.Owner.new(&rig.host.rt);
        try rig.chosen.init(rig.owner);
        rig.shown = try .new(rig.owner, try rig.chosen.look.getUntracked());
        try rig.gate.start(rig.owner, rig.chosen.look, rig.shown);
        try rig.host.settle();
    }

    fn deinit(rig: *Rig) void {
        rig.gate.deinit();
        rig.owner.deinit();
        rig.host.settle() catch {};
        rig.host.deinit();
    }

    fn dark(rig: *Rig) !bool {
        return (try rig.shown.getUntracked()).dark;
    }
};

test "the look on screen changes once, when every map is ready, and not before" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    var a: Fake = .{};
    var b: Fake = .{};
    rig.gate.join(a.member());
    rig.gate.join(b.member());

    try rig.chosen.theme.set(.dark);
    try rig.host.settle();
    // Chosen at once; shown not yet.
    try t.expect(try rig.chosen.dark.getUntracked());
    try t.expect(!try rig.dark());
    try t.expect(a.asked != 0);
    // One map ready is not enough, however often it says so.
    a.can = true;
    try rig.gate.check();
    try rig.gate.check();
    try t.expect(!try rig.dark());
    b.can = true;
    try rig.gate.check();
    try t.expect(try rig.dark());
    try t.expectEqual(null, rig.gate.pending);
    try t.expectEqual(0, rig.gate.timer);
}

test "going back before the change is ready shows nothing of the abandoned look" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    var a: Fake = .{};
    rig.gate.join(a.member());
    try rig.chosen.theme.set(.dark);
    try rig.host.settle();
    try t.expect(rig.gate.pending != null);
    try rig.chosen.theme.set(.light);
    try rig.host.settle();
    try t.expectEqual(null, rig.gate.pending);
    try t.expectEqual(0, rig.gate.timer);
    // The map finishing the look nobody wants any more changes nothing.
    a.can = true;
    try rig.gate.check();
    try t.expect(!try rig.dark());
}

test "a map that leaves is no longer waited for, and an overdue change is shown anyway" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    var a: Fake = .{ .can = true };
    var b: Fake = .{};
    rig.gate.join(a.member());
    rig.gate.join(b.member());
    try rig.chosen.theme.set(.dark);
    try rig.host.settle();
    try t.expect(!try rig.dark());
    // The second map closes mid-change: the timer it leaves behind looks again.
    rig.gate.leave(&b);
    try t.expect(rig.gate.timer != 0);
    try rig.gate.check();
    try t.expect(try rig.dark());

    // A map that never gets there holds the change only for the longest wait.
    rig.gate.join(b.member());
    try rig.chosen.theme.set(.light);
    try rig.host.settle();
    try t.expect(try rig.dark());
    const began = rig.gate.since;
    try rig.gate.checkAt(began + Gate.longest_wait - 1);
    try t.expect(try rig.dark());
    try rig.gate.checkAt(began + Gate.longest_wait);
    try t.expect(!try rig.dark());
}
