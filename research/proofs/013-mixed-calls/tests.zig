const std = @import("std");
const t = std.testing;
const d = @import("domain");
const r = @import("runtime");
const raw = @import("raw");
const variants = .{ @import("concrete"), @import("generic") };

test "one handler, two origins, one active row" {
    inline for (variants) |ui| {
        var s = try r.Store.init(t.allocator, 3);
        defer s.deinit();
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
        ui.both(&s, &draft, 1);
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
        ui.ordinary(&draft);
        try t.expectEqual(12, draft.points);
        try t.expectEqual(2, ui.scratch(&s, 1));
        try s.flush();
        try t.expectEqual(0, s.stats.writes);
        try t.expectEqual(0, s.stats.calls);
        try t.expectEqual(1, s.data.tasks[1].points);
        ui.backup(&s, 1);
        try s.flush();
        try t.expectEqual(1, archived.value.?);
        try t.expectEqual(1, s.stats.calls);
        try t.expectEqual(1, sibling.runs);
        try t.expectEqual(1, other.runs);
    }
}

test "controls cover aliases to one row and a saved task across a write" {
    inline for (variants) |ui| {
        var s = try r.Store.init(t.allocator, 2);
        defer s.deinit();
        const p = try s.mount(ui.points, 0);
        defer s.unmount(p);
        try s.flush();
        ui.live(&s, 0);
        try s.flush();
        s.stats = .{};
        ui.transfer(&s, 0);
        try s.flush();
        try t.expectEqual(1, s.data.tasks[0].points);
        try t.expectEqual(1, s.stats.calls);
        try t.expectEqual(0, s.stats.patches);
        ui.previous(&s, 1);
        try s.flush();
        try t.expectEqual(2, s.data.tasks[0].points);
        try t.expectEqual(1, s.data.tasks[1].points);
        try t.expectEqual(1, s.data.selected);
        ui.choose(&s, 0);
        ui.flip(&s);
        ui.choose(&s, 0);
        try s.flush();
        try t.expectEqual(3, s.data.tasks[0].points);
        try t.expectEqual(2, s.data.tasks[1].points);
        var x = d.Task{ .points = 42 };
        ui.between(&x, &x);
        try t.expectEqual(42, x.points);
    }
}

test "mixed call preserves lazy evaluation and does not edit the other origin" {
    inline for (variants) |ui| {
        var s = try r.Store.init(t.allocator, 1);
        defer s.deinit();
        var draft: d.Task = .{};
        ui.flip(&s);
        s.stats = .{};
        // An eager capture of both arms would hit an invalid row.
        ui.route(&s, &draft, std.math.maxInt(usize));
        try t.expectEqual(0, s.stats.writes);
        try t.expectEqual(1, draft.points);
        try t.expectEqual(0, s.data.tasks[0].points);
        ui.markChosen(&s, 0);
        try t.expect(s.data.tasks[0].backup.done);
        try t.expect(!s.data.tasks[0].flags.done);
        ui.flip(&s);
        ui.route(&s, &draft, 0);
        try t.expectEqual(1, draft.points);
        try t.expectEqual(1, s.data.tasks[0].points);
    }
}

const Op = enum { both, live, ordinary, backup, scratch, previous, deposit, withdraw, transfer, between, same, choose, flip, route, captured, markChosen };
fn apply(comptime m: type, root: anytype, drafts: *[2]d.Task, i: usize, op: Op) ?u16 {
    switch (op) {
        .both => m.both(root, &drafts[0], i),
        .live => m.live(root, i),
        .ordinary => m.ordinary(&drafts[0]),
        .backup => m.backup(root, i),
        .scratch => return m.scratch(root, i),
        .previous => m.previous(root, i),
        .deposit => m.deposit(root, &drafts[0], i),
        .withdraw => m.withdraw(root, &drafts[0], i),
        .transfer => m.transfer(root, i),
        .between => m.between(&drafts[0], &drafts[1]),
        .same => m.between(&drafts[0], &drafts[0]),
        .choose => m.choose(root, i),
        .flip => m.flip(root),
        .captured => m.captured(root, &drafts[0], i),
        .route => m.route(root, &drafts[1], i),
        .markChosen => m.markChosen(root, i),
    }
    return null;
}

test "seeded differential with the same input file as ordinary Zig" {
    inline for (variants) |ui| {
        const n = 8;
        var s = try r.Store.init(t.allocator, n);
        defer s.deinit();
        var rows: [n]d.Task = @splat(.{});
        rows[0].points = std.math.maxInt(u16);
        rows[3].flags.urgent = true;
        @memcpy(s.data.tasks, &rows);
        var model = d.Model{ .tasks = &rows };
        var expected = [_]d.Task{ .{ .points = 1 }, .{ .points = 65535 } };
        var actual = expected;
        const names = .{ "done", "archived", "points", "urgent" };
        var cells: std.ArrayList(*r.Cell) = .empty;
        defer {
            for (cells.items) |cell| s.unmount(cell);
            cells.deinit(t.allocator);
        }
        try cells.ensureTotalCapacity(t.allocator, n * names.len);
        inline for (names) |name| for (0..n) |i| {
            cells.appendAssumeCapacity(try s.mount(@field(ui, name), i));
        };
        try s.flush();
        var prng = std.Random.DefaultPrng.init(0x0a_13_5e_ed);
        const random = prng.random();
        var exercised: [@typeInfo(Op).@"enum".field_names.len]bool = @splat(false);

        for (0..4096) |batch| {
            s.stats = .{};
            for (0..1 + @as(usize, random.int(u2))) |_| {
                const i = random.uintLessThan(usize, n);
                const code = random.uintLessThan(u8, exercised.len);
                const op: Op = @fromBackingInt(@intCast(code));
                exercised[code] = true;
                errdefer std.debug.print("batch={d} action={s} row={d}\n", .{ batch, @tagName(op), i });
                const want = apply(raw, &model, &expected, i, op);
                const got = apply(ui, &s, &actual, i, op);
                try t.expectEqual(want, got);
                try t.expectEqualSlices(d.Task, &expected, &actual);
                try t.expectEqualSlices(d.Task, &rows, s.data.tasks);
                try t.expectEqual(model.selected, s.data.selected);
                try t.expectEqual(model.open, s.data.open);
            }
            var changes: usize = 0;
            inline for (names, 0..) |name, column| {
                for (0..n) |i| {
                    if (cells.items[column * n + i].value.? != @field(raw, name)(&model, i)) changes += 1;
                }
            }
            try s.flush();
            try t.expectEqual(changes, s.stats.patches);
            inline for (names, 0..) |name, column| {
                for (0..n) |i| {
                    const cell = cells.items[column * n + i];
                    try t.expectEqual(@field(raw, name)(&model, i), cell.value.?);
                }
            }
            try t.expect(s.stats.calls <= cells.items.len);
        }
        for (exercised) |yes| try t.expect(yes);
    }
}

test "mixed alias captures once before the branch condition and index change" {
    inline for (variants) |ui| {
        var s = try r.Store.init(t.allocator, 2);
        defer s.deinit();
        var draft = d.Task{};
        const old = try s.mount(ui.points, 0);
        defer s.unmount(old);
        const next = try s.mount(ui.points, 1);
        defer s.unmount(next);
        try s.flush();
        ui.captured(&s, &draft, 1);
        try s.flush();
        try t.expectEqual(1, old.value.?);
        try t.expectEqual(0, next.value.?);
        try t.expectEqual(0, draft.points);
        try t.expect(!s.data.open);
        try t.expectEqual(1, s.data.selected);
        s.stats = .{};
        ui.captured(&s, &draft, 0);
        try s.flush();
        try t.expectEqual(1, draft.points);
        try t.expectEqual(0, s.stats.calls);
        try t.expect(s.data.open);
        try t.expectEqual(0, s.data.selected);
    }
}

// This is valid at the trusted host boundary. A static *Task parameter
// cannot prove that its storage is independent of the observed rows.
test "counterexample: a host passes live storage through a plain parameter" {
    inline for (variants) |ui| {
        var s = try r.Store.init(t.allocator, 2);
        defer s.deinit();
        const left = try s.mount(ui.done, 0);
        defer s.unmount(left);
        const right = try s.mount(ui.done, 1);
        defer s.unmount(right);
        try s.flush();
        ui.both(&s, &s.data.tasks[1], 0);
        try s.flush();
        try t.expectEqual(1, left.value.?);
        try t.expect(s.data.tasks[1].flags.done);
        try t.expectEqual(0, right.value.?);
        try t.expectEqual(1, right.runs);
    }
}

test "by-value entry keeps a draft independent even with a live source" {
    inline for (variants) |ui| {
        var s = try r.Store.init(t.allocator, 2);
        defer s.deinit();
        const left = try s.mount(ui.points, 0);
        defer s.unmount(left);
        const right = try s.mount(ui.points, 1);
        defer s.unmount(right);
        try s.flush();
        s.stats = .{};
        const out = ui.isolated(&s, s.data.tasks[1], 0);
        try s.flush();
        try t.expectEqual(1, out.points);
        try t.expect(out.flags.done);
        try t.expectEqual(1, left.value.?);
        try t.expectEqual(0, right.value.?);
        try t.expectEqual(1, right.runs);
        try t.expectEqual(0, s.data.tasks[1].points);
        try t.expect(!s.data.tasks[1].flags.done);
        try t.expectEqual(2, s.stats.writes);
        const self = ui.isolated(&s, s.data.tasks[0], 0);
        try s.flush();
        try t.expectEqual(2, self.points);
        try t.expectEqual(2, left.value.?);
    }
}
