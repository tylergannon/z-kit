//! Does model.zig's `std.mem.eql` on a retained `[]const u8` deliver changes
//! when a binding formats text into storage it reuses? Store is written only
//! through `Model.set`/`selectId`; every buffer below has static lifetime.
const std = @import("std");
const list = @import("list");
const gpa = std.testing.allocator;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

const Out = enum { immutable_table, arena_fresh, in_place, ping_pong };

// Read selected task's points: the same tracked path for every variant.
fn points(r: *list.Reader) !?u8 {
    const id = try r.selId() orelse return null;
    return try r.field(id, "points");
}

/// Control 1: every value has its own immutable static string.
const table = blk: {
    @setEvalBranchQuota(100_000);
    var t: [256][]const u8 = @splat("");
    for (&t, 0..) |*s, i| s.* = std.fmt.comptimePrint("points: {d}", .{i});
    const final = t;
    break :blk final;
};
fn immutableTable(r: *list.Reader) std.mem.Allocator.Error!list.Text {
    return table[try points(r) orelse return "none"];
}

/// Control 2: fresh immutable allocation per evaluation, freed only at test end
/// because the model never says when it drops the previous text.
var arena: ?std.mem.Allocator = null;
fn arenaFresh(r: *list.Reader) std.mem.Allocator.Error!list.Text {
    const p = try points(r) orelse return "none";
    return std.fmt.allocPrint(arena.?, "points: {d}", .{p});
}

/// Realistic widget-style formatter: one owned buffer rewritten each evaluation.
var one: [32]u8 = @splat(0);
fn inPlace(r: *list.Reader) std.mem.Allocator.Error!list.Text {
    const p = try points(r) orelse return "none";
    return std.fmt.bufPrint(&one, "points: {d}", .{p}) catch unreachable;
}

/// Double buffering: alternate on each evaluation, unaware of what the view kept.
var two: [2][32]u8 = @splat(@splat(0));
var turn: u1 = 0;
fn pingPong(r: *list.Reader) std.mem.Allocator.Error!list.Text {
    const p = try points(r) orelse return "none";
    turn +%= 1;
    return std.fmt.bufPrint(&two[turn], "points: {d}", .{p}) catch unreachable;
}

/// Retained host widget: copies borrowed text at commit (after flush returns).
const Widget = struct {
    buf: [32]u8 = @splat(0),
    len: usize = 0,
    seen: u32 = 0,
    fn commit(w: *Widget, s: *const list.Sink) void {
        if (s.calls == w.seen) return;
        w.seen = s.calls;
        @memcpy(w.buf[0..s.last.len], s.last);
        w.len = s.last.len;
    }
    fn text(w: *const Widget) []const u8 {
        return w.buf[0..w.len];
    }
};

/// Fixed copies, so a row never aliases a binding's buffer.
const Copy = struct {
    buf: [16]u8 = @splat(0),
    len: usize = 0,
    fn of(s: []const u8) Copy {
        var c: Copy = .{ .len = s.len };
        @memcpy(c.buf[0..s.len], s);
        return c;
    }
    fn get(c: *const Copy) []const u8 {
        return c.buf[0..c.len];
    }
};
const Row = struct { truth: []const u8 = "", widget: Copy = .{}, borrowed: Copy = .{}, calls: u32 = 0, evals: u32 = 0 };

/// A=3, B=3. Mount on A; select B (equal text); B 3->4 (same length);
/// B 4->12 (longer); B 12->13 (same length). Snapshot after each commit.
fn trace(policy: list.Policy, out: Out, rows: *[5]Row) !void {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    arena = arena_state.allocator();
    defer arena = null;
    one = @splat(0);
    two = @splat(@splat(0));
    turn = 0;

    var model = list.Model.init(gpa);
    defer model.deinit();
    model.policy = policy;
    const a = try model.insert(0, .{ .points = 3 });
    const b = try model.insert(1, .{ .points = 3 });
    model.selectId(a);
    var sink: list.Sink = .{};
    var widget: Widget = .{};
    const view = try model.mount(switch (out) {
        .immutable_table => immutableTable,
        .arena_fresh => arenaFresh,
        .in_place => inPlace,
        .ping_pong => pingPong,
    }, &sink);

    for (rows, 0..) |*row, step| {
        switch (step) {
            0 => {},
            1 => model.selectId(b),
            2 => try model.set(b, "points", 4),
            3 => try model.set(b, "points", 12),
            4 => try model.set(b, "points", 13),
            else => unreachable,
        }
        try model.flush();
        widget.commit(&sink);
        const truth = table[model.get(b).?.points];
        row.* = .{
            .truth = if (step == 0) table[3] else truth,
            .widget = .of(widget.text()),
            .borrowed = .of(sink.last),
            .calls = sink.calls,
            .evals = model.evals(view),
        };
    }
}

fn widgets(policy: list.Policy, out: Out) ![5][]const u8 {
    var rows: [5]Row = @splat(.{});
    try trace(policy, out, &rows);
    var w: [5][]const u8 = @splat("");
    for (rows, 0..) |r, i| w[i] = if (std.mem.eql(u8, r.widget.get(), r.truth)) "ok" else "stale";
    return w;
}

test "immutable controls deliver every change under every policy" {
    for ([_]list.Policy{ .always, .revisions, .values }) |p| for ([_]Out{ .immutable_table, .arena_fresh }) |o| {
        const w = try widgets(p, o);
        for (w) |s| try expectEqualStrings("ok", s);
    };
}

test "in-place buffer loses same-length changes; a borrowing sink hides it" {
    for ([_]list.Policy{ .always, .revisions, .values }) |p| {
        try expectEqual([5][]const u8{ "ok", "ok", "stale", "ok", "stale" }, try widgets(p, .in_place));
        var rows: [5]Row = @splat(.{});
        try trace(p, .in_place, &rows);
        try expectEqualStrings("points: 4", rows[2].borrowed.get()); // looks right via alias
        try expectEqualStrings("points: 3", rows[2].widget.get()); // what a copying host shows
        try expectEqual(rows[1].evals + 1, rows[2].evals);
        try expectEqual(rows[1].calls, rows[2].calls); // no render sent
    }
}

test "ping-pong correctness depends on the parity of equal-output evaluations" {
    // .always also reruns on the mount-step flush: two equal evals realign the buffers.
    try expectEqual([5][]const u8{ "ok", "ok", "ok", "ok", "ok" }, try widgets(.always, .ping_pong));
    for ([_]list.Policy{ .revisions, .values }) |p|
        try expectEqual([5][]const u8{ "ok", "ok", "stale", "ok", "ok" }, try widgets(p, .ping_pong));
}
