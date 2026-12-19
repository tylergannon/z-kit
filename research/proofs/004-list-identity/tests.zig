const std = @import("std");
const m = @import("model.zig");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;

test "identity and position bindings through relocation, reorder, insert, delete and recycle" {
    var model = m.Model.init(gpa);
    defer model.deinit();
    const a = try model.insert(0, .{});
    const b = try model.insert(1, .{});
    model.selectId(a);
    model.selectPos(0);

    var id_sink: m.Sink = .{};
    var pos_sink: m.Sink = .{};
    const by_id = try model.mount(m.byId, &id_sink);
    const by_pos = try model.mount(m.byPos, &pos_sink);
    try expectEqualStrings("open", id_sink.last);
    try expectEqualStrings("open", pos_sink.last);

    // Growth past capacity relocates the slot backing; views hold no pointers.
    const before = @intFromPtr(model.slots.ptr);
    const c = try model.insert(2, .{ .done = true });
    try expectEqual(@as(u32, 2), model.relocations);
    try expect(before != @intFromPtr(model.slots.ptr));
    try model.flush();
    try expectEqual(@as(u32, 1), model.evals(by_id)); // insert is invisible to an ID lookup
    try expectEqual(@as(u32, 2), model.evals(by_pos)); // conservative: structure changed

    // Unrelated item write: neither binding reruns.
    try model.set(b, "points", 7);
    try model.flush();
    try expectEqual(@as(u32, 1), model.evals(by_id));
    try expectEqual(@as(u32, 2), model.evals(by_pos));

    // Nested write on A after relocation reaches both bindings.
    try model.set(a, "done", true);
    try model.flush();
    try expectEqualStrings("done", id_sink.last);
    try expectEqualStrings("done", pos_sink.last);

    // Reorder: position follows the new occupant (B), identity follows A.
    try model.move(0, 2);
    try model.flush();
    try expectEqual(@as(u32, 2), model.evals(by_id));
    try expectEqualStrings("done", id_sink.last);
    try expectEqualStrings("open", pos_sink.last);

    // Equal visible output, different occupant: must rebind without a render.
    const d = try model.insert(0, .{});
    const calls = pos_sink.calls;
    try model.flush();
    try expectEqual(calls, pos_sink.calls);
    const pos_evals = model.evals(by_pos);
    try model.set(b, "done", true); // old occupant: no longer observed
    try model.flush();
    try expectEqual(pos_evals, model.evals(by_pos));
    try model.set(d, "done", true); // new occupant
    try model.flush();
    try expectEqualStrings("done", pos_sink.last);

    // Same for identity: A and C both read "done".
    model.selectId(c);
    const id_calls = id_sink.calls;
    try model.flush();
    try expectEqual(id_calls, id_sink.calls);
    const id_evals = model.evals(by_id);
    try model.set(a, "done", false);
    try model.flush();
    try expectEqual(id_evals, model.evals(by_id));

    // Delete C: identity reports missing; its slot is recycled with a new generation.
    try model.remove(c);
    try model.flush();
    try expectEqualStrings("missing", id_sink.last);
    const e = try model.insert(model.len(), .{ .done = true });
    try expectEqual(c.slot, e.slot);
    try expectEqual(c.gen + 1, e.gen);
    try expectEqual(@as(?m.Task, null), model.get(c));
    try std.testing.expectError(error.Missing, model.set(c, "done", false));
    const evals_after_delete = model.evals(by_id);
    try model.set(e, "done", false); // new occupant must not reach the old subscription
    try model.flush();
    try expectEqual(evals_after_delete, model.evals(by_id));
    try expectEqualStrings("missing", id_sink.last);

    // Explicit out-of-range positions and operations.
    model.selectPos(99);
    try model.flush();
    try expectEqualStrings("out-of-range", pos_sink.last);
    try std.testing.expectError(error.OutOfRange, model.move(0, 99));
    try std.testing.expectError(error.OutOfRange, model.insert(99, .{}));

    // Dispose with an update queued: no callback after disposal.
    model.selectPos(0);
    const final_calls = pos_sink.calls;
    model.dispose(by_pos);
    try model.flush();
    try expectEqual(final_calls, pos_sink.calls);
    model.selectId(e);
    try model.flush();
    try expectEqualStrings("open", id_sink.last);
}

test "a binding's dependency set is exactly its last successful path" {
    var model = m.Model.init(gpa);
    defer model.deinit();
    const a = try model.insert(0, .{});
    var sink: m.Sink = .{};
    model.selectPos(5);
    const v = try model.mount(m.byPos, &sink);
    try expectEqual(@as(usize, 2), model.deps(v).len); // sel_pos, structure
    model.selectPos(0);
    try model.flush();
    try expectEqual(@as(usize, 3), model.deps(v).len);
    try expectEqual(a, model.deps(v)[2].source.field.id);
    try expectEqual(.done, model.deps(v)[2].source.field.tag);
}

test "failed rebinding keeps the previous dependency set" {
    var failing = std.testing.FailingAllocator.init(gpa, .{});
    var model = m.Model.init(failing.allocator());
    defer model.deinit();
    _ = try model.insert(0, .{ .done = true });
    var sink: m.Sink = .{};
    model.selectPos(1);
    _ = try model.mount(m.byPos, &sink); // reads 2 sources, shows out-of-range
    model.selectPos(0); // rerun must now record 3 sources
    failing.fail_index = failing.alloc_index;
    try std.testing.expectError(error.OutOfMemory, model.flush());
    try expectEqualStrings("out-of-range", sink.last);
    failing.fail_index = std.math.maxInt(usize);
    try model.flush(); // old deps still see sel_pos as changed
    try expectEqualStrings("done", sink.last);
}

// ---- Reference model: a plain ordered list with never-reused keys ----

const RefItem = struct { key: usize, task: m.Task };
const Ref = struct {
    items: std.ArrayList(RefItem) = .empty,
    sel_key: ?usize = null,
    sel_pos: usize = 0,

    fn find(r: *const Ref, key: usize) ?usize {
        for (r.items.items, 0..) |it, i| if (it.key == key) return i;
        return null;
    }
    fn byId(r: *const Ref) m.Text {
        const key = r.sel_key orelse return "none";
        const i = r.find(key) orelse return "missing";
        return if (r.items.items[i].task.done) "done" else "open";
    }
    fn byPos(r: *const Ref) m.Text {
        if (r.sel_pos >= r.items.items.len) return "out-of-range";
        return if (r.items.items[r.sel_pos].task.done) "done" else "open";
    }
};

fn expectSame(model: *const m.Model, ref: *const Ref, ids: []const m.Id) !void {
    try expectEqual(ref.items.items.len, model.len());
    var live: usize = 0; // no orphaned slots left behind by a failed write
    for (model.slots[0..model.slot_count]) |s| live += @intFromBool(s.live);
    try expectEqual(model.len(), live);
    for (ref.items.items, 0..) |it, pos| {
        try expectEqual(ids[it.key], model.idAt(pos).?);
        try expectEqual(it.task, model.get(ids[it.key]).?);
    }
}

/// Runs a seeded mix of operations against both models. Returns allocation count.
fn mixed(policy: m.Policy, seed: u64, fail_index: usize) !usize {
    var failing = std.testing.FailingAllocator.init(gpa, .{ .fail_index = fail_index });
    var model = m.Model.init(failing.allocator());
    model.policy = policy;
    defer model.deinit();
    var ref: Ref = .{};
    defer ref.items.deinit(gpa);
    var ids: std.ArrayList(m.Id) = .empty; // key -> Id, never shrinks
    defer ids.deinit(gpa);
    var sinks = [2]m.Sink{ .{}, .{} };
    var views: [2]?m.ViewId = .{ null, null };
    const bindings = [2]m.Binding{ m.byId, m.byPos };
    var expected_calls = [2]u32{ 0, 0 };

    var prng = std.Random.DefaultPrng.init(seed);
    const rand = prng.random();
    for (0..400) |_| {
        const n = ref.items.items.len;
        const key = if (ids.items.len == 0) 0 else rand.uintLessThan(usize, ids.items.len);
        const pos = rand.uintLessThan(usize, n + 2);
        var out_of_range = false;
        const result: anyerror!void = switch (rand.uintLessThan(u8, 8)) {
            0, 1 => blk: {
                const task: m.Task = .{ .done = rand.boolean() };
                out_of_range = pos > n;
                const id = model.insert(pos, task) catch |err| break :blk err;
                try ids.append(gpa, id);
                try ref.items.insert(gpa, pos, .{ .key = ids.items.len - 1, .task = task });
            },
            2 => if (ids.items.len > 0) blk: {
                model.remove(ids.items[key]) catch |err| break :blk err;
                _ = ref.items.orderedRemove(ref.find(key).?);
            },
            3 => blk: {
                const to = rand.uintLessThan(usize, n + 1);
                out_of_range = pos >= n or to >= n;
                model.move(pos, to) catch |err| break :blk err;
                ref.items.insertAssumeCapacity(to, ref.items.orderedRemove(pos));
            },
            4 => if (ids.items.len > 0) blk: {
                const done = rand.boolean();
                model.set(ids.items[key], "done", done) catch |err| break :blk err;
                ref.items.items[ref.find(key).?].task.done = done;
            },
            5 => if (ids.items.len > 0) {
                model.selectId(ids.items[key]);
                ref.sel_key = key;
            },
            6 => {
                model.selectPos(pos);
                ref.sel_pos = pos;
            },
            else => blk: {
                const i = rand.uintLessThan(usize, 2);
                if (views[i]) |v| {
                    model.dispose(v);
                    views[i] = null;
                } else {
                    views[i] = model.mount(bindings[i], &sinks[i]) catch |err| break :blk err;
                    expected_calls[i] += 1;
                }
            },
        };
        result catch |err| switch (err) {
            error.OutOfMemory => failing.fail_index = std.math.maxInt(usize), // heal
            error.Missing => try expect(ref.find(key) == null),
            error.OutOfRange => try expect(out_of_range),
            else => return err,
        };
        if (result) |_| try expect(!out_of_range) else |_| {}
        try expectSame(&model, &ref, ids.items);

        const before = [2]m.Text{ sinks[0].last, sinks[1].last };
        model.flush() catch |err| {
            try expectEqual(error.OutOfMemory, err);
            failing.fail_index = std.math.maxInt(usize);
            try model.flush(); // retry with the same views and deps
        };
        const want = [2]m.Text{ ref.byId(), ref.byPos() };
        for (0..2) |i| if (views[i] != null) {
            try expectEqualStrings(want[i], sinks[i].last);
            if (!std.mem.eql(u8, before[i], want[i])) expected_calls[i] += 1;
        };
        try expectEqual(expected_calls, [2]u32{ sinks[0].calls, sinks[1].calls });
    }
    if (seed == 0x5005) try expect(model.relocations >= 3);
    if (fail_index != std.math.maxInt(usize)) try expect(failing.has_induced_failure);
    return failing.alloc_index;
}

test "mixed operations match a reference model" {
    for (policies) |policy| {
        for (0..1024) |i| _ = try mixed(policy, 0x5005 + i, std.math.maxInt(usize));
    }
}

test "allocation failure at every point leaves a consistent model" {
    for (policies) |policy| {
        const total = try mixed(policy, 0x5005, std.math.maxInt(usize));
        for (0..total) |i| _ = try mixed(policy, 0x5005, i);
    }
}

const policies = [_]m.Policy{ .always, .revisions, .values };

test "equivalent output with three amounts of work, including reuse before flush" {
    for (policies, 0..) |policy, i| {
        var model = m.Model.init(gpa);
        model.policy = policy;
        defer model.deinit();
        const a = try model.insert(0, .{});
        const b = try model.insert(1, .{});
        model.selectId(a);
        var id_sink: m.Sink = .{};
        var pos_sink: m.Sink = .{};
        const id = try model.mount(m.byId, &id_sink);
        const pos = try model.mount(m.byPos, &pos_sink);

        _ = try model.insert(2, .{}); // relocate without changing the first row
        try model.flush();
        try model.set(a, "points", 1); // observed task, unobserved field
        try model.flush();
        try model.move(0, 1); // B replaces A, same text
        try model.flush();
        try model.set(a, "done", true); // only the identity view should change
        try model.flush();
        try expectEqualStrings("done", id_sink.last);
        try expectEqualStrings("open", pos_sink.last);
        try model.set(b, "done", true);
        try model.flush();
        try expectEqualStrings("done", pos_sink.last);

        try model.remove(a);
        const c = try model.insert(1, .{ .done = true });
        try expectEqual(a.slot, c.slot);
        try expect(a.gen != c.gen);
        try model.flush();
        try expectEqualStrings("missing", id_sink.last);
        try model.set(c, "done", false);
        try model.flush();
        try expectEqualStrings("missing", id_sink.last);
        try expectEqualStrings("done", pos_sink.last);
        try expectEqual(3, id_sink.calls);
        try expectEqual(2, pos_sink.calls);
        try expectEqual(([_]u32{ 8, 4, 3 })[i], model.evals(id));
        try expectEqual(([_]u32{ 8, 6, 3 })[i], model.evals(pos));
    }
}

test "generation exhaustion leaves the last occupant live" {
    var model = m.Model.init(gpa);
    defer model.deinit();
    const a = try model.insert(0, .{});
    model.slots[a.slot].gen = std.math.maxInt(u32);
    const last = model.idAt(0).?;
    try std.testing.expectError(error.GenerationExhausted, model.remove(last));
    try expectEqual(last, model.idAt(0).?);
    try expect(model.get(last) != null);
    try expect(model.get(a) == null);
}

test "both dependency buffers can be reused without allocation after warmup" {
    var failing = std.testing.FailingAllocator.init(gpa, .{});
    var model = m.Model.init(failing.allocator());
    model.policy = .values;
    defer model.deinit();
    const a = try model.insert(0, .{});
    _ = try model.insert(1, .{});
    var sink: m.Sink = .{};
    _ = try model.mount(m.byPos, &sink);
    try model.set(a, "done", true);
    try model.flush();
    failing.fail_index = failing.alloc_index;
    failing.resize_fail_index = failing.resize_index;
    for (0..1000) |step| {
        model.selectPos((step + 1) % 2);
        try model.flush();
    }
    try expectEqual(1002, sink.calls);
    try expect(!failing.has_induced_failure);
}
