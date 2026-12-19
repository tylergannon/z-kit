//! Proof 013's sixteen commands on four builds at once: plain Zig, 014's
//! compare-after session, 013's own rewrite, and the handle store. After every
//! command the state must agree, and after every flush the views must.
const std = @import("std");
const t = std.testing;
const d = @import("domain");
const r = @import("runtime");
const raw = @import("raw");
const rewritten = @import("lowered");
const Session = @import("control").Session;
const h = @import("store");
const ui = @import("board");
const mixed = @import("handled");

const Op = enum { both, live, ordinary, backup, scratch, previous, deposit, withdraw, transfer, between, same, choose, flip, route, captured, markChosen };

fn plain(root: *d.Model, drafts: *[2]d.Task, i: usize, op: Op) ?u16 {
    switch (op) {
        .both => raw.both(root, &drafts[0], i),
        .live => raw.live(root, i),
        .ordinary => raw.ordinary(&drafts[0]),
        .backup => raw.backup(root, i),
        .scratch => return raw.scratch(root, i),
        .previous => raw.previous(root, i),
        .deposit => raw.deposit(root, &drafts[0], i),
        .withdraw => raw.withdraw(root, &drafts[0], i),
        .transfer => raw.transfer(root, i),
        .between => raw.between(&drafts[0], &drafts[1]),
        .same => raw.between(&drafts[0], &drafts[0]),
        .choose => raw.choose(root, i),
        .flip => raw.flip(root),
        .captured => raw.captured(root, &drafts[0], i),
        .route => raw.route(root, &drafts[1], i),
        .markChosen => raw.markChosen(root, i),
    }
    return null;
}

fn compared(c: *Session, drafts: *[2]d.Task, i: usize, op: Op) ?u16 {
    switch (op) {
        .both => c.call(raw.both, .{ &drafts[0], i }),
        .live => c.call(raw.live, .{i}),
        .ordinary => c.call(raw.ordinary, .{&drafts[0]}),
        .backup => c.call(raw.backup, .{i}),
        .scratch => return c.call(raw.scratch, .{i}),
        .previous => c.call(raw.previous, .{i}),
        .deposit => c.call(raw.deposit, .{ &drafts[0], i }),
        .withdraw => c.call(raw.withdraw, .{ &drafts[0], i }),
        .transfer => c.call(raw.transfer, .{i}),
        .between => c.call(raw.between, .{ &drafts[0], &drafts[1] }),
        .same => c.call(raw.between, .{ &drafts[0], &drafts[0] }),
        .choose => c.call(raw.choose, .{i}),
        .flip => c.call(raw.flip, .{}),
        .captured => c.call(raw.captured, .{ &drafts[0], i }),
        .route => c.call(raw.route, .{ &drafts[1], i }),
        .markChosen => c.call(raw.markChosen, .{i}),
    }
    return null;
}

fn lowered(s: *r.Store, drafts: *[2]d.Task, i: usize, op: Op) ?u16 {
    switch (op) {
        .both => rewritten.both(s, &drafts[0], i),
        .live => rewritten.live(s, i),
        .ordinary => rewritten.ordinary(&drafts[0]),
        .backup => rewritten.backup(s, i),
        .scratch => return rewritten.scratch(s, i),
        .previous => rewritten.previous(s, i),
        .deposit => rewritten.deposit(s, &drafts[0], i),
        .withdraw => rewritten.withdraw(s, &drafts[0], i),
        .transfer => rewritten.transfer(s, i),
        .between => rewritten.between(&drafts[0], &drafts[1]),
        .same => rewritten.between(&drafts[0], &drafts[0]),
        .choose => rewritten.choose(s, i),
        .flip => rewritten.flip(s),
        .captured => rewritten.captured(s, &drafts[0], i),
        .route => rewritten.route(s, &drafts[1], i),
        .markChosen => rewritten.markChosen(s, i),
    }
    return null;
}

/// A draft is a plain local value. The host wraps it where it calls.
fn handled(b: *ui.Board, drafts: *[2]d.Task, i: usize, op: Op) ?u16 {
    const one = h.plain(&drafts[0]);
    const two = h.plain(&drafts[1]);
    switch (op) {
        .both => mixed.both(b, one, i),
        .live => mixed.live(b, i),
        .ordinary => mixed.ordinary(one),
        .backup => mixed.backup(b, i),
        .scratch => return mixed.scratch(b, i),
        .previous => mixed.previous(b, i),
        .deposit => mixed.deposit(b, one, i),
        .withdraw => mixed.withdraw(b, one, i),
        .transfer => mixed.transfer(b, i),
        .between => mixed.between(one, two),
        .same => mixed.between(one, one),
        .choose => mixed.choose(b, i),
        .flip => mixed.flip(b),
        .captured => mixed.captured(b, one, i),
        .route => mixed.route(b, two, i),
        .markChosen => mixed.markChosen(b, i),
    }
    return null;
}

const names = .{ "done", "archived", "points", "urgent" };

fn mountOld(s: *r.Store, cells: *std.ArrayList(*r.Cell), n: usize) !void {
    try cells.ensureTotalCapacity(t.allocator, n * names.len);
    inline for (names) |name| for (0..n) |i| {
        cells.appendAssumeCapacity(try s.mount(@field(rewritten, name), i));
    };
    try s.flush();
}

fn unmountOld(s: *r.Store, cells: *std.ArrayList(*r.Cell)) void {
    for (cells.items) |cell| s.unmount(cell);
    cells.deinit(t.allocator);
}

fn mountAll(b: *ui.Board, cells: *std.ArrayList(*h.Cell), n: usize) !void {
    try cells.ensureTotalCapacity(t.allocator, n * names.len);
    inline for (names) |name| for (0..n) |i| {
        cells.appendAssumeCapacity(try b.mount(@field(ui, name), @intCast(i)));
    };
    try b.flush();
}

fn unmountAll(b: *ui.Board, cells: *std.ArrayList(*h.Cell)) void {
    for (cells.items) |cell| b.unmount(cell);
    cells.deinit(t.allocator);
}

/// Views that do not show what plain Zig reads from the plain model.
fn stale(model: *d.Model, cells: anytype, n: usize) usize {
    var count: usize = 0;
    inline for (names, 0..) |name, column| {
        for (0..n) |i| {
            if (cells[column * n + i].value.? != @field(raw, name)(model, i)) count += 1;
        }
    }
    return count;
}

fn expectRows(rows: []const d.Task, b: *ui.Board) !void {
    try t.expectEqual(rows.len, b.order.items.len);
    for (rows, b.order.items) |row, entry| try t.expectEqual(row, entry.slot.value);
}

// Same seed, commands and per-batch checks as 013 and 014.
test "seeded differential against plain Zig, compare-after and 013's rewrite" {
    const n = 8;
    var c = try Session.init(t.allocator, n);
    defer c.deinit();
    const s = &c.store;
    var q13 = try r.Store.init(t.allocator, n);
    defer q13.deinit();
    var rows: [n]d.Task = @splat(.{});
    rows[0].points = std.math.maxInt(u16);
    rows[3].flags.urgent = true;
    @memcpy(s.data.tasks, &rows);
    @memcpy(q13.data.tasks, &rows);
    c.commit();
    var b: ui.Board = undefined;
    b.init(t.allocator, .{});
    defer b.deinit();
    try ui.fill(&b, &rows);

    var model = d.Model{ .tasks = &rows };
    var expected = [_]d.Task{ .{ .points = 1 }, .{ .points = 65535 } };
    var actual = expected;
    var theirs = expected;
    var ours = expected;
    var cells: std.ArrayList(*r.Cell) = .empty;
    defer unmountOld(s, &cells);
    try mountOld(s, &cells, n);
    var cells13: std.ArrayList(*r.Cell) = .empty;
    defer unmountOld(&q13, &cells13);
    try mountOld(&q13, &cells13, n);
    var mine: std.ArrayList(*h.Cell) = .empty;
    defer unmountAll(&b, &mine);
    try mountAll(&b, &mine, n);

    var prng = std.Random.DefaultPrng.init(0x0a_13_5e_ed);
    const random = prng.random();
    var exercised: [@typeInfo(Op).@"enum".field_names.len]bool = @splat(false);
    var calls: [3]usize = @splat(0);
    var patches: usize = 0;
    var extra: usize = 0;

    for (0..4096) |batch| {
        s.stats = .{};
        q13.stats = .{};
        b.core.stats = .{};
        for (0..1 + @as(usize, random.int(u2))) |_| {
            const i = random.uintLessThan(usize, n);
            const code = random.uintLessThan(u8, exercised.len);
            const op: Op = @fromBackingInt(@intCast(code));
            exercised[code] = true;
            errdefer std.debug.print("batch={d} action={s} row={d}\n", .{ batch, @tagName(op), i });
            const want = plain(&model, &expected, i, op);
            try t.expectEqual(want, compared(&c, &actual, i, op));
            try t.expectEqual(want, lowered(&q13, &theirs, i, op));
            try t.expectEqual(want, handled(&b, &ours, i, op));
            try t.expectEqualSlices(d.Task, &expected, &actual);
            try t.expectEqualSlices(d.Task, &expected, &ours);
            try t.expectEqualSlices(d.Task, &rows, s.data.tasks);
            try expectRows(&rows, &b);
            try t.expectEqual(model.selected, b.data.selected);
            try t.expectEqual(model.open, b.data.open);
        }
        const changes = stale(&model, cells.items, n);
        try t.expectEqual(changes, stale(&model, mine.items, n));
        try s.flush();
        try q13.flush();
        try b.flush();
        // The same view updates on all three, and none left stale.
        try t.expectEqual(changes, s.stats.patches);
        try t.expectEqual(changes, q13.stats.patches);
        try t.expectEqual(changes, b.core.stats.patches);
        try t.expectEqual(0, stale(&model, mine.items, n));
        // A view the handle build ran and compare-after did not is one whose
        // value was written and written back within the batch.
        try t.expect(b.core.stats.calls >= s.stats.calls);
        extra += b.core.stats.calls - s.stats.calls;
        // Never a view that 013's rewrite would have left alone.
        try t.expectEqual(q13.stats.calls, b.core.stats.calls);
        calls[0] += s.stats.calls;
        calls[1] += q13.stats.calls;
        calls[2] += b.core.stats.calls;
        patches += changes;
    }
    for (exercised) |yes| try t.expect(yes);
    try t.expectEqual(0, b.core.stats.stale);
    // Totals for this seed.
    try t.expectEqual(5296, patches);
    try t.expectEqual(5463, calls[0]);
    try t.expectEqual(5572, calls[1]);
    try t.expectEqual(5572, calls[2]);
    try t.expectEqual(109, extra);
}

test "a draft is never announced, whatever is done to it" {
    var b: ui.Board = undefined;
    b.init(t.allocator, .{});
    defer b.deinit();
    try ui.fill(&b, &.{ .{}, .{} });
    var cells: std.ArrayList(*h.Cell) = .empty;
    defer unmountAll(&b, &cells);
    try mountAll(&b, &cells, 2);
    b.core.stats = .{};
    var draft = d.Task{};
    var other = d.Task{ .points = 9 };
    mixed.ordinary(h.plain(&draft));
    mixed.between(h.plain(&other), h.plain(&draft));
    try t.expectEqual(d.Task{ .flags = .{ .done = true }, .points = 2 }, draft);
    try t.expectEqual(8, other.points);
    try b.flush();
    try t.expectEqual(h.Stats{}, b.core.stats);
}

test "one helper body serves a live row or a draft, chosen while running" {
    var b: ui.Board = undefined;
    b.init(t.allocator, .{});
    defer b.deinit();
    try ui.fill(&b, &.{ .{}, .{} });
    var cells: std.ArrayList(*h.Cell) = .empty;
    defer unmountAll(&b, &cells);
    try mountAll(&b, &cells, 2);
    var draft = d.Task{};
    b.core.stats = .{};
    mixed.route(&b, h.plain(&draft), 1);
    try b.flush();
    try t.expectEqual(0, draft.points);
    try t.expectEqual(1, b.at(1).get().points);
    // Row one's done and points views.
    try t.expectEqual(2, b.core.stats.calls);
    mixed.flip(&b);
    b.core.stats = .{};
    mixed.route(&b, h.plain(&draft), 1);
    try b.flush();
    try t.expectEqual(1, draft.points);
    try t.expect(draft.flags.done);
    try t.expectEqual(1, b.at(1).get().points);
    try t.expectEqual(0, b.core.stats.calls);
}

test "a target captured before the choice changes is still the one written" {
    var b: ui.Board = undefined;
    b.init(t.allocator, .{});
    defer b.deinit();
    try ui.fill(&b, &.{ .{}, .{} });
    var draft = d.Task{};
    const old = try b.mount(ui.points, 0);
    defer b.unmount(old);
    const next = try b.mount(ui.points, 1);
    defer b.unmount(next);
    try b.flush();
    mixed.captured(&b, h.plain(&draft), 1);
    try b.flush();
    try t.expectEqual(1, old.value.?);
    try t.expectEqual(0, next.value.?);
    try t.expectEqual(0, draft.points);
    try t.expect(!b.data.open);
    try t.expectEqual(1, b.data.selected);
    b.core.stats = .{};
    mixed.captured(&b, h.plain(&draft), 0);
    try b.flush();
    try t.expectEqual(1, draft.points);
    try t.expectEqual(0, b.core.stats.calls);
    try t.expect(b.data.open);
    try t.expectEqual(0, b.data.selected);
}

// 013 left the second badge stale here, because its host passed live storage
// as a plain pointer. A host of this store has only a handle to pass.
test "a host passes a live row where a draft is expected" {
    var b: ui.Board = undefined;
    b.init(t.allocator, .{});
    defer b.deinit();
    try ui.fill(&b, &.{ .{}, .{} });
    const left = try b.mount(ui.done, 0);
    defer b.unmount(left);
    const right = try b.mount(ui.done, 1);
    defer b.unmount(right);
    try b.flush();
    mixed.both(&b, b.at(1), 0);
    try b.flush();
    try t.expectEqual(1, left.value.?);
    try t.expectEqual(1, right.value.?);
    try t.expectEqual(2, right.runs);
}

// The rule the store cannot enforce: Zig has no private fields, so the
// address inside a handle can be taken and wrapped as if it were a draft.
// Writes then land in the store unannounced. This test records the miss.
test "COUNTED RULE 1: wrapping a live address as a draft goes unseen" {
    var b: ui.Board = undefined;
    b.init(t.allocator, .{});
    defer b.deinit();
    try ui.fill(&b, &.{ .{}, .{} });
    const right = try b.mount(ui.done, 1);
    defer b.unmount(right);
    try b.flush();
    mixed.ordinary(h.plain(b.at(1).ptr));
    try b.flush();
    try t.expect(b.at(1).get().flags.done);
    try t.expectEqual(0, right.value.?);
}

test "a by-value draft stays independent of the row it was copied from" {
    var b: ui.Board = undefined;
    b.init(t.allocator, .{});
    defer b.deinit();
    try ui.fill(&b, &.{ .{ .points = 4 }, .{} });
    const cell = try b.mount(ui.points, 0);
    defer b.unmount(cell);
    try b.flush();
    const out = mixed.isolated(&b, b.at(0).get(), 0);
    try b.flush();
    try t.expectEqual(5, out.points);
    try t.expectEqual(5, cell.value.?);
    try t.expectEqual(4, mixed.scratch(&b, 1) + 3);
    try t.expectEqual(0, b.at(1).get().points);
}

fn flagsOf(board: *ui.Board, i: u32) u16 {
    const flags = board.at(i).child("flags").get();
    return @as(u16, @intFromBool(flags.done)) * 2 + @intFromBool(flags.urgent);
}

test "a view of a whole struct follows every leaf under it and none beside it" {
    var b: ui.Board = undefined;
    b.init(t.allocator, .{});
    defer b.deinit();
    try ui.fill(&b, &.{ .{}, .{} });
    const cell = try b.mount(flagsOf, 0);
    defer b.unmount(cell);
    try b.flush();
    b.at(0).child("flags").child("urgent").set(true);
    try b.flush();
    try t.expectEqual(1, cell.value.?);
    try t.expectEqual(2, cell.runs);
    // A sibling struct of the same type, another field, and another row.
    b.at(0).child("backup").child("urgent").set(true);
    b.at(0).child("backup").child("done").set(true);
    b.at(0).child("points").set(3);
    b.at(1).child("flags").child("done").set(true);
    try b.flush();
    try t.expectEqual(2, cell.runs);
    // Writing the whole row wakes only the leaves whose value changed.
    b.core.stats = .{};
    b.at(0).set(.{ .flags = .{ .done = true, .urgent = true }, .backup = .{ .done = true, .urgent = true }, .points = 3 });
    try t.expectEqual(1, b.core.stats.edges);
    try b.flush();
    try t.expectEqual(3, cell.value.?);
    try t.expectEqual(3, cell.runs);
    b.at(0).child("flags").set(.{ .done = true, .urgent = true });
    try b.flush();
    try t.expectEqual(3, cell.runs);
}

fn doubled(task: *d.Task, by: u16) u16 {
    task.points *= by;
    task.backup.urgent = true;
    return task.points;
}

test "code that cannot take a handle borrows one row and is compared after" {
    var b: ui.Board = undefined;
    b.init(t.allocator, .{});
    defer b.deinit();
    try ui.fill(&b, &.{ .{ .points = 3 }, .{ .points = 5 } });
    var cells: std.ArrayList(*h.Cell) = .empty;
    defer unmountAll(&b, &cells);
    try mountAll(&b, &cells, 2);
    b.core.stats = .{};
    try t.expectEqual(6, b.at(0).borrow(doubled, .{2}));
    try b.flush();
    // Only the points view of row zero: no mounted view reads backup.urgent.
    try t.expectEqual(1, b.core.stats.calls);
    try t.expectEqual(6, cells.items[2 * 2 + 0].value.?);
    try t.expect(b.at(0).get().backup.urgent);
    b.core.stats = .{};
    try t.expectEqual(6, b.at(0).borrow(doubled, .{1}));
    try b.flush();
    try t.expectEqual(0, b.core.stats.calls);
}

// The independent review's three growth cases at eight choices, run rather
// than only compiled. All 256 settings of the eight input bits are tried.
test "stress cases give the right views for every input" {
    const plain_cases = .{ @import("stress_rows"), @import("stress_paths"), @import("stress_draft") };
    const handle_cases = .{ @import("stress_rows_h"), @import("stress_paths_h"), @import("stress_draft_h") };
    inline for (plain_cases, handle_cases, 0..) |ordinary, ours, which| {
        const n = 2;
        var b: ui.Board = undefined;
        b.init(t.allocator, .{});
        defer b.deinit();
        var rows: [n]d.Task = @splat(.{});
        try ui.fill(&b, &rows);
        var model = d.Model{ .tasks = &rows };
        var cells: std.ArrayList(*h.Cell) = .empty;
        defer unmountAll(&b, &cells);
        try mountAll(&b, &cells, n);
        var patches: usize = 0;
        for (0..256) |bits| {
            var expected: d.Task = .{};
            inline for (.{ &rows[0], &rows[1] }, 0..) |row, half| {
                const x: u8 = @truncate(bits >> (4 * half));
                row.* = .{
                    .flags = .{ .done = x & 1 != 0, .urgent = x & 2 != 0 },
                    .backup = .{ .done = x & 4 != 0, .urgent = x & 8 != 0 },
                };
            }
            if (which == 2) expected = rows[1];
            var actual = expected;
            for (rows, 0..) |row, i| b.at(i).set(row);
            try b.flush();
            b.core.stats = .{};
            if (which == 2) {
                ordinary.start(&model, &expected);
                ours.start(&b, h.plain(&actual));
            } else {
                ordinary.start(&model);
                ours.start(&b);
            }
            try t.expectEqual(expected, actual);
            try expectRows(&rows, &b);
            const changes = stale(&model, cells.items, n);
            try b.flush();
            try t.expectEqual(changes, b.core.stats.patches);
            try t.expectEqual(0, stale(&model, cells.items, n));
            patches += changes;
        }
        try t.expect(patches != 0);
    }
}
