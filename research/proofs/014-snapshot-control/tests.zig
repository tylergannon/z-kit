//! 013's tests, replayed against the control. Handlers are the ordinary Zig
//! build of 013's own file. Views are 013's lowered readers. Assertions that
//! differ from 013 are marked CHANGED with the reason.
const std = @import("std");
const t = std.testing;
const d = @import("domain");
const r = @import("runtime");
const raw = @import("raw");
const more = @import("beyond");
const ui = @import("lowered");
const Session = @import("control").Session;

test "one handler, two origins, one active row" {
    var c = try Session.init(t.allocator, 3);
    defer c.deinit();
    const s = &c.store;
    const done = try s.mount(ui.done, 1);
    defer s.unmount(done);
    const archived = try s.mount(ui.archived, 1);
    defer s.unmount(archived);
    const points = try s.mount(ui.points, 1);
    defer s.unmount(points);
    const sibling = try s.mount(ui.urgent, 1);
    defer s.unmount(sibling);
    const other = try s.mount(ui.done, 0);
    defer s.unmount(other);
    try s.flush();
    var draft = d.Task{ .points = 10 };
    s.stats = .{};
    c.call(raw.both, .{ &draft, 1 });
    try t.expectEqual(2, s.stats.writes);
    try t.expectEqual(11, draft.points);
    try t.expect(draft.flags.done);
    try t.expectEqual(0, done.value.?);
    try s.flush();
    try t.expectEqual(2, s.stats.calls);
    try t.expectEqual(1, done.value.?);
    try t.expectEqual(1, points.value.?);
    try t.expectEqual(1, archived.runs);
    s.stats = .{};
    c.call(raw.ordinary, .{&draft});
    try t.expectEqual(12, draft.points);
    try t.expectEqual(2, c.call(raw.scratch, .{1}));
    try s.flush();
    try t.expectEqual(0, s.stats.writes);
    try t.expectEqual(0, s.stats.calls);
    try t.expectEqual(1, s.data.tasks[1].points);
    c.call(raw.backup, .{1});
    try s.flush();
    try t.expectEqual(1, archived.value.?);
    try t.expectEqual(1, s.stats.calls);
    try t.expectEqual(1, sibling.runs);
    try t.expectEqual(1, other.runs);
}

test "controls cover aliases to one row and a saved task across a write" {
    var c = try Session.init(t.allocator, 2);
    defer c.deinit();
    const s = &c.store;
    const p = try s.mount(ui.points, 0);
    defer s.unmount(p);
    try s.flush();
    c.call(raw.live, .{0});
    try s.flush();
    s.stats = .{};
    c.call(raw.transfer, .{0});
    try s.flush();
    try t.expectEqual(1, s.data.tasks[0].points);
    // CHANGED: 013 expects one call. The row ends where it began, so the
    // comparison finds nothing and no view runs.
    try t.expectEqual(0, s.stats.calls);
    try t.expectEqual(0, s.stats.patches);
    c.call(raw.previous, .{1});
    try s.flush();
    try t.expectEqual(2, s.data.tasks[0].points);
    try t.expectEqual(1, s.data.tasks[1].points);
    try t.expectEqual(1, s.data.selected);
    c.call(raw.choose, .{0});
    c.call(raw.flip, .{});
    c.call(raw.choose, .{0});
    try s.flush();
    try t.expectEqual(3, s.data.tasks[0].points);
    try t.expectEqual(2, s.data.tasks[1].points);
    var x = d.Task{ .points = 42 };
    c.call(raw.between, .{ &x, &x });
    try t.expectEqual(42, x.points);
}

test "mixed call preserves lazy evaluation and does not edit the other origin" {
    var c = try Session.init(t.allocator, 1);
    defer c.deinit();
    const s = &c.store;
    var draft: d.Task = .{};
    c.call(raw.flip, .{});
    s.stats = .{};
    c.call(raw.route, .{ &draft, std.math.maxInt(usize) });
    try t.expectEqual(0, s.stats.writes);
    try t.expectEqual(1, draft.points);
    try t.expectEqual(0, s.data.tasks[0].points);
    c.call(raw.markChosen, .{0});
    try t.expect(s.data.tasks[0].backup.done);
    try t.expect(!s.data.tasks[0].flags.done);
    c.call(raw.flip, .{});
    c.call(raw.route, .{ &draft, 0 });
    try t.expectEqual(1, draft.points);
    try t.expectEqual(1, s.data.tasks[0].points);
}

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

fn dispatched(c: *Session, drafts: *[2]d.Task, i: usize, op: Op) ?u16 {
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
        .both => ui.both(s, &drafts[0], i),
        .live => ui.live(s, i),
        .ordinary => ui.ordinary(&drafts[0]),
        .backup => ui.backup(s, i),
        .scratch => return ui.scratch(s, i),
        .previous => ui.previous(s, i),
        .deposit => ui.deposit(s, &drafts[0], i),
        .withdraw => ui.withdraw(s, &drafts[0], i),
        .transfer => ui.transfer(s, i),
        .between => ui.between(&drafts[0], &drafts[1]),
        .same => ui.between(&drafts[0], &drafts[0]),
        .choose => ui.choose(s, i),
        .flip => ui.flip(s),
        .captured => ui.captured(s, &drafts[0], i),
        .route => ui.route(s, &drafts[1], i),
        .markChosen => ui.markChosen(s, i),
    }
    return null;
}

const names = .{ "done", "archived", "points", "urgent" };

fn mountAll(s: *r.Store, cells: *std.ArrayList(*r.Cell), n: usize) !void {
    try cells.ensureTotalCapacity(t.allocator, n * names.len);
    inline for (names) |name| for (0..n) |i| {
        cells.appendAssumeCapacity(try s.mount(@field(ui, name), i));
    };
    try s.flush();
}

fn unmountAll(s: *r.Store, cells: *std.ArrayList(*r.Cell)) void {
    for (cells.items) |cell| s.unmount(cell);
    cells.deinit(t.allocator);
}

fn stale(model: *d.Model, cells: []const *r.Cell, n: usize) usize {
    var count: usize = 0;
    inline for (names, 0..) |name, column| {
        for (0..n) |i| {
            if (cells[column * n + i].value.? != @field(raw, name)(model, i)) count += 1;
        }
    }
    return count;
}

// Same seed, same sixteen commands and the same per-batch checks as 013. The
// lowered 013 build runs beside the control so their view work can be compared.
test "seeded differential with the same input file as ordinary Zig" {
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
    var model = d.Model{ .tasks = &rows };
    var expected = [_]d.Task{ .{ .points = 1 }, .{ .points = 65535 } };
    var actual = expected;
    var theirs = expected;
    var cells: std.ArrayList(*r.Cell) = .empty;
    defer unmountAll(s, &cells);
    try mountAll(s, &cells, n);
    var cells13: std.ArrayList(*r.Cell) = .empty;
    defer unmountAll(&q13, &cells13);
    try mountAll(&q13, &cells13, n);
    var prng = std.Random.DefaultPrng.init(0x0a_13_5e_ed);
    const random = prng.random();
    var exercised: [@typeInfo(Op).@"enum".field_names.len]bool = @splat(false);
    var total: r.Stats = .{};
    var total13: r.Stats = .{};

    for (0..4096) |batch| {
        s.stats = .{};
        q13.stats = .{};
        for (0..1 + @as(usize, random.int(u2))) |_| {
            const i = random.uintLessThan(usize, n);
            const code = random.uintLessThan(u8, exercised.len);
            const op: Op = @fromBackingInt(@intCast(code));
            exercised[code] = true;
            errdefer std.debug.print("batch={d} action={s} row={d}\n", .{ batch, @tagName(op), i });
            const want = plain(&model, &expected, i, op);
            const got = dispatched(&c, &actual, i, op);
            try t.expectEqual(want, lowered(&q13, &theirs, i, op));
            try t.expectEqual(want, got);
            try t.expectEqualSlices(d.Task, &expected, &actual);
            try t.expectEqualSlices(d.Task, &rows, s.data.tasks);
            try t.expectEqual(model.selected, s.data.selected);
            try t.expectEqual(model.open, s.data.open);
        }
        const changes = stale(&model, cells.items, n);
        try s.flush();
        try q13.flush();
        try t.expectEqual(changes, s.stats.patches);
        try t.expectEqual(changes, q13.stats.patches);
        try t.expectEqual(0, stale(&model, cells.items, n));
        try t.expect(s.stats.calls <= cells.items.len);
        // The control never runs a view that 013 would have left alone.
        try t.expect(s.stats.calls <= q13.stats.calls);
        total.calls += s.stats.calls;
        total.patches += s.stats.patches;
        total13.calls += q13.stats.calls;
        total13.patches += q13.stats.patches;
    }
    for (exercised) |yes| try t.expect(yes);
    // Totals for this seed: equal patches, and fewer view runs under the control.
    try t.expectEqual(5296, total.patches);
    try t.expectEqual(5296, total13.patches);
    try t.expectEqual(5463, total.calls);
    try t.expectEqual(5572, total13.calls);
}

test "mixed alias captures once before the branch condition and index change" {
    var c = try Session.init(t.allocator, 2);
    defer c.deinit();
    const s = &c.store;
    var draft = d.Task{};
    const old = try s.mount(ui.points, 0);
    defer s.unmount(old);
    const next = try s.mount(ui.points, 1);
    defer s.unmount(next);
    try s.flush();
    c.call(raw.captured, .{ &draft, 1 });
    try s.flush();
    try t.expectEqual(1, old.value.?);
    try t.expectEqual(0, next.value.?);
    try t.expectEqual(0, draft.points);
    try t.expect(!s.data.open);
    try t.expectEqual(1, s.data.selected);
    s.stats = .{};
    c.call(raw.captured, .{ &draft, 0 });
    try s.flush();
    try t.expectEqual(1, draft.points);
    try t.expectEqual(0, s.stats.calls);
    try t.expect(s.data.open);
    try t.expectEqual(0, s.data.selected);
}

test "a host passes live storage through a plain parameter" {
    var c = try Session.init(t.allocator, 2);
    defer c.deinit();
    const s = &c.store;
    const left = try s.mount(ui.done, 0);
    defer s.unmount(left);
    const right = try s.mount(ui.done, 1);
    defer s.unmount(right);
    try s.flush();
    c.call(raw.both, .{ &s.data.tasks[1], 0 });
    try s.flush();
    try t.expectEqual(1, left.value.?);
    try t.expect(s.data.tasks[1].flags.done);
    // CHANGED: 013 records 0 here and one run, which is its stale badge.
    try t.expectEqual(1, right.value.?);
    try t.expectEqual(2, right.runs);
}

test "by-value entry keeps a draft independent even with a live source" {
    var c = try Session.init(t.allocator, 2);
    defer c.deinit();
    const s = &c.store;
    const left = try s.mount(ui.points, 0);
    defer s.unmount(left);
    const right = try s.mount(ui.points, 1);
    defer s.unmount(right);
    try s.flush();
    s.stats = .{};
    const out = c.call(raw.isolated, .{ s.data.tasks[1], 0 });
    try s.flush();
    try t.expectEqual(1, out.points);
    try t.expect(out.flags.done);
    try t.expectEqual(1, left.value.?);
    try t.expectEqual(0, right.value.?);
    try t.expectEqual(1, right.runs);
    try t.expectEqual(0, s.data.tasks[1].points);
    try t.expect(!s.data.tasks[1].flags.done);
    try t.expectEqual(2, s.stats.writes);
    const self = c.call(raw.isolated, .{ s.data.tasks[0], 0 });
    try s.flush();
    try t.expectEqual(2, self.points);
    try t.expectEqual(2, left.value.?);
}

// Not in 013. A write that never passes through the dispatcher is late, not
// lost: the next comparison finds it.
test "a write outside the dispatcher is found by the next comparison" {
    var c = try Session.init(t.allocator, 2);
    defer c.deinit();
    const s = &c.store;
    const p = try s.mount(ui.points, 0);
    defer s.unmount(p);
    try s.flush();
    s.data.tasks[0].points = 9;
    try s.flush();
    try t.expectEqual(0, p.value.?);
    c.call(raw.flip, .{});
    try s.flush();
    try t.expectEqual(9, p.value.?);
}

fn openNow(s: *r.Store, _: usize) u16 {
    return if (s.root().child("open").get()) 1 else 0;
}

fn selectedNow(s: *r.Store, _: usize) u16 {
    return @intCast(s.root().child("selected").get());
}

// Not in 013, whose views read rows only. These two read the root fields.
test "fields on the root reach their own readers and no others" {
    var c = try Session.init(t.allocator, 3);
    defer c.deinit();
    const s = &c.store;
    const open = try s.mount(openNow, 0);
    defer s.unmount(open);
    const selected = try s.mount(selectedNow, 0);
    defer s.unmount(selected);
    const points = try s.mount(ui.points, 2);
    defer s.unmount(points);
    try s.flush();
    c.call(raw.flip, .{});
    try s.flush();
    try t.expectEqual(0, open.value.?);
    try t.expectEqual(1, selected.runs);
    c.call(raw.previous, .{2});
    try s.flush();
    try t.expectEqual(2, selected.value.?);
    try t.expectEqual(2, open.runs);
    // Row 2 received a score of zero, which it already held.
    try t.expectEqual(1, points.runs);
    c.call(raw.live, .{2});
    try s.flush();
    try t.expectEqual(1, points.value.?);
    try t.expectEqual(2, open.runs);
    try t.expectEqual(2, selected.runs);
}

const Beyond = enum { twoJoins, nested, rebind, sweep, swapFlags, sortByPoints, clear, keep, useKept, viaInteger, indirect, viaResult, flip, live };

// Handlers 013's grammar refuses, checked the same way as the accepted ones.
// Each side has its own saved pointer because the two models are separate.
test "seeded differential for handlers outside 013's grammar" {
    const n = 8;
    var c = try Session.init(t.allocator, n);
    defer c.deinit();
    const s = &c.store;
    var rows: [n]d.Task = @splat(.{});
    for (&rows, 0..) |*row, i| row.points = @intCast(i * 3 % 7);
    @memcpy(s.data.tasks, &rows);
    c.commit();
    var model = d.Model{ .tasks = &rows };
    var expected = d.Task{ .points = 4 };
    var actual = expected;
    var kept_plain: ?*d.Task = null;
    var kept_live: ?*d.Task = null;
    var cells: std.ArrayList(*r.Cell) = .empty;
    defer unmountAll(s, &cells);
    try mountAll(s, &cells, n);
    var prng = std.Random.DefaultPrng.init(0x0a_14_5e_ed);
    const random = prng.random();
    var exercised: [@typeInfo(Beyond).@"enum".field_names.len]bool = @splat(false);
    var patches: usize = 0;

    for (0..4096) |batch| {
        s.stats = .{};
        for (0..1 + @as(usize, random.int(u2))) |_| {
            const i = random.uintLessThan(usize, n);
            const code = random.uintLessThan(u8, exercised.len);
            const op: Beyond = @fromBackingInt(@intCast(code));
            exercised[code] = true;
            errdefer std.debug.print("batch={d} action={s} row={d}\n", .{ batch, @tagName(op), i });
            switch (op) {
                .twoJoins => {
                    more.twoJoins(&model, &expected, i);
                    c.call(more.twoJoins, .{ &actual, i });
                },
                .keep => {
                    more.keep(&model, &kept_plain, i);
                    c.call(more.keep, .{ &kept_live, i });
                },
                .useKept => {
                    more.useKept(&kept_plain);
                    c.call(more.useKept, .{&kept_live});
                },
                inline .sweep, .sortByPoints => |tag| {
                    @field(more, @tagName(tag))(&model);
                    c.call(@field(more, @tagName(tag)), .{});
                },
                .flip => {
                    raw.flip(&model);
                    c.call(raw.flip, .{});
                },
                .live => {
                    raw.live(&model, i);
                    c.call(raw.live, .{i});
                },
                inline else => |tag| {
                    @field(more, @tagName(tag))(&model, i);
                    c.call(@field(more, @tagName(tag)), .{i});
                },
            }
            try t.expectEqual(expected, actual);
            try t.expectEqualSlices(d.Task, &rows, s.data.tasks);
            try t.expectEqual(model.selected, s.data.selected);
            try t.expectEqual(model.open, s.data.open);
        }
        const changes = stale(&model, cells.items, n);
        try s.flush();
        try t.expectEqual(changes, s.stats.patches);
        try t.expectEqual(0, stale(&model, cells.items, n));
        try t.expect(s.stats.calls <= cells.items.len);
        patches += changes;
    }
    for (exercised) |yes| try t.expect(yes);
    try t.expect(patches > 4096);
}

// The independent review's three growth cases at eight choices, run rather
// than only compiled. All 256 settings of the eight input bits are tried.
test "stress cases give the right views for every input" {
    const cases = .{ @import("stress_rows"), @import("stress_paths"), @import("stress_draft") };
    inline for (cases, 0..) |stress, which| {
        const n = 2;
        var c = try Session.init(t.allocator, n);
        defer c.deinit();
        const s = &c.store;
        var rows: [n]d.Task = @splat(.{});
        var model = d.Model{ .tasks = &rows };
        var cells: std.ArrayList(*r.Cell) = .empty;
        defer unmountAll(s, &cells);
        try mountAll(s, &cells, n);
        var patches: usize = 0;
        for (0..256) |bits| {
            var expected: d.Task = .{};
            inline for (.{ &rows[0], &rows[1] }, 0..) |row, half| {
                const b: u8 = @truncate(bits >> (4 * half));
                row.* = .{
                    .flags = .{ .done = b & 1 != 0, .urgent = b & 2 != 0 },
                    .backup = .{ .done = b & 4 != 0, .urgent = b & 8 != 0 },
                };
            }
            if (which == 2) expected = rows[1];
            var actual = expected;
            @memcpy(s.data.tasks, &rows);
            c.commit();
            try s.flush();
            s.stats = .{};
            if (which == 2) {
                stress.start(&model, &expected);
                c.call(stress.start, .{&actual});
            } else {
                stress.start(&model);
                c.call(stress.start, .{});
            }
            try t.expectEqual(expected, actual);
            try t.expectEqualSlices(d.Task, &rows, s.data.tasks);
            const changes = stale(&model, cells.items, n);
            try s.flush();
            try t.expectEqual(changes, s.stats.patches);
            try t.expectEqual(0, stale(&model, cells.items, n));
            patches += changes;
        }
        try t.expect(patches != 0);
    }
}
