const std = @import("std");
const t = std.testing;
const d = @import("domain");
const plain = @import("plain");
const app = @import("app");
const lower = @import("lower").lower;

const Trace = struct {
    const Event = struct { kind: d.Context.Access, slot: usize, field: d.Field };
    events: [32]Event = undefined,
    len: usize = 0,

    fn log(user: *anyopaque, kind: d.Context.Access, slot: usize, field: d.Field) void {
        const self: *Trace = @ptrCast(@alignCast(user));
        if (self.len == self.events.len) @panic("unexpected observation count");
        self.events[self.len] = .{ .kind = kind, .slot = slot, .field = field };
        self.len += 1;
    }

    fn context(self: *Trace, rows: []d.Task) d.Context {
        return .{ .rows = rows, .notify = log, .user = self };
    }

    fn check(self: *Trace, expected: []const Event) !void {
        try t.expectEqualDeep(expected, @as([]const Event, self.events[0..self.len]));
        self.len = 0;
    }
};

fn read(slot: usize, field: d.Field) Trace.Event {
    return .{ .kind = .read, .slot = slot, .field = field };
}

fn write(slot: usize, field: d.Field) Trace.Event {
    return .{ .kind = .write, .slot = slot, .field = field };
}

test "one helper edits live rows and drafts, even when a second parameter aliases live storage" {
    var rows: [3]d.Task = @splat(.{});
    var draft: d.Task = .{};
    var trace: Trace = .{};
    var ctx = trace.context(&rows);
    app.finish(&ctx, &rows[1]);
    try trace.check(&.{write(1, .done)});
    app.finish(&ctx, &rows[1]);
    app.choose(&ctx, &rows[0], &draft, false);
    try trace.check(&.{});
    try t.expect(draft.done and rows[1].done and !rows[0].done);
    app.choose(&ctx, &rows[0], &rows[2], false);
    try trace.check(&.{write(2, .done)});
    app.toggle(&ctx, &rows[2]);
    try trace.check(&.{ read(2, .done), write(2, .done) });
    try t.expect(!rows[2].done);
}

test "subslice, empty slice, indexed lvalue and loop use absolute slots" {
    var rows: [6]d.Task = @splat(.{});
    var expected = rows;
    var trace: Trace = .{};
    var ctx = trace.context(&rows);
    app.completeAll(&ctx, rows[3..3]);
    app.select(&ctx, rows[1..5], 2);
    plain.select(expected[1..5], 2);
    try trace.check(&.{write(3, .done)});
    plain.completeAll(expected[2..5]);
    app.completeAll(&ctx, rows[2..5]);
    try trace.check(&.{ write(2, .done), write(4, .done) });
    try t.expectEqualDeep(expected, rows);
}

test "same field type on two paths and short circuit reads through helpers" {
    var rows = [_]d.Task{.{ .points = 100_000 }};
    var trace: Trace = .{};
    var ctx = trace.context(&rows);
    const task = &rows[0];
    try t.expect(!app.visible(&ctx, task));
    try t.expectEqual(plain.badge(task), app.badge(&ctx, task));
    try trace.check(&.{ read(0, .done), read(0, .done) });
    app.flag(&ctx, task, false);
    app.finish(&ctx, task);
    try t.expect(!app.visible(&ctx, task));
    app.flag(&ctx, task, true);
    try t.expect(app.visible(&ctx, task));
    try t.expectEqual(plain.badge(task), app.badge(&ctx, task));
    try trace.check(&.{
        write(0, .backup_urgent), write(0, .done), read(0, .done),         read(0, .flags_urgent),
        write(0, .flags_urgent),  read(0, .done),  read(0, .flags_urgent), read(0, .done),
        read(0, .points),
    });
}

test "read after write through equal aliases, saturating arithmetic and drafts" {
    var rows = [_]d.Task{ .{ .points = 42 }, .{ .points = 0xffffffff } };
    var draft: d.Task = .{};
    var trace: Trace = .{};
    var ctx = trace.context(&rows);
    app.movePoint(&ctx, &rows[0], &rows[0]);
    try t.expectEqual(42, rows[0].points);
    try trace.check(&.{ read(0, .points), write(0, .points), read(0, .points), write(0, .points) });
    app.movePoint(&ctx, &draft, &rows[1]);
    try trace.check(&.{read(1, .points)});
    app.movePoint(&ctx, &rows[0], &draft);
    try trace.check(&.{ read(0, .points), write(0, .points) });
    try t.expectEqual(41, rows[0].points);
    try t.expectEqual(1, draft.points);
}

test "eight independent choices, same source under all 256 masks" {
    var trace: Trace = .{};
    for (0..256) |mask| {
        var rows: [8]d.Task = @splat(.{});
        var drafts = rows;
        var expected = rows;
        var scratch = drafts;
        var ctx = trace.context(&rows);
        plain.mix(&expected, &scratch, @intCast(mask));
        app.mix(&ctx, &rows, &drafts, @intCast(mask));
        try t.expectEqualDeep(expected, rows);
        try t.expectEqualDeep(scratch, drafts);
        var changes: [8]Trace.Event = undefined;
        var n: usize = 0;
        for (expected, 0..) |task, i| if (task.done) {
            changes[n] = write(i, .done);
            n += 1;
        };
        try trace.check(changes[0..n]);
    }
}

test "reject escapes and opaque operations even in unused helpers" {
    const head = "const d = @import(\"domain\");\nconst Task = d.Task;\n";
    for ([_][:0]const u8{
        head ++ "fn leak(task: *Task) *Task { return task; }",
        head ++ "fn integer(task: *Task) usize { return @intFromPtr(task); }",
        head ++ "fn opaqueCall(task: *Task) void { external(task); }",
    }) |src| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        if (lower(arena.allocator(), src)) |_| return error.AcceptedEscape else |err| {
            if (err == error.OutOfMemory) return err;
        }
    }
}

// Minimal host. Only a live token may cross an event boundary. The two
// subscriptions belong to the current occupant of a single reusable slot.
const Host = struct {
    const Effect = struct {
        deps: std.EnumSet(d.Field) = .empty,
        dirty: bool = true,
        runs: usize = 0,
    };
    const Token = struct { owner: *Host, generation: u64 };

    rows: [1]d.Task = .{.{}},
    generation: u64 = 1,
    filter: Effect = .{},
    score: Effect = .{},
    active: ?*Effect = null,
    shown: bool = false,
    points: u32 = 0,

    fn context(self: *Host) d.Context {
        return .{ .rows = &self.rows, .notify = observe, .user = self };
    }

    fn observe(user: *anyopaque, access: d.Context.Access, slot: usize, field: d.Field) void {
        const self: *Host = @ptrCast(@alignCast(user));
        if (slot != 0) @panic("unexpected slot");
        switch (access) {
            .read => if (self.active) |effect| effect.deps.insert(field),
            .write => {
                if (self.active != null) @panic("a view mutated state");
                if (self.filter.deps.contains(field)) self.filter.dirty = true;
                if (self.score.deps.contains(field)) self.score.dirty = true;
            },
        }
    }

    fn flush(self: *Host) void {
        var ctx = self.context();
        inline for (.{ &self.filter, &self.score }, 0..) |effect, i| {
            if (effect.dirty) {
                effect.* = .{ .dirty = false, .runs = effect.runs + 1 };
                self.active = effect;
                defer self.active = null;
                if (i == 0) {
                    self.shown = app.visible(&ctx, &self.rows[0]);
                } else {
                    self.points = app.badge(&ctx, &self.rows[0]);
                }
            }
        }
    }

    fn bind(self: *Host, value: d.Task) Token {
        self.* = .{ .rows = .{value}, .generation = self.generation + 1 };
        self.flush();
        return .{ .owner = self, .generation = self.generation };
    }

    fn click(self: *Host, token: Token) !void {
        if (token.owner != self or token.generation != self.generation) return error.Expired;
        var ctx = self.context();
        app.toggle(&ctx, &self.rows[0]);
    }
};

test "equal outputs change dependencies, hidden rows appear, writes batch, old listeners retire" {
    var host: Host = .{};
    const token = host.bind(.{});
    var ctx = host.context();
    const row = &host.rows[0];
    var draft: d.Task = .{ .points = 10 };
    try t.expect(!host.shown and host.points == 0);
    try host.click(token);
    host.flush(); // Both results unchanged. Now urgent and points matter.
    try t.expect(!host.shown and host.points == 0);
    app.flag(&ctx, row, false);
    host.flush();
    try t.expectEqual(2, host.filter.runs);
    try t.expectEqual(2, host.score.runs);
    app.flag(&ctx, row, true);
    host.flush();
    try t.expect(host.shown);
    try t.expectEqual(3, host.filter.runs);
    try t.expectEqual(2, host.score.runs);
    for (0..10) |_| app.movePoint(&ctx, &draft, row);
    host.flush();
    try t.expectEqual(10, host.points);
    try t.expectEqual(3, host.filter.runs);
    try t.expectEqual(3, host.score.runs);
    try host.click(token);
    host.flush();
    try t.expect(!host.shown and host.points == 0);
    app.movePoint(&ctx, row, &draft);
    host.flush();
    try t.expectEqual(4, host.score.runs);
    try t.expectEqual(4, host.filter.runs);
}

test "reusing identical storage discards queued effects and rejects stale and foreign events" {
    var host: Host = .{};
    var other: Host = .{};
    const old = host.bind(.{ .done = true, .points = 89 });
    try host.click(old);
    try t.expect(host.score.dirty);
    const fresh = host.bind(.{ .points = 71 });
    try t.expectError(error.Expired, host.click(old));
    _ = other.bind(.{});
    const foreign = other.bind(.{});
    try t.expectEqual(fresh.generation, foreign.generation);
    try t.expectError(error.Expired, host.click(foreign));
    host.flush();
    try t.expect(!host.rows[0].done and host.points == 0);
    try t.expectEqual(1, host.score.runs);
    try host.click(fresh);
    host.flush();
    try t.expectEqual(71, host.points);
}

test "registration follows a relocated pool and ignores the old allocation" {
    var old = [_]d.Task{.{ .points = 70000 }};
    var moved = old;
    var trace: Trace = .{};
    var ctx = trace.context(&old);
    app.finish(&ctx, &old[0]);
    try trace.check(&.{write(0, .done)});
    moved = old;
    ctx.rows = &moved;
    app.toggle(&ctx, &old[0]);
    try trace.check(&.{});
    try t.expectEqual(70000, app.badge(&ctx, &moved[0]));
    try trace.check(&.{ read(0, .done), read(0, .points) });
    try t.expect(!old[0].done and moved[0].done);
}

test "4,096 seeded batches agree with plain Zig after each flush" {
    var host: Host = .{};
    var expected: d.Task = .{ .points = 1 };
    var draft: d.Task = .{ .points = 0xffffffff };
    var scratch = draft;
    _ = host.bind(expected);
    var ctx = host.context();
    const live = &host.rows[0];
    var prng = std.Random.DefaultPrng.init(0x1919);
    const rng = prng.random();
    for (0..4096) |_| {
        for (0..rng.uintLessThan(u8, 9)) |_| {
            const which = rng.boolean();
            switch (rng.uintLessThan(u8, 6)) {
                0 => {
                    plain.choose(&expected, &scratch, which);
                    app.choose(&ctx, live, &draft, which);
                },
                1 => {
                    plain.movePoint(&expected, &scratch);
                    app.movePoint(&ctx, live, &draft);
                },
                2 => {
                    plain.movePoint(&scratch, &expected);
                    app.movePoint(&ctx, &draft, live);
                },
                3 => {
                    plain.flag(&expected, which);
                    app.flag(&ctx, live, which);
                },
                4 => {
                    plain.toggle(&expected);
                    app.toggle(&ctx, live);
                },
                else => {
                    plain.movePoint(&expected, &expected);
                    app.movePoint(&ctx, live, live);
                },
            }
        }
        host.flush();
        try t.expectEqualDeep(expected, live.*);
        try t.expectEqualDeep(scratch, draft);
        try t.expectEqual(plain.badge(&expected), host.points);
        try t.expectEqual(plain.visible(&expected), host.shown);
    }
}

test "a local value copy stays independent, even when the destination is the original" {
    var rows = [_]d.Task{ .{ .points = 87 }, .{ .points = 123_456 } };
    var expected = rows;
    var trace: Trace = .{};
    var ctx = trace.context(&rows);
    for (0..2) |to| {
        plain.fromCopy(&expected, 1, &expected[to]);
        app.fromCopy(&ctx, &rows, 1, &rows[to]);
        try t.expectEqualDeep(expected, rows);
        try trace.check(&.{
            read(1, .done),    read(1, .points),   read(1, .flags_urgent), read(1, .backup_urgent),
            read(to, .points), write(to, .points), write(to, .points),
        });
    }
}

test "a slice spanning live rows and adjacent drafts observes only the intersection" {
    var trace: Trace = .{};
    var data: [6]d.Task = @splat(.{});
    var ctx = trace.context(data[2..4]);
    app.completeAll(&ctx, &data);
    try trace.check(&.{ write(0, .done), write(1, .done) });
    for (data) |task| try t.expect(task.done);
    data = @splat(.{});
    app.completeAll(&ctx, data[3..]);
    try trace.check(&.{write(1, .done)});
    data = @splat(.{});
    app.completeAll(&ctx, data[1..3]);
    try trace.check(&.{write(0, .done)});
}

test "an alias keeps its target after the source of the choice changes" {
    var trace: Trace = .{};
    var rows: [2]d.Task = @splat(.{});
    var ctx = trace.context(&rows);
    app.captured(&ctx, &rows[0], &rows[1]);
    try trace.check(&.{ read(0, .done), read(0, .done), write(0, .done), write(1, .done) });
    try t.expect(rows[0].done and rows[1].done);
    var draft: d.Task = .{};
    app.captured(&ctx, &rows[0], &draft);
    try trace.check(&.{ read(0, .done), read(0, .done), write(0, .done), write(0, .done) });
    try t.expect(rows[0].done and !draft.done);
}
