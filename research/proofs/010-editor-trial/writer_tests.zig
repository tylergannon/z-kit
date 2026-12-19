const std = @import("std");
const d = @import("domain");
const hint = @import("hint");
const Snap = struct { id: u64, title: []u8, flags: d.Flags, owner: ?[]u8, save: d.SaveState };
fn snap(a: std.mem.Allocator, e: *const d.Editor) ![]Snap {
    const out = try a.alloc(Snap, e.items.items.len);
    for (e.items.items, out) |i, *o| o.* = .{ .id = i.id, .title = try a.dupe(u8, i.title), .flags = i.flags, .owner = if (i.owner) |w| try a.dupe(u8, w) else null, .save = i.save };
    return out;
}
fn same(x: Snap, y: Snap) bool {
    return x.id == y.id and std.mem.eql(u8, x.title, y.title) and std.meta.eql(x.flags, y.flags) and std.meta.eql(x.save, y.save) and
        ((x.owner == null and y.owner == null) or (x.owner != null and y.owner != null and std.mem.eql(u8, x.owner.?, y.owner.?)));
}
test "oracle: hinted commands change only the hinted row" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var prng = std.Random.DefaultPrng.init(42);
    const r = prng.random();
    var e = d.Editor.init(std.testing.allocator);
    defer e.deinit();
    var hinted: usize = 0;
    for (0..20000) |_| {
        _ = arena.reset(.retain_capacity);
        const id = r.uintLessThan(u64, 12);
        const b = r.boolean();
        const c: d.Command = switch (r.uintLessThan(u8, 12)) {
            0 => .{ .insert = .{ .title = if (b) "alpha" else "beta" } },
            1 => .{ .set_done = .{ .id = id, .done = b } },
            2 => .{ .set_urgent = .{ .id = id, .urgent = b } },
            3 => .{ .delete = id },
            4 => .undo_delete,
            5 => .{ .rename = .{ .id = id, .title = if (b) "gamma" else "al" } },
            6 => .{ .submit = id },
            7 => .{ .acknowledge = .{ .id = id, .ticket = e.last_ticket, .result = .accepted } },
            8 => .{ .set_filter = if (b) .open else .all },
            9 => .complete_visible,
            10 => .{ .set_owner = .{ .id = id, .owner = if (b) "o" else null } },
            else => .{ .move = .{ .id = id, .to = r.uintLessThan(usize, 4) } },
        };
        const before = try snap(arena.allocator(), &e);
        const ctx = e.context;
        e.apply(c) catch continue;
        const h = hint.affected(c) orelse continue;
        hinted += 1;
        const after = try snap(arena.allocator(), &e);
        try std.testing.expectEqual(before.len, after.len);
        try std.testing.expect(std.meta.eql(ctx, e.context));
        var hits: usize = 0;
        for (before, after) |x, y| {
            try std.testing.expectEqual(x.id, y.id);
            if (x.id == h) hits += 1 else try std.testing.expect(same(x, y));
        }
        try std.testing.expectEqual(@as(usize, 1), hits);
    }
    try std.testing.expect(hinted >= 250);
}
