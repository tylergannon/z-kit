//! The same handlers run on a plain model and through the keyed session. After
//! every flush the mounted rows must equal a from-scratch reading of the plain
//! model, in order, and no item view may run without changing what it shows.
const std = @import("std");
const t = std.testing;
const d = @import("domain");
const r = @import("runtime");
const k = @import("keyed");
const ui = @import("handlers");
const views = @import("views");

const item_views = .{ views.done, views.urgent, views.points };
const Each = k.Each(item_views);

fn plainRow(task: d.Task) [item_views.len]u16 {
    return .{ @intFromBool(task.flags.done), @intFromBool(task.flags.urgent), task.points };
}

fn plainFirst(m: *const d.Model) u16 {
    return if (m.tasks.items.len == 0) k.missing else m.tasks.items[0].points;
}

fn plainChosen(m: *const d.Model) u16 {
    const id = m.selected orelse return k.missing;
    for (m.tasks.items) |task| {
        if (task.id == id) return task.points;
    }
    return k.missing;
}

const Screen = struct {
    c: k.Session,
    each: Each,
    count: *r.Cell,
    first: *r.Cell,
    chosen: *r.Cell,
    plain: d.Model = .{},

    /// Fills in place: views find the session from the store's address.
    fn init(self: *Screen) !void {
        self.c = k.Session.init(t.allocator);
        self.each = .{ .c = &self.c };
        self.plain = .{};
        self.count = try self.c.store.mount(views.count, 0);
        self.first = try self.c.store.mount(views.first, 0);
        self.chosen = try self.c.store.mount(views.chosen, 0);
        try self.c.store.flush();
    }

    fn deinit(self: *Screen) void {
        self.each.deinit();
        for ([_]*r.Cell{ self.count, self.first, self.chosen }) |cell| self.c.store.unmount(cell);
        self.c.deinit();
        self.plain.tasks.deinit(t.allocator);
    }

    /// One event: the handler on both models, then the comparison.
    fn act(self: *Screen, comptime f: anytype, args: anytype) !void {
        var full: std.meta.ArgsTuple(@TypeOf(f)) = undefined;
        full[0] = &self.plain;
        inline for (0..args.len) |j| full[j + 1] = args[j];
        const out = @call(.auto, f, full);
        if (@typeInfo(@TypeOf(out)) == .error_union) try out;
        try self.c.call(f, args);
    }

    fn show(self: *Screen) !void {
        try self.each.reconcile();
        try self.c.store.flush();
    }

    fn globals(self: *Screen) [3]*r.Cell {
        return .{ self.count, self.first, self.chosen };
    }

    fn wanted(self: *Screen) [3]u16 {
        return .{ @intCast(self.plain.tasks.items.len), plainFirst(&self.plain), plainChosen(&self.plain) };
    }

    /// Views that survive this event and show the wrong thing, plus new views.
    fn pending(self: *Screen) !usize {
        var want: std.AutoHashMapUnmanaged(u32, d.Task) = .empty;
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
        count += (want.count() - kept) * item_views.len;
        for (self.globals(), self.wanted()) |cell, value| {
            if (cell.value.? != value) count += 1;
        }
        return count;
    }

    fn check(self: *Screen) !void {
        const tasks = self.plain.tasks.items;
        try t.expectEqualSlices(d.Task, tasks, self.c.store.data.tasks.items);
        try t.expectEqual(self.plain.selected, self.c.store.data.selected);
        try t.expectEqual(tasks.len, self.each.rows.items.len);
        for (tasks, self.each.rows.items) |task, row| {
            try t.expectEqual(task.id, row.id);
            for (row.cells, plainRow(task)) |cell, value| try t.expectEqual(value, cell.value.?);
        }
        for (self.globals(), self.wanted()) |cell, value| try t.expectEqual(value, cell.value.?);
    }
};

fn fill(s: *Screen, n: usize) !void {
    for (0..n) |i| try s.act(ui.add, .{ t.allocator, @as(u16, @intCast(i * 5 % 7)) });
    try s.show();
    try s.check();
    s.c.store.stats = .{};
}

test "reordering runs no item view" {
    var s: Screen = undefined;
    try s.init();
    defer s.deinit();
    try fill(&s, 6);
    const mounted = s.each.mounted;
    inline for (.{ ui.sortByPoints, ui.reverse, ui.rotate }) |f| {
        try s.act(f, .{});
        try s.show();
        try s.check();
    }
    try s.act(ui.raise, .{3});
    try s.show();
    try s.check();
    try t.expectEqual(mounted, s.each.mounted);
    try t.expectEqual(0, s.each.unmounted);
    // Only the two readers of the list's shape ran: count and first.
    try t.expectEqual(8, s.c.store.stats.calls);
    try t.expectEqual(6, s.count.runs);
    try t.expectEqual(6, s.first.runs);
}

test "an insert mounts one row and a removal unmounts one" {
    var s: Screen = undefined;
    try s.init();
    defer s.deinit();
    try fill(&s, 5);
    try s.act(ui.addFront, .{ t.allocator, 9 });
    try s.show();
    try s.check();
    try t.expectEqual(6, s.each.mounted);
    // Three views for the new row, plus count and first.
    try t.expectEqual(5, s.c.store.stats.calls);
    s.c.store.stats = .{};
    try s.act(ui.remove, .{3});
    try s.show();
    try s.check();
    try t.expectEqual(1, s.each.unmounted);
    try t.expectEqual(2, s.c.store.stats.calls);
    s.c.store.stats = .{};
    try s.act(ui.insertAt, .{ t.allocator, 2, 4 });
    try s.act(ui.duplicate, .{ t.allocator, 0 });
    try s.show();
    try s.check();
    try t.expectEqual(8, s.each.mounted);
    try t.expectEqual(8, s.c.store.stats.calls);
}

test "a view bound to one item follows it and reports its removal" {
    var s: Screen = undefined;
    try s.init();
    defer s.deinit();
    try fill(&s, 5);
    try s.act(ui.select, .{1});
    try s.show();
    try s.check();
    try t.expectEqual(5, s.chosen.value.?);
    const runs = s.chosen.runs;
    // Moving the item, or changing others, leaves its follower alone.
    try s.act(ui.reverse, .{});
    try s.act(ui.addFront, .{ t.allocator, 2 });
    try s.act(ui.bump, .{0});
    try s.act(ui.remove, .{5});
    try s.show();
    try s.check();
    try t.expectEqual(runs, s.chosen.runs);
    try s.act(ui.bump, .{4});
    try s.show();
    try s.check();
    try t.expectEqual(6, s.chosen.value.?);
    try t.expectEqual(runs + 1, s.chosen.runs);
    const taken = s.plain.tasks.items[4];
    try s.act(ui.removeSelected, .{});
    try s.show();
    try s.check();
    try t.expectEqual(k.missing, s.chosen.value.?);
    // Undo puts the same key back somewhere else, and the follower finds it.
    try s.act(ui.putBack, .{ t.allocator, 0, taken });
    try s.show();
    try s.check();
    try t.expectEqual(6, s.chosen.value.?);
    try s.act(ui.removeSelected, .{});
    try s.show();
    try s.check();
    // The position it left has a new occupant. The follower stays absent.
    try s.act(ui.insertAt, .{ t.allocator, 4, 6 });
    try s.act(ui.bump, .{4});
    try s.show();
    try s.check();
    try t.expectEqual(k.missing, s.chosen.value.?);
    try t.expectEqual(runs + 4, s.chosen.runs);
}

test "an edit and a move in one event run only the edited view" {
    var s: Screen = undefined;
    try s.init();
    defer s.deinit();
    try fill(&s, 8);
    inline for (.{ &s.plain, &s.c.store.data }) |m| {
        ui.toggle(m, 6);
        ui.reverse(m);
        ui.remove(m, 0);
        try ui.add(m, t.allocator, 3);
    }
    try s.c.commit();
    const before = s.first.runs + s.count.runs;
    try s.show();
    try s.check();
    // One changed flag, three views for the new row, and the two shape readers.
    try t.expectEqual(6, s.c.store.stats.calls);
    try t.expectEqual(2, s.first.runs + s.count.runs - before);
}

test "a handler that fails still has its changes shown" {
    var s: Screen = undefined;
    try s.init();
    defer s.deinit();
    try fill(&s, 2);
    try t.expectError(error.Rejected, ui.addThenFail(&s.plain, t.allocator));
    try t.expectError(error.Rejected, s.c.call(ui.addThenFail, .{t.allocator}));
    try s.show();
    try s.check();
    try t.expectEqual(3, s.each.rows.items.len);
}

test "replacing the whole list remounts everything and keeps nothing stale" {
    var s: Screen = undefined;
    try s.init();
    defer s.deinit();
    try fill(&s, 4);
    try s.act(ui.select, .{2});
    try s.act(ui.replaceAll, .{t.allocator});
    try s.show();
    try s.check();
    try t.expectEqual(4, s.each.unmounted);
    try t.expectEqual(6, s.each.mounted);
    try s.act(ui.clearDone, .{});
    try s.act(ui.toggle, .{0});
    try s.act(ui.clearDone, .{});
    try s.show();
    try s.check();
    try t.expectEqual(1, s.each.rows.items.len);
}

const Op = enum { add, addFront, insertAt, duplicate, remove, removeFast, clearDone, replaceAll, raise, sortByPoints, reverse, rotate, bump, toggle, flag, select, removeSelected };

fn apply(m: *d.Model, gpa: std.mem.Allocator, op: Op, i: usize, points: u16) !void {
    // Keep the list small enough that every position is exercised often.
    const full = m.tasks.items.len >= 24;
    switch (op) {
        .add => if (full) ui.remove(m, i) else try ui.add(m, gpa, points),
        .addFront => if (full) ui.removeFast(m, i) else try ui.addFront(m, gpa, points),
        .insertAt => if (full) ui.remove(m, 0) else try ui.insertAt(m, gpa, i, points),
        .duplicate => if (full) ui.remove(m, i) else try ui.duplicate(m, gpa, i),
        .remove => ui.remove(m, i),
        .removeFast => ui.removeFast(m, i),
        .clearDone => ui.clearDone(m),
        .replaceAll => if (points == 0) try ui.replaceAll(m, gpa) else ui.bump(m, i),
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

// Half the batches compare after every command. The other half apply several
// commands to the live list and compare once, as one event doing several things.
test "seeded differential over add, remove, reorder and edit" {
    var s: Screen = undefined;
    try s.init();
    defer s.deinit();
    try fill(&s, 8);
    var prng = std.Random.DefaultPrng.init(0x0a_15_5e_ed);
    const random = prng.random();
    var exercised: [@typeInfo(Op).@"enum".field_names.len]bool = @splat(false);
    var total: r.Stats = .{};
    var idle: usize = 0;
    var longest: usize = 0;
    var undone: usize = 0;

    for (0..4096) |batch| {
        s.c.store.stats = .{};
        var before: [3]usize = undefined;
        for (s.globals(), &before) |cell, *slot| slot.* = cell.runs - cell.changes;
        const together = random.boolean();
        for (0..1 + @as(usize, random.int(u2))) |_| {
            const i = random.uintLessThan(usize, 26);
            const points = random.uintLessThan(u16, 9);
            const code = random.uintLessThan(u8, exercised.len);
            const op: Op = @fromBackingInt(@intCast(code));
            exercised[code] = true;
            errdefer std.debug.print("batch={d} action={s} row={d}\n", .{ batch, @tagName(op), i });
            try apply(&s.plain, t.allocator, op, i, points);
            if (together) {
                try apply(&s.c.store.data, t.allocator, op, i, points);
            } else {
                try s.c.call(apply, .{ t.allocator, op, i, points });
                try t.expectEqualSlices(d.Task, s.plain.tasks.items, s.c.store.data.tasks.items);
            }
        }
        if (together) try s.c.commit();
        const changes = try s.pending();
        try s.show();
        try s.check();
        try t.expectEqual(changes, s.c.store.stats.patches);
        // After a single comparison, any run that changed nothing belongs to
        // count, first or chosen. Several comparisons before one flush can wake
        // an item view for a change that was later undone.
        var spare: usize = 0;
        for (s.globals(), before) |cell, was| spare += cell.runs - cell.changes - was;
        const unchanged = s.c.store.stats.calls - s.c.store.stats.patches;
        if (together) try t.expectEqual(spare, unchanged) else undone += unchanged - spare;
        total.calls += s.c.store.stats.calls;
        total.patches += s.c.store.stats.patches;
        idle += spare;
        longest = @max(longest, s.plain.tasks.items.len);
    }
    for (exercised) |yes| try t.expect(yes);
    try t.expect(longest >= 20);
    try t.expect(s.each.unmounted > 1000 and s.each.placed > 1000);
    // Totals for this seed. Spare runs are count and first rerunning on a
    // change of shape that left their own value alone.
    try t.expectEqual(14209, total.calls);
    try t.expectEqual(11459, total.patches);
    try t.expectEqual(2749, idle);
    try t.expectEqual(1, undone);
}
