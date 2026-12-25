//! Its own file so the rule for when the look on screen changes has one owner, beside no drawing.
//!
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
//! The gate keeps no list of maps. Each map reports, in its own pane state,
//! the look it is ready to show; the app derives one fact from the panes it
//! already publishes ("every map is ready for the chosen look"), and the gate
//! watches that fact and the choice. A map that closes drops out of the
//! derivation by itself. The only thing the gate owns is one deadline, so a
//! look that cannot be had whole is still shown after a bounded wait.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const prefs = @import("../prefs.zig");
const state = @import("../state.zig");

const Look = prefs.Look;

pub const Gate = struct {
    want: g.Memo(Look),
    /// Whether every map on screen is ready for the chosen look.
    ready: g.Memo(bool),
    shown: g.RwSignal(Look),
    /// The look being waited for, and since when.
    pending: ?Look = null,
    since: i64 = 0,
    timer: c.guint = 0,

    /// Longest a chosen look waits for the maps before it is shown anyway.
    pub const longest_wait = 3000 * std.time.us_per_ms;

    const Facts = struct { want: Look, ready: bool };

    /// `gate` must stay at this address until `deinit`. `shown` should start as the chosen look.
    pub fn start(gate: *Gate, owner: g.Owner, want: g.Memo(Look), ready: g.Memo(bool), shown: g.RwSignal(Look)) !void {
        gate.* = .{ .want = want, .ready = ready, .shown = shown };
        _ = try g.watch(owner, gate, facts, onFacts, true);
    }

    pub fn deinit(gate: *Gate) void {
        gate.rest();
    }

    fn facts(gate: *Gate) anyerror!Facts {
        return .{ .want = try gate.want.get(), .ready = try gate.ready.get() };
    }

    fn onFacts(gate: *Gate, now: Facts, _: ?Facts) anyerror!void {
        try gate.decide(now, c.g_get_monotonic_time());
    }

    /// Shows the chosen look if every map is ready for it, or the wait is over.
    fn decide(gate: *Gate, now: Facts, at: i64) !void {
        if (std.meta.eql(now.want, try gate.shown.getUntracked())) {
            // Chosen and shown agree, or the user went back before the change was
            // ready: the look that was on its way is dropped and never shown.
            return gate.rest();
        }
        if (gate.pending == null or !std.meta.eql(gate.pending.?, now.want)) {
            gate.rest();
            gate.pending = now.want;
            gate.since = at;
            gate.timer = c.g_timeout_add(longest_wait / 1000 + 1, onDeadline, gate);
        }
        if (!now.ready and at - gate.since < longest_wait) return;
        gate.rest();
        try gate.shown.set(now.want);
    }

    fn rest(gate: *Gate) void {
        gate.pending = null;
        if (gate.timer != 0) _ = c.g_source_remove(gate.timer);
        gate.timer = 0;
    }

    /// Removed in `rest`, so the gate is alive.
    fn onDeadline(data: ?*anyopaque) callconv(.c) c.gboolean {
        const gate: *Gate = @ptrCast(@alignCast(data.?));
        gate.timer = 0;
        const want = gate.want.getUntracked() catch return 0;
        gate.decide(.{ .want = want, .ready = true }, c.g_get_monotonic_time()) catch {};
        return 0;
    }
};

/// The look on screen and what it waits for, as the app holds them.
pub const Looks = struct {
    /// What the window, the Overview and every map are drawn in. It trails
    /// `prefs.look`, the look chosen, by the moment the maps need to have the
    /// new one whole.
    shown: g.RwSignal(Look),
    /// The look the maps are ready for and the window is to change to. The
    /// gate writes it; the window takes it up at the start of its next frame
    /// by writing `shown` and its own colours together, so the map and
    /// the window around it change in that one frame.
    due: g.RwSignal(Look),
    /// Whether every map on screen reports itself ready for the look chosen.
    ready: g.Memo(bool),
    gate: Gate,

    /// `looks` must stay at this address until `deinit`.
    pub fn init(looks: *Looks, app: *state.App, owner: g.Owner) !void {
        looks.shown = try .new(owner, .{});
        looks.due = try .new(owner, .{});
        looks.ready = try .new(owner, app, everyMap);
        try looks.gate.start(owner, app.prefs.look, looks.ready, looks.due);
    }

    pub fn deinit(looks: *Looks) void {
        looks.gate.deinit();
    }

    /// Every published pane has reported the chosen look. A pane that closes
    /// leaves `panes`, and with that this stops depending on it.
    fn everyMap(app: *state.App) anyerror!bool {
        const want = try app.prefs.look.get();
        var all = true;
        for (app.panes) |slot| if (try slot.get()) |pane| {
            const can = try pane.look_ready.get() orelse {
                all = false;
                continue;
            };
            if (!std.meta.eql(can, want)) all = false;
        };
        return all;
    }
};

const t = std.testing;

/// Two maps' reports and the fact derived from them, as the app derives it.
const Rig = struct {
    host: @import("../testing.zig").Host,
    owner: g.Owner,
    chosen: prefs.Prefs,
    /// A map's report: the look it can show whole, or null. A closed map has no slot.
    maps: [2]g.RwSignal(?*g.RwSignal(?Look)),
    reports: [2]g.RwSignal(?Look),
    ready: g.Memo(bool),
    shown: g.RwSignal(Look),
    gate: Gate,

    fn init(rig: *Rig) !void {
        rig.host.init();
        rig.owner = try g.Owner.new(&rig.host.rt);
        try rig.chosen.init(rig.owner);
        for (&rig.reports, &rig.maps) |*report, *map| {
            report.* = try .new(rig.owner, null);
            map.* = try .new(rig.owner, report);
        }
        rig.ready = try .new(rig.owner, rig, allReady);
        rig.shown = try .new(rig.owner, try rig.chosen.look.getUntracked());
        try rig.gate.start(rig.owner, rig.chosen.look, rig.ready, rig.shown);
        try rig.host.settle();
    }

    fn allReady(rig: *Rig) anyerror!bool {
        const want = try rig.chosen.look.get();
        var all = true;
        for (rig.maps) |slot| if (try slot.get()) |report| {
            const can = try report.get() orelse {
                all = false;
                continue;
            };
            if (!std.meta.eql(can, want)) all = false;
        };
        return all;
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

const night: Look = .{ .dark = true };
const day: Look = .{};

test "the look on screen changes once, when every map is ready, and not before" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    try rig.chosen.theme.set(.dark);
    try rig.host.settle();
    // Chosen at once; shown not yet.
    try t.expect(try rig.chosen.dark.getUntracked());
    try t.expect(!try rig.dark());
    try t.expect(rig.gate.pending != null);
    // One map ready is not enough.
    try rig.reports[0].set(night);
    try rig.host.settle();
    try t.expect(!try rig.dark());
    try rig.reports[1].set(night);
    try rig.host.settle();
    try t.expect(try rig.dark());
    try t.expectEqual(null, rig.gate.pending);
    try t.expectEqual(0, rig.gate.timer);
}

test "going back before the change is ready shows nothing of the abandoned look" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    try rig.reports[1].set(day);
    try rig.chosen.theme.set(.dark);
    try rig.host.settle();
    try t.expect(rig.gate.pending != null);
    try rig.chosen.theme.set(.light);
    try rig.host.settle();
    try t.expectEqual(null, rig.gate.pending);
    try t.expectEqual(0, rig.gate.timer);
    // The maps finishing the look nobody wants any more changes nothing.
    try rig.reports[0].set(night);
    try rig.reports[1].set(night);
    try rig.host.settle();
    try t.expect(!try rig.dark());
}

test "a map that closes is no longer waited for, and an overdue change is shown anyway" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    try rig.reports[0].set(night);
    try rig.chosen.theme.set(.dark);
    try rig.host.settle();
    try t.expect(!try rig.dark());
    // The second map closes mid-change: it leaves the app's list, and that is all it takes.
    try rig.maps[1].set(null);
    try rig.host.settle();
    try t.expect(try rig.dark());
    try t.expectEqual(0, rig.gate.timer);

    // A map that never gets there holds the change only for the longest wait.
    try rig.maps[1].set(&rig.reports[1]);
    try rig.chosen.theme.set(.light);
    try rig.host.settle();
    try t.expect(try rig.dark());
    const began = rig.gate.since;
    try rig.gate.decide(.{ .want = day, .ready = false }, began + Gate.longest_wait - 1);
    try t.expect(try rig.dark());
    try rig.gate.decide(.{ .want = day, .ready = false }, began + Gate.longest_wait);
    try t.expect(!try rig.dark());
}
