//! Proof 015's trace on two builds at once. The old side is 015 as it stands:
//! plain handlers on a standard list, compared with a kept copy after each
//! event. The new side runs the handle versions of the same commands. State
//! must agree after every command and every view after every flush.
const std = @import("std");
const t = std.testing;
const od = @import("old_domain");
const r = @import("runtime");
const k = @import("keyed");
const old_ui = @import("old_handlers");
const old_views = @import("old_views");
const d = @import("domain");
const h = @import("store");
const ui = @import("handlers");
const views = @import("views");
const Board = views.Board;

const old_item_views = .{ old_views.done, old_views.urgent, old_views.points };
const OldEach = k.Each(old_item_views);
const New = @import("screen").Screen(.{ views.done, views.urgent, views.points });

fn plainRow(task: od.Task) [3]u16 {
    return .{ @intFromBool(task.flags.done), @intFromBool(task.flags.urgent), task.points };
}

fn plainFirst(m: *const od.Model) u16 {
    return if (m.tasks.items.len == 0) k.missing else m.tasks.items[0].points;
}

fn plainChosen(m: *const od.Model) u16 {
    const id = m.selected orelse return k.missing;
    for (m.tasks.items) |task| {
        if (task.id == id) return task.points;
    }
    return k.missing;
}

/// 015's screen, copied from its tests.
const Old = struct {
    c: k.Session,
    each: OldEach,
    count: *r.Cell,
    first: *r.Cell,
    chosen: *r.Cell,
    plain: od.Model = .{},

    fn init(self: *Old) !void {
        self.c = k.Session.init(t.allocator);
        self.each = .{ .c = &self.c };
        self.plain = .{};
        self.count = try self.c.store.mount(old_views.count, 0);
        self.first = try self.c.store.mount(old_views.first, 0);
        self.chosen = try self.c.store.mount(old_views.chosen, 0);
        try self.c.store.flush();
    }

    fn deinit(self: *Old) void {
        self.each.deinit();
        for (self.globals()) |cell| self.c.store.unmount(cell);
        self.c.deinit();
        self.plain.tasks.deinit(t.allocator);
    }

    fn show(self: *Old) !void {
        try self.each.reconcile();
        try self.c.store.flush();
    }

    fn globals(self: *Old) [3]*r.Cell {
        return .{ self.count, self.first, self.chosen };
    }

    fn wanted(self: *Old) [3]u16 {
        return .{ @intCast(self.plain.tasks.items.len), plainFirst(&self.plain), plainChosen(&self.plain) };
    }

    /// Views that survive this event and show the wrong thing, plus new views.
    fn pending(self: *Old) !usize {
        var want: std.AutoHashMapUnmanaged(u32, od.Task) = .empty;
        defer want.deinit(t.allocator);
        for (self.plain.tasks.items) |task| try want.put(t.allocator, task.id, task);
        var count: usize = 0;
        var kept: usize = 0;
        for (self.each.rows.items) |row| {
            const task = want.get(row.id) orelse continue;
            kept += 1;
            for (row.cells, plainRow(task)) |cell, value| {
                if (cell.value.? != value) count += 1;
            }
        }
        count += (want.count() - kept) * old_item_views.len;
        for (self.globals(), self.wanted()) |cell, value| {
            if (cell.value.? != value) count += 1;
        }
        return count;
    }
};

/// Both screens against the plain model.
const Pair = struct {
    old: Old,
    new: New,

    fn init(p: *Pair) !void {
        try p.old.init();
        try p.new.init(t.allocator);
    }

    fn deinit(p: *Pair) void {
        p.new.deinit();
        p.old.deinit();
    }

    fn state(p: *Pair) !void {
        const tasks = p.old.plain.tasks.items;
        const slots = p.new.board.order.items;
        try t.expectEqual(tasks.len, slots.len);
        for (tasks, slots) |task, entry| {
            const slot = entry.slot;
            try t.expectEqual(task.id, slot.key);
            try t.expectEqual(task.id, slot.value.id);
            try t.expectEqual(task.flags.done, slot.value.flags.done);
            try t.expectEqual(task.flags.urgent, slot.value.flags.urgent);
            try t.expectEqual(task.points, slot.value.points);
        }
        try t.expectEqual(p.old.plain.next_id, p.new.board.data.next_id);
        try t.expectEqual(p.old.plain.selected, p.new.board.data.selected);
    }

    fn show(p: *Pair) !void {
        try p.old.show();
        try p.new.show();
    }

    fn check(p: *Pair) !void {
        try p.state();
        const tasks = p.old.plain.tasks.items;
        try t.expectEqualSlices(od.Task, tasks, p.old.c.store.data.tasks.items);
        try t.expectEqual(tasks.len, p.old.each.rows.items.len);
        try t.expectEqual(tasks.len, p.new.each.rows.items.len);
        for (tasks, p.old.each.rows.items, p.new.each.rows.items) |task, was, now| {
            try t.expectEqual(task.id, was.id);
            try t.expectEqual(task.id, now.key);
            for (was.cells, now.cells, plainRow(task)) |theirs, ours, value| {
                try t.expectEqual(value, theirs.value.?);
                try t.expectEqual(value, ours.value.?);
            }
        }
        for (p.old.globals(), p.new.globals(), p.old.wanted()) |theirs, ours, value| {
            try t.expectEqual(value, theirs.value.?);
            try t.expectEqual(value, ours.value.?);
        }
    }

    fn reset(p: *Pair) void {
        p.old.c.store.stats = .{};
        p.new.board.core.stats = .{};
    }

    fn fill(p: *Pair, n: usize) !void {
        for (0..n) |i| try p.act(.add, 0, @intCast(i * 5 % 7));
        try p.show();
        try p.check();
        p.reset();
    }

    /// One command on all three: the plain model, 015's session, the handles.
    fn act(p: *Pair, op: Op, i: usize, points: u16) !void {
        try apply(&p.old.plain, t.allocator, op, i, points);
        try p.old.c.call(apply, .{ t.allocator, op, i, points });
        try applyNew(&p.new.board, op, i, points);
        try p.state();
    }
};

const Op = enum { add, addFront, insertAt, duplicate, remove, removeFast, clearDone, replaceAll, raise, sortByPoints, reverse, rotate, bump, toggle, flag, select, removeSelected };

fn apply(m: *od.Model, gpa: std.mem.Allocator, op: Op, i: usize, points: u16) !void {
    // Keep the list small enough that every position is exercised often.
    const full = m.tasks.items.len >= 24;
    switch (op) {
        .add => if (full) old_ui.remove(m, i) else try old_ui.add(m, gpa, points),
        .addFront => if (full) old_ui.removeFast(m, i) else try old_ui.addFront(m, gpa, points),
        .insertAt => if (full) old_ui.remove(m, 0) else try old_ui.insertAt(m, gpa, i, points),
        .duplicate => if (full) old_ui.remove(m, i) else try old_ui.duplicate(m, gpa, i),
        .remove => old_ui.remove(m, i),
        .removeFast => old_ui.removeFast(m, i),
        .clearDone => old_ui.clearDone(m),
        .replaceAll => if (points == 0) try old_ui.replaceAll(m, gpa) else old_ui.bump(m, i),
        .raise => old_ui.raise(m, i),
        .sortByPoints => old_ui.sortByPoints(m),
        .reverse => old_ui.reverse(m),
        .rotate => old_ui.rotate(m),
        .bump => old_ui.bump(m, i),
        .toggle => old_ui.toggle(m, i),
        .flag => old_ui.flag(m, i),
        .select => old_ui.select(m, i),
        .removeSelected => old_ui.removeSelected(m),
    }
}

fn applyNew(m: *Board, op: Op, i: usize, points: u16) !void {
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
    }
}

// The counts asserted below are the ones 015's own tests assert.
test "reordering runs no item view" {
    var p: Pair = undefined;
    try p.init();
    defer p.deinit();
    try p.fill(6);
    const mounted = p.new.each.mounted;
    inline for (.{ Op.sortByPoints, Op.reverse, Op.rotate }) |op| {
        try p.act(op, 0, 0);
        try p.show();
        try p.check();
    }
    try p.act(.raise, 3, 0);
    try p.show();
    try p.check();
    try t.expectEqual(mounted, p.new.each.mounted);
    try t.expectEqual(0, p.new.each.unmounted);
    // Only the two readers of the list's shape ran: count and first.
    try t.expectEqual(8, p.old.c.store.stats.calls);
    try t.expectEqual(8, p.new.board.core.stats.calls);
}

test "an insert mounts one row and a removal unmounts one" {
    var p: Pair = undefined;
    try p.init();
    defer p.deinit();
    try p.fill(5);
    try p.act(.addFront, 0, 9);
    try p.show();
    try p.check();
    try t.expectEqual(6, p.new.each.mounted);
    // Three views for the new row, plus count and first.
    try t.expectEqual(5, p.new.board.core.stats.calls);
    p.reset();
    try p.act(.remove, 3, 0);
    try p.show();
    try p.check();
    try t.expectEqual(1, p.new.each.unmounted);
    try t.expectEqual(2, p.new.board.core.stats.calls);
    p.reset();
    try p.act(.insertAt, 2, 4);
    try p.act(.duplicate, 0, 0);
    try p.show();
    try p.check();
    try t.expectEqual(8, p.new.each.mounted);
    try t.expectEqual(8, p.new.board.core.stats.calls);
}

test "a view bound to one item follows it and reports its removal" {
    var p: Pair = undefined;
    try p.init();
    defer p.deinit();
    try p.fill(5);
    try p.act(.select, 1, 0);
    try p.show();
    try p.check();
    const chosen = p.new.chosen;
    try t.expectEqual(5, chosen.value.?);
    const runs = chosen.runs;
    // Moving the item, or changing others, leaves its follower alone.
    try p.act(.reverse, 0, 0);
    try p.act(.addFront, 0, 2);
    try p.act(.bump, 0, 0);
    try p.act(.remove, 5, 0);
    try p.show();
    try p.check();
    try t.expectEqual(runs, chosen.runs);
    try p.act(.bump, 4, 0);
    try p.show();
    try p.check();
    try t.expectEqual(6, chosen.value.?);
    try t.expectEqual(runs + 1, chosen.runs);
    const taken = p.old.plain.tasks.items[4];
    try p.act(.removeSelected, 0, 0);
    try p.show();
    try p.check();
    try t.expectEqual(k.missing, chosen.value.?);
    // Undo puts the same key back somewhere else, and the follower finds it.
    try old_ui.putBack(&p.old.plain, t.allocator, 0, taken);
    try p.old.c.call(old_ui.putBack, .{ t.allocator, 0, taken });
    try ui.putBack(&p.new.board, 0, .{ .id = taken.id, .flags = .{ .done = taken.flags.done, .urgent = taken.flags.urgent }, .points = taken.points });
    try p.show();
    try p.check();
    try t.expectEqual(6, chosen.value.?);
    try p.act(.removeSelected, 0, 0);
    try p.show();
    try p.check();
    // The position it left has a new occupant. The follower stays absent.
    try p.act(.insertAt, 4, 6);
    try p.act(.bump, 4, 0);
    try p.show();
    try p.check();
    try t.expectEqual(k.missing, chosen.value.?);
    try t.expectEqual(runs + 4, chosen.runs);
    try t.expectEqual(p.old.chosen.runs, chosen.runs);
}

test "a handler that fails still has its changes shown" {
    var p: Pair = undefined;
    try p.init();
    defer p.deinit();
    try p.fill(2);
    try t.expectError(error.Rejected, old_ui.addThenFail(&p.old.plain, t.allocator));
    try t.expectError(error.Rejected, p.old.c.call(old_ui.addThenFail, .{t.allocator}));
    try t.expectError(error.Rejected, ui.addThenFail(&p.new.board));
    try p.show();
    try p.check();
    try t.expectEqual(3, p.new.each.rows.items.len);
}

test "replacing the whole list remounts everything and keeps nothing stale" {
    var p: Pair = undefined;
    try p.init();
    defer p.deinit();
    try p.fill(4);
    try p.act(.select, 2, 0);
    try p.act(.replaceAll, 0, 0);
    try p.show();
    try p.check();
    try t.expectEqual(4, p.new.each.unmounted);
    try t.expectEqual(6, p.new.each.mounted);
    try p.act(.clearDone, 0, 0);
    try p.act(.toggle, 0, 0);
    try p.act(.clearDone, 0, 0);
    try p.show();
    try p.check();
    try t.expectEqual(1, p.new.each.rows.items.len);
    // Absent keys are released once nothing reads them. One is still read:
    // the selected task is gone and the chosen view waits for it.
    try t.expectEqual(2, p.new.board.keys.count());
    try t.expectEqual(1, p.new.board.waiting.items.len);
    try p.act(.select, 0, 0);
    try p.show();
    try p.check();
    try t.expectEqual(1, p.new.board.keys.count());
    try t.expectEqual(0, p.new.board.waiting.items.len);
}

test "an insert with a key already present is refused" {
    var p: Pair = undefined;
    try p.init();
    defer p.deinit();
    try p.fill(3);
    const key = p.new.board.keyAt(1);
    try t.expectError(error.DuplicateKey, p.new.board.insert(0, key, .{ .id = key }));
    try p.show();
    try p.check();
}

// 015's seed, commands and batches. In 015 half the batches compare once
// after several commands. Handles have no comparison, so each batch is simply
// several commands and one flush.
test "seeded differential beside 015's compare-after build" {
    var p: Pair = undefined;
    try p.init();
    defer p.deinit();
    try p.fill(8);
    var prng = std.Random.DefaultPrng.init(0x0a_15_5e_ed);
    const random = prng.random();
    var exercised: [@typeInfo(Op).@"enum".field_names.len]bool = @splat(false);
    var theirs: r.Stats = .{};
    var ours: h.Stats = .{};
    var extra: usize = 0;
    var fewer: usize = 0;
    var longest: usize = 0;

    for (0..4096) |batch| {
        p.reset();
        const together = random.boolean();
        for (0..1 + @as(usize, random.int(u2))) |_| {
            const i = random.uintLessThan(usize, 26);
            const points = random.uintLessThan(u16, 9);
            const code = random.uintLessThan(u8, exercised.len);
            const op: Op = @fromBackingInt(@intCast(code));
            exercised[code] = true;
            errdefer std.debug.print("batch={d} action={s} row={d}\n", .{ batch, @tagName(op), i });
            try apply(&p.old.plain, t.allocator, op, i, points);
            if (together) {
                try apply(&p.old.c.store.data, t.allocator, op, i, points);
            } else {
                try p.old.c.call(apply, .{ t.allocator, op, i, points });
            }
            try applyNew(&p.new.board, op, i, points);
            try p.state();
        }
        if (together) try p.old.c.commit();
        const changes = try p.old.pending();
        try p.show();
        try p.check();
        const was = p.old.c.store.stats;
        const now = p.new.board.core.stats;
        // The same view updates, which is every one plain Zig calls for.
        try t.expectEqual(changes, was.patches);
        try t.expectEqual(changes, now.patches);
        if (now.calls > was.calls) extra += now.calls - was.calls else fewer += was.calls - now.calls;
        theirs.calls += was.calls;
        theirs.patches += was.patches;
        ours.calls += now.calls;
        ours.patches += now.patches;
        longest = @max(longest, p.old.plain.tasks.items.len);
        // Nothing absent is kept once its readers are gone.
        try t.expect(p.new.board.waiting.items.len <= 1);
        try t.expect(p.new.board.keys.count() <= p.new.board.order.items.len + 1);
    }
    for (exercised) |yes| try t.expect(yes);
    try t.expect(longest >= 20);
    try t.expectEqual(0, p.new.board.core.stats.stale);
    try t.expectEqual(p.old.each.mounted, p.new.each.mounted);
    try t.expectEqual(p.old.each.unmounted, p.new.each.unmounted);
    // Totals for this seed. 015's own test pins the first two.
    try t.expectEqual(11459, theirs.patches);
    try t.expectEqual(14209, theirs.calls);
    try t.expectEqual(11459, ours.patches);
    // The handle build ran 31 views that compare-after did not: values written
    // and written back within one batch. It never ran fewer.
    try t.expectEqual(14240, ours.calls);
    try t.expectEqual(31, extra);
    try t.expectEqual(0, fewer);
}
