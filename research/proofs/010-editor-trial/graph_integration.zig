//! The second author's queries compile unchanged against another schema.
const std = @import("std");
const t = std.testing;
const d = @import("domain");
const engine = @import("engine.zig");

test "unrelated graph schema, diamonds, equal rewiring and a missing target becoming visible" {
    inline for (.{ Plain, Generic, Indexed }) |Host| {
        var h = Host.init(t.allocator);
        defer h.deinit();
        var label = [_]u8{ 'n', 'o', 'w' };
        var links = [_]u64{ 5, 2, 3 };
        var nodes = [_]d.Node{
            .{ .id = 1, .dependencies = &links },
            .{ .id = 2, .dependencies = &.{ 1, 4 } },
            .{ .id = 3, .dependencies = &.{4} },
            .{ .id = 4, .title = &label, .open = true },
            .{ .id = 6, .title = "now", .open = true },
            .{ .id = 5, .title = "late", .open = true },
        };
        const items = [_]d.Issue{ .{ .id = 1 }, .{ .id = 2 }, .{ .id = 3 }, .{ .id = 4 }, .{ .id = 6 } };
        var ctx = d.Context{ .nodes = nodes[0..5] };
        try h.sync(&items, &ctx);
        try t.expectEqualStrings("now", h.text(1, "blocker").?);
        const held = h.capture(1, "blocker").?;
        // Changing the backing array under a retained slice.
        label[0] = 'N';
        try t.expectEqualStrings("now", h.text(1, "blocker").?);
        try h.sync(&items, &ctx);
        try t.expectEqualStrings("Now", h.text(1, "blocker").?);
        nodes[4].title = "Now";
        links[1] = 6;
        try h.sync(&items, &ctx);
        try t.expect(h.live(held));
        nodes[3].title = "previous";
        try h.sync(&items, &ctx);
        try t.expectEqualStrings("Now", h.text(1, "blocker").?);
        nodes[4].title = "picked";
        try h.sync(&items, &ctx);
        try t.expectEqualStrings("picked", h.text(1, "blocker").?);
        // ID 5 was consulted but did not exist before.
        ctx.nodes = &nodes;
        try h.sync(&items, &ctx);
        try t.expectEqualStrings("late", h.text(1, "blocker").?);
        // Unrelated title changes. Count the cost even when output is stable.
        nodes[1].title = "cosmetic";
        try h.sync(&items, &ctx);
        try t.expectEqual(if (Host == Indexed) 1 else items.len, h.stats.calls());
        try t.expectEqual(0, h.stats.replaced);
        std.mem.reverse(d.Node, &nodes);
        try h.sync(&items, &ctx);
        try t.expect(h.live(held));
        ctx.nodes = nodes[0..5];
        try h.sync(&items, &ctx);
        try t.expect(!h.live(held));
    }
}

const Plain = engine.Engine(d, @import("views"), .plain);
const Generic = engine.Engine(d, @import("instrumented"), .dynamic);
const Indexed = engine.WithReads(d, @import("indexed"), .dynamic, @import("indexed.zig").Reads);

test "same text, different witness, then edit only the new witness" {
    var nodes = [_]d.Node{
        .{ .id = 1, .dependencies = &.{2} },
        .{ .id = 2, .open = true, .title = "same" },
        .{ .id = 3, .open = true, .title = "same" },
    };
    const ctx = d.Context{ .nodes = &nodes };
    const rows = [_]d.Issue{.{ .id = 1 }};
    var h = Indexed.init(t.allocator);
    defer h.deinit();
    try h.sync(&rows, &ctx);
    const token = h.capture(1, "blocker").?;
    nodes[0].dependencies = &.{3};
    try h.sync(&rows, &ctx);
    try t.expectEqual(1, h.stats.calls());
    try t.expectEqual(0, h.stats.replaced);
    nodes[2].title = "changed";
    try h.sync(&rows, &ctx);
    try t.expectEqualStrings("changed", h.text(1, "blocker").?);
    nodes[1].title = "abandoned";
    try h.sync(&rows, &ctx);
    try t.expectEqual(0, h.stats.calls());
    try t.expect(h.live(token));
}

test "duplicate visible keys fail after staging a label change, retry with unique keys" {
    const nodes = [_]d.Node{ .{ .id = 1, .dependencies = &.{2} }, .{ .id = 2, .open = true, .title = "old" } };
    var updated = nodes;
    updated[1].title = "new";
    const rows = [_]d.Issue{ .{ .id = 1 }, .{ .id = 2 }, .{ .id = 1 } };
    inline for (.{ Plain, Generic, Indexed }) |Host| {
        var h = Host.init(t.allocator);
        defer h.deinit();
        try h.sync(rows[0..2], &.{ .nodes = &nodes });
        const token = h.capture(1, "blocker").?;
        try t.expectError(error.DuplicateKey, h.sync(&rows, &.{ .nodes = &updated }));
        try t.expect(!h.live(token));
        try t.expectEqualStrings("old", h.text(1, "blocker").?);
        try h.sync(rows[0..2], &.{ .nodes = &updated });
        try t.expect(h.live(token));
        try t.expectEqualStrings("new", h.text(1, "blocker").?);
    }
}

test "graph differential over in-place links, reorder, old addresses, visibility and missing lookups" {
    var prng = std.Random.DefaultPrng.init(0x17_991_bdad);
    const r = prng.random();
    const N = 16;
    var links: [N][3]u64 = undefined;
    var bytes: [N][3]u8 = @splat("abc".*);
    var nodes: [N]d.Node = undefined;
    var items: [N]d.Issue = undefined;
    for (0..N) |i| {
        items[i] = .{ .id = i + 1 };
        links[i] = .{ (i + 1) % N + 1, (i + 3) % N + 1, 20 };
        nodes[i] = .{ .id = i + 1, .open = i % 4 == 0, .title = &bytes[i], .dependencies = &links[i] };
    }
    var size: usize = N;
    var h = Indexed.init(t.allocator);
    defer h.deinit();
    var ref = Plain.init(t.allocator);
    defer ref.deinit();
    var optimized: usize = 0;
    var all: usize = 0;
    var skipped: usize = 0;
    for (0..4096) |_| {
        const i = r.uintLessThan(usize, N);
        const j = r.uintLessThan(usize, N);
        const k = r.uintLessThan(usize, 3);
        switch (r.uintLessThan(u8, 12)) {
            0 => std.mem.swap(d.Node, &nodes[i], &nodes[j]),
            1 => size = r.uintLessThan(usize, N + 1),
            2 => items[i].hidden = !items[i].hidden,
            3 => std.mem.swap(d.Issue, &items[i], &items[j]),
            4, 5 => nodes[i].open = !nodes[i].open,
            6, 7 => links[i][k] = r.uintLessThan(u64, N + 3),
            8 => nodes[i].dependencies = links[j][0 .. k + 1],
            9 => nodes[i].title = bytes[j][0 .. k + 1],
            else => bytes[i][k] = r.int(u8),
        }
        const ctx = d.Context{ .nodes = nodes[0..size] };
        try ref.sync(&items, &ctx);
        try h.sync(&items, &ctx);
        try t.expectEqualSlices(u64, ref.order.items, h.order.items);
        try t.expectEqual(ref.stats.mounted, h.stats.mounted);
        try t.expectEqual(ref.stats.removed, h.stats.removed);
        try t.expectEqual(ref.stats.replaced, h.stats.replaced);
        for (ref.order.items) |id| {
            try t.expectEqual(ref.serial(id, "blocker"), h.serial(id, "blocker"));
            if (ref.text(id, "blocker")) |s| try t.expectEqualStrings(s, h.text(id, "blocker").?);
        }
        optimized += h.stats.calls();
        all += ref.stats.calls();
        if (h.stats.calls() < ref.stats.calls()) skipped += 1;
    }
    try t.expect(skipped > 1000 and optimized < all / 2);
}
