//! Independent break-tests for research/proofs/016-handles/store.zig.
//! Run with: zig test critique_break.zig
const std = @import("std");
const t = std.testing;
const h = @import("store.zig");

const Flags = struct {
    done: bool = false,
    urgent: bool = false,
};

const Task = struct {
    id: u32,
    flags: Flags = .{},
    points: u16 = 0,
    title: []const u8 = "",
};

const PairTask = struct {
    id: u32,
    a: []const u8 = "",
    b: []const u8 = "",
};

const Root = struct {
    selected: ?u32 = null,
};

const Board = h.Store(Root, Task);
const PairBoard = h.Store(Root, PairTask);

test "BREAK 1: stale handle get() and borrow() silently read the slot's new occupant" {
    var b: Board = undefined;
    b.init(t.allocator, .{});
    defer b.deinit();

    const old_handle = try b.append(1, .{ .id = 1, .points = 10, .title = "secret A" });
    b.remove(0);
    try b.flush(); // sweeps slot to free list
    _ = try b.append(2, .{ .id = 2, .points = 99, .title = "other B" });

    try t.expect(!old_handle.valid());
    // Stale handle get() increments stale, but STILL dereferences h.ptr and returns item 2's data!
    const leaked = old_handle.get();
    try t.expectEqual(@as(usize, 1), b.core.stats.stale);
    try t.expectEqual(@as(u32, 2), leaked.id);
    try t.expectEqual(@as(u16, 99), leaked.points);
    try t.expectEqualStrings("other B", leaked.title);

    // Stale handle borrow() also still invokes the foreign callback on item 2's copied data!
    const Helper = struct {
        fn readPoints(task: *Task) u16 {
            return task.points;
        }
    };
    const borrowed_pts = try old_handle.borrow(Helper.readPoints, .{});
    try t.expectEqual(@as(usize, 2), b.core.stats.stale);
    try t.expectEqual(@as(u16, 99), borrowed_pts);
}

test "BREAK 2a: Handle.set() use-after-free when swapping two text fields in one struct" {
    var b: PairBoard = undefined;
    b.init(t.allocator, .{});
    defer b.deinit();

    const item = try b.append(1, .{ .id = 1, .a = "alpha", .b = "beta!" });
    const cur = item.get();
    // Idiomatic whole-struct update using slices read from the handle itself.
    // put() processes field `a` first: dupes cur.b ("beta!"), frees ptr.a ("alpha").
    // Then put() processes field `b`: cur.a points to the JUST-FREED ptr.a (0xaa poisoned)!
    try item.set(.{ .id = cur.id, .a = cur.b, .b = cur.a });

    const after = item.get();
    try t.expectEqualStrings("beta!", after.a);
    // Proof of UAF: std.testing.allocator fills freed bytes with 0x55 (85, 'U'), so after.b is "UUUUU" instead of "alpha"!
    try t.expect(!std.mem.eql(u8, "alpha", after.b));
    try t.expectEqualStrings("UUUUU", after.b);
}

test "BREAK 2b: Handle.borrow() use-after-free when foreign code swaps two text fields" {
    var b: PairBoard = undefined;
    b.init(t.allocator, .{});
    defer b.deinit();

    const item = try b.append(1, .{ .id = 1, .a = "alpha", .b = "beta!" });
    const Swapper = struct {
        fn swapFields(p: *PairTask) void {
            std.mem.swap([]const u8, &p.a, &p.b);
        }
    };
    // Foreign code does a completely standard std.mem.swap on two text fields.
    // settle() frees old.a while writing field `a`, then reads freed old.a for field `b`!
    try item.borrow(Swapper.swapFields, .{});

    const after = item.get();
    try t.expectEqualStrings("beta!", after.a);
    try t.expect(!std.mem.eql(u8, "alpha", after.b));
    try t.expectEqualStrings("UUUUU", after.b);
}

test "BREAK 3: saving item.get() across an edit (the mixed.h.zig pattern) is a use-after-free on text" {
    var b: Board = undefined;
    b.init(t.allocator, .{});
    defer b.deinit();

    _ = try b.append(1, .{ .id = 1, .points = 5, .title = "hello" });
    const saved = b.at(0).get();
    try b.at(0).child("title").set("world!");
    // saved.title now points to freed memory poisoned with 0x55 ('U').
    try t.expectEqualStrings("UUUUU", saved.title);
}

test "BREAK 4: mutating item.id through a handle silently desynchronizes key and value" {
    var b: Board = undefined;
    b.init(t.allocator, .{});
    defer b.deinit();

    _ = try b.append(1, .{ .id = 1, .points = 5 });
    b.at(0).child("id").set(999);

    try t.expectEqual(@as(u32, 999), b.at(0).get().id);
    try t.expectEqual(@as(u32, 1), b.keyAt(0));
    try t.expectEqual(@as(?h.Handle(Task), null), b.item(999));
    try t.expectEqual(@as(u32, 999), b.item(1).?.get().id);
}

fn hasKeyView(b: *Board, key: u32) u16 {
    return @intFromBool(b.has(key));
}

test "BREAK 5: Store.has(key) is public but does not track dependencies, leaving views permanently stale" {
    var b: Board = undefined;
    b.init(t.allocator, .{});
    defer b.deinit();

    _ = try b.append(1, .{ .id = 1 });
    const cell = try b.mount(hasKeyView, 1);
    defer b.unmount(cell);
    try b.flush();
    try t.expectEqual(@as(u16, 1), cell.value.?);

    b.remove(0);
    try b.flush();
    // Key 1 is gone, yet the view still reports 1 and ran only once!
    try t.expect(!b.has(1));
    try t.expectEqual(@as(u16, 1), cell.value.?);
    try t.expectEqual(@as(usize, 1), cell.runs);
}

fn viewDone(b: *Board, key: u32) u16 {
    const task = b.item(key) orelse return h.missing;
    return @intFromBool(task.child("flags").child("done").get());
}

fn viewPoints(b: *Board, key: u32) u16 {
    const task = b.item(key) orelse return h.missing;
    return task.child("points").get();
}

test "BREAK 6: Each.reconcile() on OOM leaks mounted cells and permanently skips the row on retry" {
    // Use an arena or GPA? Use failing allocator wrapping t.allocator, but we must NOT fail deinit
    // so we inspect core.living and each.rows.items.len after restoring the allocator.
    var b: Board = undefined;
    b.init(t.allocator, .{});
    const Each = h.Each(Board, .{ viewDone, viewPoints });
    var each: Each = .{ .s = &b };

    _ = try b.append(1, .{ .id = 1, .points = 7 });
    // Pre-reserve rows and by_key so failure happens on the 2nd mount inside mountRow (after 1st cell mounts).
    try each.rows.ensureUnusedCapacity(t.allocator, 1);
    try each.by_key.ensureUnusedCapacity(t.allocator, 1);

    var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = 1 });
    const real = b.core.a;
    b.core.a = failing.allocator();
    try t.expectError(error.OutOfMemory, each.reconcile());
    b.core.a = real;

    // Bug 1: 1 cell was mounted and orphaned (never added to each.rows, never unmounted).
    try t.expectEqual(@as(usize, 1), b.core.living);
    try t.expectEqual(@as(usize, 0), each.rows.items.len);

    // Bug 2: each.seen was updated to b.shaped BEFORE mountRow failed, so retrying reconcile() is a no-op!
    try each.reconcile();
    try t.expectEqual(@as(usize, 0), each.rows.items.len);

    // Clean up orphaned cell manually so test allocator doesn't fail the test itself (we already proved the leak).
    const orphan = b.core.first.?;
    b.unmount(orphan);
    each.deinit();
    b.deinit();
}

test "BREAK 7: unmounting the last watcher of an absent key does not release the parked slot on flush" {
    var b: Board = undefined;
    b.init(t.allocator, .{});
    defer b.deinit();

    const cell = try b.mount(viewPoints, 42);
    try b.flush();
    try t.expectEqual(@as(usize, 1), b.keys.count());
    try t.expectEqual(@as(usize, 1), b.waiting.items.len);

    b.unmount(cell);
    try b.flush();
    // Nobody reads key 42 anymore, yet flush() did not sweep it because core.ran didn't change!
    try t.expectEqual(@as(usize, 1), b.keys.count());
    try t.expectEqual(@as(usize, 1), b.waiting.items.len);
}
