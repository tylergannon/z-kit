//! Text in state. 015's list commands and the text commands run as plain Zig
//! on a plain model, and as handle calls on the store. After every command
//! the state must agree, and after every flush every view must show what
//! plain Zig reads from the plain model.
const std = @import("std");
const t = std.testing;
const d = @import("domain");
const h = @import("store");
const plain_ui = @import("plain");
const plain_text = @import("titles");
const ui = @import("handlers");
const views = @import("views");
const Board = views.Board;

const item_views = .{ views.done, views.urgent, views.points, views.title };
const Screen = @import("screen").Screen(item_views);

const words = [_][]const u8{ "", "milk", "eggs", "call the plumber about the kitchen tap before Friday", "milk and eggs", "x" };

fn plainRow(task: d.Task) [item_views.len]u16 {
    return .{ @intFromBool(task.flags.done), @intFromBool(task.flags.urgent), task.points, views.code(task.title) };
}

const Both = struct {
    plain: d.Model = .{},
    new: Screen,

    fn init(p: *Both) !void {
        p.plain = .{};
        try p.new.init(t.allocator);
    }

    fn deinit(p: *Both) void {
        p.new.deinit();
        p.plain.tasks.deinit(t.allocator);
    }

    fn wanted(p: *Both) [3]u16 {
        const tasks = p.plain.tasks.items;
        var chosen: u16 = h.missing;
        if (p.plain.selected) |id| for (tasks) |task| {
            if (task.id == id) chosen = task.points;
        };
        return .{ @intCast(tasks.len), if (tasks.len == 0) h.missing else tasks[0].points, chosen };
    }

    fn state(p: *Both) !void {
        const tasks = p.plain.tasks.items;
        const slots = p.new.board.order.items;
        try t.expectEqual(tasks.len, slots.len);
        for (tasks, slots) |task, entry| {
            const slot = entry.slot;
            try t.expectEqual(task.id, slot.key);
            try t.expectEqual(task.id, slot.value.id);
            try t.expectEqual(task.flags, slot.value.flags);
            try t.expectEqual(task.points, slot.value.points);
            try t.expectEqualStrings(task.title, slot.value.title);
            // The store holds its own copy, never the caller's bytes.
            if (task.title.len != 0) try t.expect(task.title.ptr != slot.value.title.ptr);
        }
        try t.expectEqual(p.plain.next_id, p.new.board.data.next_id);
        try t.expectEqual(p.plain.selected, p.new.board.data.selected);
    }

    /// Views that survive this event and show the wrong thing, plus new views.
    fn pending(p: *Both) !usize {
        var want: std.AutoHashMapUnmanaged(u32, d.Task) = .empty;
        defer want.deinit(t.allocator);
        for (p.plain.tasks.items) |task| try want.put(t.allocator, task.id, task);
        var count: usize = 0;
        var kept: usize = 0;
        for (p.new.each.rows.items) |row| {
            const task = want.get(row.key) orelse continue;
            kept += 1;
            for (row.cells, plainRow(task)) |cell, value| {
                if (cell.value.? != value) count += 1;
            }
        }
        count += (want.count() - kept) * item_views.len;
        for (p.new.globals(), p.wanted()) |cell, value| {
            if (cell.value.? != value) count += 1;
        }
        return count;
    }

    fn check(p: *Both) !void {
        try p.state();
        const tasks = p.plain.tasks.items;
        try t.expectEqual(tasks.len, p.new.each.rows.items.len);
        for (tasks, p.new.each.rows.items) |task, row| {
            try t.expectEqual(task.id, row.key);
            for (row.cells, plainRow(task)) |cell, value| try t.expectEqual(value, cell.value.?);
        }
        for (p.new.globals(), p.wanted()) |cell, value| try t.expectEqual(value, cell.value.?);
    }

    fn act(p: *Both, op: Op, i: usize, j: usize, points: u16) !void {
        try apply(&p.plain, t.allocator, op, i, j, points);
        try applyNew(&p.new.board, op, i, j, points);
        try p.state();
    }

    fn fill(p: *Both, n: usize) !void {
        for (0..n) |i| {
            try p.act(.add, 0, 0, @intCast(i * 5 % 7));
            try p.act(.rename, i, 1 + i % 4, 0);
        }
        try p.new.show();
        try p.check();
        p.new.board.core.stats = .{};
    }

    fn shown(p: *Both, row: usize, comptime view: usize) *h.Cell {
        return p.new.each.rows.items[row].cells[view];
    }
};

const Op = enum { add, addFront, insertAt, duplicate, remove, removeFast, clearDone, replaceAll, raise, sortByPoints, reverse, rotate, bump, toggle, flag, select, removeSelected, rename, clearTitle, swapTitles, copyTitle, reset };

fn apply(m: *d.Model, gpa: std.mem.Allocator, op: Op, i: usize, j: usize, points: u16) !void {
    const full = m.tasks.items.len >= 24;
    switch (op) {
        .add => if (full) plain_ui.remove(m, i) else try plain_ui.add(m, gpa, points),
        .addFront => if (full) plain_ui.removeFast(m, i) else try plain_ui.addFront(m, gpa, points),
        .insertAt => if (full) plain_ui.remove(m, 0) else try plain_ui.insertAt(m, gpa, i, points),
        .duplicate => if (full) plain_ui.remove(m, i) else try plain_ui.duplicate(m, gpa, i),
        .remove => plain_ui.remove(m, i),
        .removeFast => plain_ui.removeFast(m, i),
        .clearDone => plain_ui.clearDone(m),
        .replaceAll => if (points == 0) try plain_ui.replaceAll(m, gpa) else plain_ui.bump(m, i),
        .raise => plain_ui.raise(m, i),
        .sortByPoints => plain_ui.sortByPoints(m),
        .reverse => plain_ui.reverse(m),
        .rotate => plain_ui.rotate(m),
        .bump => plain_ui.bump(m, i),
        .toggle => plain_ui.toggle(m, i),
        .flag => plain_ui.flag(m, i),
        .select => plain_ui.select(m, i),
        .removeSelected => plain_ui.removeSelected(m),
        .rename => plain_text.rename(m, i, words[j % words.len]),
        .clearTitle => plain_text.clearTitle(m, i),
        .swapTitles => plain_text.swapTitles(m, i, j),
        .copyTitle => plain_text.copyTitle(m, i, j),
        .reset => plain_text.reset(m, i, words[j % words.len]),
    }
}

fn applyNew(m: *Board, op: Op, i: usize, j: usize, points: u16) !void {
    const full = m.len() >= 24;
    switch (op) {
        .add => if (full) ui.remove(m, i) else try ui.add(m, points),
        .addFront => if (full) ui.removeFast(m, i) else try ui.addFront(m, points),
        .insertAt => if (full) ui.remove(m, 0) else try ui.insertAt(m, i, points),
        .duplicate => if (full) ui.remove(m, i) else try ui.duplicate(m, i),
        .remove => ui.remove(m, i),
        .removeFast => ui.removeFast(m, i),
        .clearDone => ui.clearDone(m),
        .replaceAll => if (points == 0) try ui.replaceAll(m) else ui.bump(m, i),
        .raise => ui.raise(m, i),
        .sortByPoints => ui.sortByPoints(m),
        .reverse => ui.reverse(m),
        .rotate => ui.rotate(m),
        .bump => ui.bump(m, i),
        .toggle => ui.toggle(m, i),
        .flag => ui.flag(m, i),
        .select => ui.select(m, i),
        .removeSelected => ui.removeSelected(m),
        .rename => try ui.rename(m, i, words[j % words.len]),
        .clearTitle => try ui.clearTitle(m, i),
        .swapTitles => ui.swapTitles(m, i, j),
        .copyTitle => try ui.copyTitle(m, i, j),
        .reset => try ui.reset(m, i, words[j % words.len]),
    }
}

test "setting a title runs that item's title view and nothing else" {
    var p: Both = undefined;
    try p.init();
    defer p.deinit();
    try p.fill(6);
    try p.act(.rename, 2, 4, 0);
    try p.new.show();
    try p.check();
    try t.expectEqual(1, p.new.board.core.stats.calls);
    try t.expectEqual(2, p.shown(2, 3).runs);
    // The same bytes from a different buffer are no change at all.
    var buffer: [13]u8 = undefined;
    @memcpy(&buffer, "milk and eggs");
    p.new.board.core.stats = .{};
    try ui.rename(&p.new.board, 2, &buffer);
    try p.new.show();
    try p.check();
    try t.expectEqual(0, p.new.board.core.stats.calls);
    try t.expectEqual(0, p.new.board.core.stats.edges);
    // The caller's buffer can change afterwards. The store has its own copy.
    try ui.rename(&p.new.board, 2, "eggs");
    buffer[0] = 'X';
    try t.expectEqualStrings("eggs", p.new.board.at(2).get().title);
}

test "titles move with their items and swap without being copied" {
    var p: Both = undefined;
    try p.init();
    defer p.deinit();
    try p.fill(6);
    const before = p.new.board.at(1).get().title.ptr;
    inline for (.{ Op.reverse, Op.rotate, Op.sortByPoints }) |op| try p.act(op, 0, 0, 0);
    try p.new.show();
    try p.check();
    // Count and first only. No title view ran, and no text was copied.
    try t.expectEqual(2, p.new.board.core.stats.calls);
    p.new.board.core.stats = .{};
    try p.act(.swapTitles, 0, 3, 0);
    try p.new.show();
    try p.check();
    try t.expectEqual(2, p.new.board.core.stats.calls);
    var found = false;
    for (p.new.board.order.items) |entry| found = found or entry.slot.value.title.ptr == before;
    try t.expect(found);
    p.new.board.core.stats = .{};
    try p.act(.duplicate, 3, 0, 0);
    try p.act(.reset, 0, 2, 0);
    try p.act(.copyTitle, 1, 1, 0);
    try p.new.show();
    try p.check();
}

test "a handle to a removed item is refused, and its slot's next owner is untouched" {
    var p: Both = undefined;
    try p.init();
    defer p.deinit();
    try p.fill(3);
    const board = &p.new.board;
    const kept = board.at(1);
    const points = kept.child("points");
    const title = kept.child("title");
    try t.expect(kept.valid());
    try p.act(.remove, 1, 0, 0);
    try p.new.show();
    try t.expect(!kept.valid() and !points.valid());
    // The slot is handed to the next item added.
    try p.act(.add, 0, 0, 4);
    try t.expectEqual(@intFromPtr(kept.ptr), @intFromPtr(board.at(2).ptr));
    points.set(99);
    try title.set("written through a dead handle");
    kept.child("flags").swap(board.at(0).child("flags"));
    try t.expectEqual(3, board.core.stats.stale);
    try p.new.show();
    try p.check();
    try t.expectEqual(4, board.at(2).get().points);
    try t.expectEqualStrings("", board.at(2).get().title);
    // A lookup by key says plainly that the item is gone.
    try t.expectEqual(null, board.item(2));
}

fn untitled(task: *d.Task, text: []const u8) void {
    task.title = text;
    task.points += 1;
}

fn scribble(task: *d.Task) void {
    @constCast(task.title)[0] = 'M';
}

test "borrowed text is copied when assigned" {
    var p: Both = undefined;
    try p.init();
    defer p.deinit();
    try p.fill(2);
    const board = &p.new.board;
    try board.at(0).borrow(untitled, .{"fresh bread"});
    plain_text.rename(&p.plain, 0, "fresh bread");
    plain_ui.bump(&p.plain, 0);
    try p.new.show();
    try p.check();
    // The item's points and title views, and first, which reads its points.
    try t.expectEqual(3, board.core.stats.calls);
}

// The second rule the store cannot enforce. Text is `[]const u8`, so changing
// its bytes in place takes a deliberate cast. Nothing sees it.
test "COUNTED RULE 2: bytes changed in place inside a text go unseen" {
    var p: Both = undefined;
    try p.init();
    defer p.deinit();
    try p.fill(2);
    const board = &p.new.board;
    const shown = p.shown(0, 3).value.?;
    try board.at(0).borrow(scribble, .{});
    try p.new.show();
    try t.expectEqualStrings("Milk", board.at(0).get().title);
    try t.expectEqual(shown, p.shown(0, 3).value.?);
    try t.expect(shown != views.code("Milk"));
}

test "a draft can hold text and owns nothing" {
    var draft = d.Task{ .id = 0 };
    const handle = h.plain(&draft);
    try handle.child("title").set("borrowed words");
    try handle.set(.{ .id = 7, .points = 2, .title = "other words" });
    try t.expectEqual(7, draft.id);
    try t.expectEqualStrings("other words", draft.title);
}

test "running out of memory while setting text changes nothing" {
    var p: Both = undefined;
    try p.init();
    defer p.deinit();
    try p.fill(2);
    const board = &p.new.board;
    var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    const real = board.core.a;
    board.core.a = failing.allocator();
    try t.expectError(error.OutOfMemory, ui.rename(board, 0, "this will not fit"));
    try t.expectError(error.OutOfMemory, ui.reset(board, 1, "nor will this"));
    board.core.a = real;
    try p.new.show();
    try t.expectEqualStrings("milk", board.at(0).get().title);
    // Reset wrote the leaves ahead of the text before it failed.
    try t.expectEqual(1, board.at(1).get().points);
    try t.expectEqualStrings("eggs", board.at(1).get().title);
    try t.expectEqual(1, p.shown(1, 2).value.?);
}

test "seeded differential with text against plain Zig" {
    var p: Both = undefined;
    try p.init();
    defer p.deinit();
    try p.fill(8);
    var prng = std.Random.DefaultPrng.init(0x0a_16_5e_ed);
    const random = prng.random();
    var exercised: [@typeInfo(Op).@"enum".field_names.len]bool = @splat(false);
    var total: h.Stats = .{};
    var spare_shape: usize = 0;
    var longest: usize = 0;

    for (0..4096) |batch| {
        p.new.board.core.stats = .{};
        var before: [3]usize = undefined;
        for (p.new.globals(), &before) |cell, *slot| slot.* = cell.runs - cell.changes;
        for (0..1 + @as(usize, random.int(u2))) |_| {
            const i = random.uintLessThan(usize, 26);
            const j = random.uintLessThan(usize, 26);
            const points = random.uintLessThan(u16, 9);
            const code = random.uintLessThan(u8, exercised.len);
            const op: Op = @fromBackingInt(@intCast(code));
            exercised[code] = true;
            errdefer std.debug.print("batch={d} action={s} i={d} j={d}\n", .{ batch, @tagName(op), i, j });
            try p.act(op, i, j, points);
        }
        const changes = try p.pending();
        try p.new.show();
        try p.check();
        const stats = p.new.board.core.stats;
        try t.expectEqual(changes, stats.patches);
        for (p.new.globals(), before) |cell, was| spare_shape += cell.runs - cell.changes - was;
        total.calls += stats.calls;
        total.patches += stats.patches;
        longest = @max(longest, p.plain.tasks.items.len);
        try t.expect(p.new.board.waiting.items.len <= 1);
    }
    for (exercised) |yes| try t.expect(yes);
    try t.expect(longest >= 20);
    try t.expectEqual(0, p.new.board.core.stats.stale);
    // Totals for this seed. Runs that changed nothing are count, first and
    // chosen rerunning on a change of shape, plus two values written back.
    try t.expectEqual(11769, total.patches);
    try t.expectEqual(14209, total.calls);
    try t.expectEqual(2438, spare_shape);
}
