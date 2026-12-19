const std = @import("std");
const t = std.testing;
const d = @import("domain");
const engine = @import("engine.zig");
const view = @import("plain");
const Harness = @import("harness.zig").Harness;
const Control = Harness(.plain, false);

fn pick(r: std.Random, e: *d.Editor) d.Command {
    const rows = e.items.items;
    const strings = [_][]const u8{ "", "a", "b", "alpha", "bravo", "Ada", "Renée", "🗂️", "Claim", "unavailable", "Saving", "one\ntwo", "a\x00b", "extra text extra text extra text extra text extra text extra text extra text extra text extra text extra text extra text extra text extra text extra text extra text extra text " };
    const s = strings[r.uintLessThan(usize, strings.len)];
    const n = rows.len;
    if (n == 0 or (n < 36 and r.uintLessThan(u8, 12) == 0)) return .{ .insert = .{ .title = s } };
    const i = r.uintLessThan(usize, n);
    const id = rows[i].id;
    const choice = r.uintLessThan(u8, 21);
    return switch (choice) {
        0 => .{ .move = .{ .id = id, .to = r.uintLessThan(usize, n) } },
        1 => .{ .delete = id },
        2 => .undo_delete,
        3 => .{ .set_query = if (r.boolean()) "" else s },
        4 => .{ .set_filter = @fromBackingInt(@intCast(r.int(u2))) },
        5 => .{ .set_inspector_open = r.boolean() },
        6, 7 => .{ .select = if (r.uintLessThan(u8, 5) == 0) null else id },
        8, 9 => .{ .rename = .{ .id = id, .title = s } },
        10, 11 => .{ .set_owner = .{ .id = id, .owner = if (r.boolean()) s else null } },
        12, 13 => .{ .set_done = .{ .id = id, .done = r.boolean() } },
        14, 15 => .{ .set_urgent = .{ .id = id, .urgent = r.boolean() } },
        16 => .complete_visible,
        17, 18 => .{ .submit = id },
        else => .{ .acknowledge = .{ .id = id, .ticket = if (rows[i].save == .saving and r.boolean()) rows[i].save.saving else e.last_ticket -| r.uintLessThan(u64, 6), .result = if (r.boolean()) .accepted else .{ .rejected = @fromBackingInt(@intCast(r.uintLessThan(u8, 3))) } } },
    };
}

fn equivalent(ref: *Control, cur: anytype) !void {
    try t.expectEqualSlices(u64, ref.host.order.items, cur.host.order.items);
    try t.expectEqual(ref.host.stats.mounted, cur.host.stats.mounted);
    try t.expectEqual(ref.host.stats.removed, cur.host.stats.removed);
    try t.expectEqual(ref.host.stats.replaced, cur.host.stats.replaced);
    try t.expectEqual(ref.host.stats.reordered, cur.host.stats.reordered);
    try t.expectEqual(ref.host.serial_counter, cur.host.serial_counter);
    for (ref.host.order.items) |id| {
        inline for (comptime engine.names(view)) |name| {
            try t.expectEqual(ref.serial(id, name), cur.serial(id, name));
            try t.expectEqualDeep(ref.text(id, name), cur.text(id, name));
        }
    }
}

test "all three strategies and inferred single-row dispatch preserve text, order, lifetime and patch counts" {
    var r = std.Random.DefaultPrng.init(0x90a10);
    var control = Control.init(t.allocator);
    defer control.deinit();
    var whole = Harness(.whole, false).init(t.allocator);
    defer whole.deinit();
    var tracked = Harness(.dynamic, false).init(t.allocator);
    defer tracked.deinit();
    var hinted = Harness(.dynamic, true).init(t.allocator);
    defer hinted.deinit();
    for (0..4096) |n| {
        const c = pick(r.random(), &control.editor);
        errdefer std.debug.print("seed 0x90a10, event {d}, {s}\n", .{ n, @tagName(c) });
        try control.apply(c);
        inline for (.{ &whole, &tracked, &hinted }) |other| {
            try other.apply(c);
            try equivalent(&control, other);
        }
    }
    try t.expect(hinted.hits > 300);
}

test "same output but different causes must replace the read set" {
    var h = Harness(.dynamic, false).init(t.allocator);
    defer h.deinit();
    try h.apply(.{ .insert = .{ .title = "Draft" } });
    try h.apply(.{ .set_inspector_open = true });
    try h.apply(.{ .select = 1 });
    const badge = h.host.capture(1, "review").?;
    const original = h.text(1, "review").?.ptr;
    try h.apply(.{ .set_owner = .{ .id = 1, .owner = "Claim" } });
    // The assignee changes from Unassigned to Claim. Review stays Claim.
    try t.expectEqual(1, h.host.stats.replaced);
    try t.expectEqualStrings("Claim", h.text(1, "assignee").?);
    try t.expect(h.text(1, "review").?.ptr == original);
    try h.apply(.{ .set_urgent = .{ .id = 1, .urgent = true } });
    try t.expectEqualStrings("Claim", h.text(1, "review").?);
    try h.apply(.{ .set_owner = .{ .id = 1, .owner = null } });
    try t.expectEqualStrings("Claim today", h.text(1, "review").?);
    try t.expect(h.host.live(badge));
    const before = h.host.node(1, "title").?;
    before.caret = 3;
    try h.apply(.{ .insert = .{ .title = "Same" } });
    try h.apply(.{ .move = .{ .id = 1, .to = 1 } });
    try t.expectEqual(before, h.host.node(1, "title").?);
    try t.expectEqual(3, before.caret);
    try h.apply(.{ .set_query = "Same" });
    try t.expect(!h.host.live(badge));
    try h.apply(.{ .set_query = "" });
    try t.expect(!h.host.live(badge));
    try t.expectEqual(0, h.host.node(1, "title").?.caret);
    const resurrected = h.host.capture(1, "review").?;
    try h.apply(.{ .delete = 1 });
    try h.apply(.undo_delete);
    try t.expect(!h.host.live(resurrected));
    var other = Harness(.dynamic, false).init(t.allocator);
    defer other.deinit();
    try other.apply(.{ .insert = .{ .title = "Draft" } });
    try other.apply(.{ .set_inspector_open = true });
    try other.apply(.{ .select = 1 });
    try t.expectEqual(badge.serial, other.serial(1, "review").?);
    try t.expect(!other.host.live(badge));
}

test "a delayed save cannot attach to the wrong submission even if the title returns to A" {
    var h = Harness(.dynamic, true).init(t.allocator);
    defer h.deinit();
    try h.apply(.{ .insert = .{ .title = "A" } });
    try h.apply(.{ .select = 1 });
    try h.apply(.{ .set_inspector_open = true });
    for ([_][]const u8{ "A", "B", "A" }) |title| {
        try h.apply(.{ .rename = .{ .id = 1, .title = title } });
        try h.apply(.{ .submit = 1 });
    }
    for ([_]u64{ 2, 1, 3 }) |ticket| {
        try h.apply(.{ .acknowledge = .{ .id = 1, .ticket = ticket, .result = .{ .rejected = .invalid_title } } });
        try t.expectEqualStrings(if (ticket == 3) "invalid_title" else "Saving", h.text(1, "review").?);
    }
}

fn faultAt(comptime mode: engine.Mode, index: usize) !bool {
    const V = if (mode == .dynamic) @import("compiled") else view;
    var failing = t.FailingAllocator.init(t.allocator, .{});
    var host = engine.Engine(d, V, mode).init(failing.allocator());
    defer host.deinit();
    var ed = d.Editor.init(t.allocator);
    defer ed.deinit();
    try ed.apply(.{ .insert = .{ .title = "Before", .owner = "Pat" } });
    try ed.apply(.{ .insert = .{ .title = "Drop" } });
    try ed.apply(.{ .select = 1 });
    try ed.apply(.{ .set_inspector_open = true });
    try host.sync(ed.items.items, &ed.context);
    const held = host.capture(1, "title").?;
    const removed = host.capture(2, "title").?;
    // Discard the input storage and supply a full batch of changes.
    try ed.apply(.{ .delete = 2 });
    try ed.apply(.{ .rename = .{ .id = 1, .title = "After" } });
    try ed.apply(.{ .set_owner = .{ .id = 1, .owner = null } });
    try ed.apply(.{ .insert = .{ .title = "Add" } });
    try ed.apply(.{ .set_query = "A" });
    failing.fail_index = failing.alloc_index + index;
    host.sync(ed.items.items, &ed.context) catch |err| {
        try t.expectEqual(error.OutOfMemory, err);
        try t.expect(failing.has_induced_failure);
        try t.expect(host.pending);
        try t.expect(!host.live(held));
        try t.expectEqualStrings("Before", host.text(1, "title").?);
        try t.expectEqualStrings("Pat", host.text(1, "review").?);
        try t.expectEqualStrings("Drop", host.text(2, "title").?);
        try t.expect(host.text(3, "title") == null);
        failing.fail_index = std.math.maxInt(usize);
        try host.sync(ed.items.items, &ed.context);
    };
    try t.expect(host.live(held));
    try t.expect(!host.live(removed));
    try t.expectEqualStrings("After", host.text(1, "title").?);
    try t.expectEqualStrings("Claim", host.text(1, "review").?);
    try t.expectEqualStrings("Add", host.text(3, "title").?);
    return failing.has_induced_failure;
}

test "allocation failure at every publication allocation preserves old output and permits retry" {
    inline for (.{ .plain, .whole, .dynamic }) |mode| {
        var failures: usize = 0;
        while (try faultAt(mode, failures)) failures += 1;
        try t.expect(failures >= 10);
    }
}
