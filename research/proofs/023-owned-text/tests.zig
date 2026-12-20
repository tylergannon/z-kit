const std = @import("std");
const t = std.testing;
const d = @import("domain");
const app = @import("app");
const plain = @import("plain");
const Store = @import("host.zig").Store;

fn key(slot: usize, field: d.Field) d.Key {
    return .{ .slot = slot, .field = field };
}

const Audit = struct {
    reads: [64]d.Key = undefined,
    changes: [64]d.Key = undefined,
    nr: usize = 0,
    nw: usize = 0,

    fn read(user: *anyopaque, k: d.Key) void {
        const self: *Audit = @ptrCast(@alignCast(user));
        self.reads[self.nr] = k;
        self.nr += 1;
    }

    fn change(user: *anyopaque, k: d.Key) void {
        const self: *Audit = @ptrCast(@alignCast(user));
        self.changes[self.nw] = k;
        self.nw += 1;
    }

    fn watch(self: *Audit, store: *Store) void {
        store.observer = .{ .user = self, .onRead = read, .onChange = change };
    }

    fn check(self: *Audit, reads: []const d.Key, changes: []const d.Key) !void {
        try t.expectEqualDeep(reads, @as([]const d.Key, self.reads[0..self.nr]));
        try t.expectEqualDeep(changes, @as([]const d.Key, self.changes[0..self.nw]));
        self.* = .{};
    }
};

test "old title survives rename, caller buffer reuse and identical content" {
    var store = try Store.init(t.allocator, 1);
    defer store.deinit();
    var audit: Audit = .{};
    audit.watch(&store);
    var buffer = "café".*;
    try store.run(0, .{ .edit = &buffer });
    const owned = store.rows[0].title;
    try t.expect(owned.ptr != &buffer);
    try store.run(0, .{ .edit = &buffer });
    try t.expect(owned.ptr == store.rows[0].title.ptr);
    @memset(&buffer, 'x');
    try audit.check(&.{}, &.{key(0, .title)});
    try store.run(0, .{ .remember = "new\x00name" });
    try audit.check(&.{key(0, .title)}, &.{ key(0, .title), key(0, .note) });
    try t.expectEqualStrings("café", store.rows[0].note);
    try t.expectEqualStrings("new\x00name", store.rows[0].title);
    try t.expectEqual(8, try store.width(0, true));
    try t.expectEqual(5, try store.width(0, false));
    try audit.check(&.{ key(0, .title), key(0, .note) }, &.{});
}

test "whole task copy observes all fields and owns no bytes" {
    var store = try Store.init(t.allocator, 2);
    defer store.deinit();
    try store.recycle(1, "after lunch");
    var audit: Audit = .{};
    audit.watch(&store);
    try store.run(1, .{ .copied = store.rows[1].title[6..] });
    try t.expectEqualStrings("lunch", store.rows[1].title);
    try t.expectEqualStrings("after lunch", store.rows[1].note);
    try audit.check(&.{ key(1, .done), key(1, .points), key(1, .flags_urgent), key(1, .backup_urgent), key(1, .title), key(1, .note) }, &.{ key(1, .title), key(1, .note) });
}

test "two live titles can trade places, including equal targets" {
    var store = try Store.init(t.allocator, 2);
    defer store.deinit();
    try store.recycle(0, "pear");
    try store.recycle(1, "plum");
    var audit: Audit = .{};
    audit.watch(&store);
    try store.run(0, .{ .swap = 1 });
    try t.expectEqualStrings("plum", store.rows[0].title);
    try t.expectEqualStrings("pear", store.rows[1].title);
    try audit.check(&.{ key(0, .title), key(1, .title) }, &.{ key(0, .title), key(1, .title) });
    try store.run(0, .{ .swap = 0 });
    try audit.check(&.{ key(0, .title), key(0, .title) }, &.{});
}

test "a write followed by restoration publishes only net changes" {
    var store = try Store.init(t.allocator, 1);
    defer store.deinit();
    try store.recycle(0, "first");
    const original = store.rows[0].title;
    var audit: Audit = .{};
    audit.watch(&store);
    try store.run(0, .{ .cycle = "second" });
    try t.expectEqualStrings("second", store.rows[0].note);
    try t.expectEqualStrings("first", store.rows[0].title);
    try t.expectEqual(original.ptr, store.rows[0].title.ptr);
    try audit.check(&.{ key(0, .title), key(0, .title) }, &.{key(0, .note)});
    try store.run(0, .{ .remember = "" });
    try t.expectEqualStrings("", store.rows[0].title);
    try t.expectEqualStrings("first", store.rows[0].note);
}

test "allocation failure at every journal or copy allocation rolls back the entire event and allows retry" {
    try failureSweep(false);
    try failureSweep(true);
}

fn failureSweep(mixed: bool) !void {
    const n = 16;
    var failures: usize = 0;
    while (true) : (failures += 1) {
        var allocator = t.FailingAllocator.init(t.allocator, .{ .resize_fail_index = 0 });
        var store = try Store.init(allocator.allocator(), n);
        defer store.deinit();
        for (0..n) |i| try store.recycle(i, "before");
        var prior: [n]d.Task = undefined;
        @memcpy(&prior, store.rows);
        var audit: Audit = .{};
        audit.watch(&store);
        allocator.fail_index = allocator.alloc_index + failures;
        const command: @import("host.zig").Command = if (mixed) .{ .finishAll = "after" } else .{ .replaceAll = "after" };
        const outstanding = allocator.allocated_bytes - allocator.freed_bytes;
        const result = store.run(0, command);
        if (result) |_| {
            try t.expect(!allocator.has_induced_failure);
        } else |err| {
            try t.expectEqual(error.OutOfMemory, err);
            try t.expect(allocator.has_induced_failure);
            try t.expectEqual(0, audit.nw);
            try t.expectEqual(outstanding, allocator.allocated_bytes - allocator.freed_bytes);
            for (store.rows, prior) |row, old| {
                try t.expectEqualDeep(old, row);
                try t.expectEqual(old.title.ptr, row.title.ptr);
                try t.expectEqualStrings("before", row.title);
                try t.expectEqualStrings("", row.note);
            }
            allocator.fail_index = std.math.maxInt(usize);
            try store.run(0, command);
        }
        try t.expectEqual(if (mixed) @as(usize, 4 * n) else 2 * n, audit.nw);
        for (store.rows, 0..) |row, i| {
            try t.expectEqual(mixed, row.done);
            try t.expectEqual(@as(u32, @intFromBool(mixed)), row.points);
            try t.expectEqualStrings("after", row.title);
            try t.expectEqualStrings("before", row.note);
            for (store.rows[0..i]) |prev| {
                try t.expect(row.title.ptr != prev.title.ptr);
                try t.expect(row.note.ptr != prev.note.ptr);
            }
        }
        if (!allocator.has_induced_failure) break;
    }
    try t.expect(failures >= 2 * n);
}

test "negative control: an address alone mistakes a replacement for the original" {
    var store = try Store.init(t.allocator, 1);
    defer store.deinit();
    try store.recycle(0, "first");
    const saved = &store.rows[0];
    try store.recycle(0, "replacement");
    // This allocation was never freed. Deliberately bypass the generation gate.
    try t.expect(saved == &store.rows[0]);
    var ctx = d.Context{ .allocator = t.allocator, .rows = store.rows };
    app.edit(&ctx, saved, "late");
    try ctx.commit();
    try t.expectEqualStrings("late", store.rows[0].title);
}

test "queued edit follows relocation but rejects reuse, foreign store and generation exhaustion" {
    var store = try Store.init(t.allocator, 1);
    defer store.deinit();
    var other = try Store.init(t.allocator, 1);
    defer other.deinit();
    var bytes = "delayed".*;
    var event = try store.post(0, &bytes);
    defer event.deinit();
    @memset(&bytes, 'x');
    try t.expectError(error.Expired, event.deliver(&other));
    try store.relocate();
    try event.deliver(&store);
    try t.expectEqualStrings("delayed", store.rows[0].title);
    try t.expect(event.value.ptr != store.rows[0].title.ptr);
    var late = try store.post(0, "late");
    defer late.deinit();
    try store.recycle(0, "replacement");
    var audit: Audit = .{};
    audit.watch(&store);
    try t.expectError(error.Expired, late.deliver(&store));
    try audit.check(&.{}, &.{});
    store.generations[0] = std.math.maxInt(u64);
    try t.expectError(error.Exhausted, store.recycle(0, "new"));
    try t.expectEqualStrings("replacement", store.rows[0].title);
}

test "every notification sees the full swap and reentering the host is refused" {
    const Hook = struct {
        store: *Store,
        notifications: usize = 0,
        refused: usize = 0,
        partial: bool = false,

        fn read(_: *anyopaque, _: d.Key) void {}

        fn changed(user: *anyopaque, _: d.Key) void {
            const self: *@This() = @ptrCast(@alignCast(user));
            self.notifications += 1;
            if (!std.mem.eql(u8, self.store.rows[0].title, "b") or
                !std.mem.eql(u8, self.store.rows[1].title, "a")) self.partial = true;
            self.store.run(0, .{ .edit = "nested" }) catch |err| {
                if (err == error.Busy) self.refused += 1;
            };
        }
    };
    var store = try Store.init(t.allocator, 2);
    defer store.deinit();
    try store.recycle(0, "a");
    try store.recycle(1, "b");
    var hook = Hook{ .store = &store };
    store.observer = .{ .user = &hook, .onRead = Hook.read, .onChange = Hook.changed };
    try store.run(0, .{ .swap = 1 });
    try t.expect(!hook.partial);
    try t.expectEqual(2, hook.notifications);
    try t.expectEqual(2, hook.refused);
    try t.expectEqualStrings("b", store.rows[0].title);
}

test "plain Zig oracle: exact bytes and changed field sets after 4096 mixed edits" {
    const words = [_][]const u8{ "", "a", "b", "apple", "café", "柿", "a\x00b", "🍐", "a much longer title than the rest of the inputs in this trace" };
    const n = 8;
    var store = try Store.init(t.allocator, n);
    defer store.deinit();
    var audit: Audit = .{};
    audit.watch(&store);
    var expected: [n]d.Task = @splat(.{});
    var prng = std.Random.DefaultPrng.init(0x2301);
    const rng = prng.random();
    for (0..4096) |step| {
        if (step % 137 == 0) try store.relocate();
        const before = expected;
        const i = rng.uintLessThan(usize, n);
        const j = rng.uintLessThan(usize, n);
        const word = words[rng.uintLessThan(usize, words.len)];
        // Reference slices only borrow static strings. The actual app also
        // receives subslices of its own storage which may be replaced.
        const alias = rng.boolean();
        const offset = rng.uintLessThan(usize, expected[j].title.len + 1);
        const ref = if (alias) expected[j].title[offset..] else word;
        const input = if (alias) store.rows[j].title[offset..] else word;
        switch (rng.uintLessThan(u8, 7)) {
            0 => {
                plain.edit(&expected[i], ref);
                try store.run(i, .{ .edit = input });
            },
            1 => {
                plain.remember(&expected[i], ref);
                try store.run(i, .{ .remember = input });
            },
            2 => {
                plain.swap(&expected[i], &expected[j]);
                try store.run(i, .{ .swap = j });
            },
            3 => {
                plain.copied(&expected, i, ref);
                try store.run(i, .{ .copied = input });
            },
            4 => {
                plain.cycle(&expected[i], ref);
                try store.run(i, .{ .cycle = input });
            },
            5 => {
                plain.finishAll(&expected, ref);
                try store.run(i, .{ .finishAll = input });
            },
            else => {
                plain.replaceAll(&expected, ref);
                try store.run(i, .{ .replaceAll = input });
            },
        }
        var seen: [n]std.EnumSet(d.Field) = @splat(.empty);
        for (audit.changes[0..audit.nw]) |change| {
            try t.expect(change.slot < n);
            try t.expect(change.field == .title or change.field == .note or change.field == .done or change.field == .points);
            try t.expect(!seen[change.slot].contains(change.field));
            seen[change.slot].insert(change.field);
        }
        for (before, expected, store.rows, seen) |old, want, got, changed| {
            try t.expectEqual(want.done, got.done);
            try t.expectEqual(want.points, got.points);
            try t.expectEqual(old.done != want.done, changed.contains(.done));
            try t.expectEqual(old.points != want.points, changed.contains(.points));
            inline for (.{ d.Field.title, d.Field.note }) |f| {
                const bytes = @field(want, @tagName(f));
                try t.expectEqualStrings(bytes, @field(got, @tagName(f)));
                try t.expectEqual(!std.mem.eql(u8, bytes, @field(old, @tagName(f))), changed.contains(f));
            }
        }
        audit = .{};
    }
}

test "reject attempts to retain a returned slice or mutate its bytes" {
    const prelude = "const d = @import(\"domain\");\nconst Task = d.Task;\n";
    for ([_][:0]const u8{
        prelude ++ "pub fn leak(t: *Task) []const u8 { return t.title; }",
        prelude ++ "fn patch(t: *Task) void { t.title[0] = 88; }",
        prelude ++ "fn expose(t: *Task) void { external(t.title); }",
        prelude ++ "fn mutable(t: *Task, value: []u8) void { t.title = value; }",
    }) |src| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        if (@import("lower").lower(arena.allocator(), src)) |_| return error.EscapeAccepted else |err| {
            if (err == error.OutOfMemory) return err;
        }
    }
}

test "nested aliases survive when the source field is also overwritten in the batch" {
    var store = try Store.init(t.allocator, 3);
    defer store.deinit();
    try store.recycle(0, "apricot");
    try store.recycle(1, "pear");
    try store.recycle(2, "peach");
    try store.run(0, .{ .replaceAll = store.rows[0].title[1..] });
    for (store.rows, 0..) |row, i| {
        try t.expectEqualStrings("pricot", row.title);
        for (store.rows[0..i]) |prev| try t.expect(row.title.ptr != prev.title.ptr);
    }
    try t.expectEqualStrings("apricot", store.rows[0].note);
    try t.expectEqualStrings("pear", store.rows[1].note);
    try t.expectEqualStrings("peach", store.rows[2].note);
}

test "a literal default and empty note can replace owned fields" {
    var store = try Store.init(t.allocator, 1);
    defer store.deinit();
    try store.recycle(0, "initial");
    try store.run(0, .{ .remember = "updated" });
    var audit: Audit = .{};
    audit.watch(&store);
    try store.run(0, .reset);
    try store.run(0, .reset);
    try audit.check(&.{}, &.{ key(0, .title), key(0, .note) });
    try t.expectEqualStrings("Untitled", store.rows[0].title);
    try t.expectEqualStrings("", store.rows[0].note);
}
