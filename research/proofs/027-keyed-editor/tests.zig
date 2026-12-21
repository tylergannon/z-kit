const std = @import("std");
const t = std.testing;
const ui = @import("ui");
const sig = @import("signals.zig");
const rt = @import("runtime.zig");
const editor = @import("editor.zig");

const Host = struct {
    r: ui.Renderer,
    store: sig.SignalStore,
    state: editor.State,
    list: editor.List,

    fn init(self: *Host, a: std.mem.Allocator) !void {
        self.r = .init(a, null);
        errdefer self.r.deinit();
        self.store = .{ .a = a };
        errdefer self.store.deinit();
        self.state = try editor.init(&self.store);
        self.list = try editor.mount(self.state, &self.store, &self.r, try self.r.createElement("root"));
        errdefer self.list.deinit();
        try self.list.flush();
    }

    fn deinit(self: *Host) void {
        self.list.deinit();
        self.store.deinit();
        self.r.deinit();
    }

    fn row(self: *Host, id: u32) *editor.List.Branch {
        return self.list.items.get(id).?;
    }

    fn expectRow(self: *Host, index: usize, id: u32, title: []const u8) !void {
        const task = editor.get(self.state, &self.store)[index];
        try t.expectEqual(id, task.id);
        const view = self.row(id).view;
        try t.expectEqualStrings(title, self.store.get(task.title, null).title);
        try t.expectEqualStrings(title, self.r.getAttribute(view.field, "value").?.string);
        try t.expectEqualStrings(title, self.r.getText(view.text).?);
    }

    fn send(self: *Host, field: ui.Id, value: []const u8) !void {
        try self.r.dispatch(.{ .target = field, .name = "edit", .value = value });
    }
};

fn exercise(a: std.mem.Allocator) !void {
    var h: Host = undefined;
    try h.init(a);
    defer h.deinit();
    var log: std.ArrayList(rt.Move) = .empty;
    defer log.deinit(a);
    h.list.trace = &log;
    const b = h.row(20);
    const field = b.view.field;
    const old = editor.get(h.state, &h.store)[1].title;
    try editor.swap(h.state, &h.store);
    try h.list.flush();
    try t.expectEqualSlices(rt.Move, &.{.{ .key = 10, .before = 30 }}, log.items);
    try h.expectRow(0, 20, "Wash apples");
    try h.send(field, "first");
    try h.send(field, "edited");
    try t.expectEqualStrings("Wash apples", h.r.getText(b.view.text).?);
    try h.list.flush();
    try h.expectRow(0, 20, "edited");
    try t.expectEqual(2, b.effect.runs);
    try t.expectEqual(2, h.list.block.runs);
    try editor.swap(h.state, &h.store);
    try h.list.flush();
    try t.expectEqual(rt.Move{ .key = 20, .before = 30 }, log.items[1]);
    try editor.replace(h.state, &h.store);
    try h.list.flush();
    try h.expectRow(1, 20, "New apples");
    try t.expect(h.store.slot(old) == null);
    try t.expectEqual(b, h.row(20));
    try t.expectEqual(field, b.view.field);
    try h.send(field, "again");
    try h.list.flush();
    try h.expectRow(1, 20, "again");
    try h.expectRow(0, 10, "Pick pears");
    try h.expectRow(2, 30, "Slice peaches");
    try t.expectEqual(1, h.row(10).effect.runs);
    try t.expectEqual(1, h.row(30).effect.runs);
    const item = b.item;
    try h.send(field, "pending");
    try editor.select(h.state, &h.store, &.{ 30, 10 });
    try h.list.flush();
    try t.expect(h.store.slot(item) == null);
    try t.expect(!h.r.isLive(field));
    try t.expectEqual(5, h.store.live);
    try editor.select(h.state, &h.store, &.{ 30, 20, 10 });
    try h.list.flush();
    try t.expect(h.row(20).view.field != field);
    try t.expectError(error.UnknownTarget, h.send(field, "late"));
    try t.expectError(error.StaleTask, h.store.setTitle(old, "late"));
    try h.expectRow(1, 20, "20");
    try editor.select(h.state, &h.store, &.{});
    try h.list.flush();
    try t.expectEqual(1, h.store.live);
    try t.expectEqual(0, h.list.items.count());
}

test "swap, edit, replace under same key, edit again, retire and reuse" {
    try exercise(t.allocator);
}

test "terminal allocation failures release the entire session" {
    try t.checkAllAllocationFailures(t.allocator, exercise, .{});
}

test "Svelte 5.62.0 row insertions and order" {
    var h: Host = undefined;
    try h.init(t.allocator);
    defer h.deinit();
    var log: std.ArrayList(rt.Move) = .empty;
    defer log.deinit(t.allocator);
    h.list.trace = &log;
    var lines = std.mem.tokenizeScalar(u8, @embedFile("reference/moves.txt"), '\n');
    var count: usize = 0;
    while (lines.next()) |line| {
        errdefer std.debug.print("update {d}: {s}\n", .{ count, line });
        count += 1;
        var parts = std.mem.splitScalar(u8, line, '|');
        var keys = std.mem.tokenizeScalar(u8, parts.next().?, ',');
        var ids: [5]u32 = undefined;
        var n: usize = 0;
        while (keys.next()) |key| : (n += 1) ids[n] = try std.fmt.parseInt(u32, key, 10);
        log.clearRetainingCapacity();
        try editor.select(h.state, &h.store, ids[0..n]);
        try h.list.flush();
        var calls = std.mem.tokenizeScalar(u8, parts.next().?, ',');
        var i: usize = 0;
        while (calls.next()) |call| : (i += 1) {
            var pair = std.mem.splitScalar(u8, call, '>');
            try t.expect(i < log.items.len);
            try t.expectEqual(try std.fmt.parseInt(u32, pair.next().?, 10), log.items[i].key);
            try t.expectEqual(try std.fmt.parseInt(u32, pair.next().?, 10), log.items[i].before orelse 0);
        }
        try t.expectEqual(i, log.items.len);
        var node = h.r.getFirstChild(h.list.column);
        var branch = h.list.first;
        for (ids[0..n]) |key| {
            try t.expectEqual(h.row(key), branch.?);
            try t.expectEqual(h.row(key).view.root, node.?);
            node = h.r.getNextSibling(node.?);
            branch = branch.?.next;
        }
        try t.expectEqual(h.list.anchor, node.?);
        try t.expect(branch == null);
        try t.expectEqual(1 + 2 * n, h.store.live);
    }
    try t.expectEqual(131, count);
}

test "mixed insertions, removals and reorders keep every surviving branch" {
    var h: Host = undefined;
    try h.init(t.allocator);
    defer h.deinit();
    var seed: u32 = 27;
    var keys: [9]u32 = .{ 10, 20, 30, 40, 50, 60, 70, 80, 90 };
    for (0..2000) |_| {
        for (1..keys.len) |i| {
            seed = seed *% 1664525 +% 1013904223;
            std.mem.swap(u32, &keys[i], &keys[(seed >> 8) % (i + 1)]);
        }
        const ids = keys[0 .. (seed >> 12) % (keys.len + 1)];
        var fields: [9]ui.Id = @splat(0);
        for (ids, 0..) |key, i| {
            if (h.list.items.get(key)) |b| fields[i] = b.view.field;
        }
        try editor.select(h.state, &h.store, ids);
        try h.list.flush();
        var node = h.r.getFirstChild(h.list.column);
        var cursor = h.list.first;
        for (ids, 0..) |key, i| {
            const b = h.row(key);
            try t.expectEqual(b, cursor.?);
            try t.expectEqual(b.view.root, node.?);
            if (fields[i] != 0) try t.expectEqual(fields[i], b.view.field);
            node = h.r.getNextSibling(node.?);
            cursor = b.next;
        }
        try t.expectEqual(h.list.anchor, node.?);
        try t.expect(cursor == null);
        try t.expectEqual(1 + 2 * ids.len, h.store.live);
    }
}

test "unmount disconnects all readers and the surviving model mounts again" {
    var h: Host = undefined;
    try h.init(t.allocator);
    defer h.deinit();
    const parent = h.r.getParent(h.list.column).?;
    const field = h.row(20).view.field;
    try h.send(field, "preserved");
    try h.list.flush();
    try t.expectError(error.DuplicateKey, editor.select(h.state, &h.store, &.{ 40, 40 }));
    try t.expectEqual(7, h.store.live);
    try h.list.unmount();
    try t.expect(h.r.getFirstChild(parent) == null);
    try t.expectEqual(4, h.store.live);
    for (h.store.slots.items) |slot| try t.expect(slot.reader == null);
    try t.expectError(error.UnknownTarget, h.send(field, "late"));
    var second = try editor.mount(h.state, &h.store, &h.r, parent);
    defer second.deinit();
    try second.flush();
    const row = second.items.get(20).?.view;
    try t.expect(row.field != field);
    try t.expectEqualStrings("preserved", h.r.getText(row.text).?);
    try second.unmount();
}
