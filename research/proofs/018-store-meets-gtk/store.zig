//! State reached through handles. A helper that edits state takes a
//! `Handle(T)` and calls `set` on it, so the store sees each write as it
//! happens and an event costs what it wrote.
//!
//! Where each part comes from:
//! - A handle carries where it points as data, not in its type, as Dioxus
//!   stores do. `flags` and `backup` both give `Handle(Flags)`, so a helper
//!   compiles once. The position is one number, the preorder leaf index that
//!   proof 011 computed at compile time.
//! - Readers hang off the value they read in a linked list, as in Preact, Vue
//!   and Svelte. A write walks that list. No table is searched.
//! - Reading a struct subscribes to everything under it, and writing a struct
//!   wakes only the leaves whose value changed. This is Dioxus's deep read and
//!   write with 011's equality check at each leaf.
//! - A list item is named by a key. Readers of an item whose key stays do not
//!   rerun on add, remove or reorder. Readers of the list's shape rerun on
//!   any of them. These are rules 5 to 7 of Floem's store.
//! - A handle to a removed item is refused by a generation check, as in mach,
//!   zpool and proof 004.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const missing: u16 = std.math.maxInt(u16);

/// The readers of one value.
pub const Head = struct { first: ?*Link = null };

const Link = struct {
    cell: *Cell,
    head: *Head,
    prev: ?*Link = null,
    next: ?*Link = null,
    in_cell: ?*Link,
};

pub const Cell = struct {
    run: *const fn (*anyopaque, u32) u16,
    ctx: *anyopaque,
    arg: u32,
    value: ?u16 = null,
    links: ?*Link = null,
    queued: bool = false,
    prev: ?*Cell = null,
    next: ?*Cell = null,
    runs: usize = 0,
    changes: usize = 0,
};

pub const Stats = struct {
    reads: usize = 0,
    writes: usize = 0,
    edges: usize = 0,
    calls: usize = 0,
    patches: usize = 0,
    /// Uses of a handle whose item has been removed. Each was refused.
    stale: usize = 0,
};

/// Views, their queue and their subscriptions. Knows nothing of the data.
pub const Core = struct {
    a: Allocator,
    active: ?*Cell = null,
    first: ?*Cell = null,
    spare: ?*Link = null,
    failed: bool = false,
    stats: Stats = .{},
    living: usize = 0,
    /// View runs since the start. Never reset.
    ran: usize = 0,

    pub fn deinit(c: *Core) void {
        std.debug.assert(c.living == 0 and c.first == null);
        while (c.spare) |l| {
            c.spare = l.in_cell;
            c.a.destroy(l);
        }
    }

    pub fn mount(c: *Core, run: *const fn (*anyopaque, u32) u16, ctx: *anyopaque, arg: u32) !*Cell {
        const cell = try c.a.create(Cell);
        cell.* = .{ .run = run, .ctx = ctx, .arg = arg };
        c.living += 1;
        c.schedule(cell);
        return cell;
    }

    pub fn unmount(c: *Core, cell: *Cell) void {
        std.debug.assert(c.active == null);
        if (cell.queued) c.unlink(cell);
        c.detach(cell);
        c.living -= 1;
        c.a.destroy(cell);
    }

    fn schedule(c: *Core, cell: *Cell) void {
        if (cell.queued) return;
        cell.queued = true;
        cell.next = c.first;
        if (c.first) |f| f.prev = cell;
        c.first = cell;
    }

    fn unlink(c: *Core, cell: *Cell) void {
        if (cell.prev) |p| p.next = cell.next else c.first = cell.next;
        if (cell.next) |n| n.prev = cell.prev;
        cell.prev = null;
        cell.next = null;
        cell.queued = false;
    }

    /// Unhooks a view from every value it read. Each step is a pointer swap.
    fn detach(c: *Core, cell: *Cell) void {
        while (cell.links) |l| {
            if (l.prev) |p| p.next = l.next else l.head.first = l.next;
            if (l.next) |n| n.prev = l.prev;
            cell.links = l.in_cell;
            l.in_cell = c.spare;
            c.spare = l;
        }
    }

    pub fn track(c: *Core, head: *Head) void {
        const cell = c.active orelse return;
        if (c.failed) return;
        // One view runs at a time, so it is at the front if already linked.
        if (head.first) |f| if (f.cell == cell) return;
        const l = c.spare orelse c.a.create(Link) catch {
            c.failed = true;
            return;
        };
        if (c.spare != null) c.spare = l.in_cell;
        l.* = .{ .cell = cell, .head = head, .next = head.first, .in_cell = cell.links };
        if (head.first) |f| f.prev = l;
        head.first = l;
        cell.links = l;
    }

    pub fn wake(c: *Core, head: *Head) void {
        var link = head.first;
        while (link) |l| : (link = l.next) {
            c.stats.edges += 1;
            c.schedule(l.cell);
        }
    }

    /// Reruns each woken view once. With nothing woken this is one test.
    pub fn flush(c: *Core) !void {
        while (c.first) |cell| {
            c.detach(cell);
            c.active = cell;
            c.failed = false;
            const value = cell.run(cell.ctx, cell.arg);
            c.active = null;
            if (c.failed) return error.OutOfMemory;
            c.unlink(cell);
            cell.runs += 1;
            c.ran += 1;
            c.stats.calls += 1;
            if (cell.value != value) {
                cell.value = value;
                cell.changes += 1;
                c.stats.patches += 1;
            }
        }
    }
};

/// What a handle needs from the thing it points into.
pub const Record = struct {
    core: *Core,
    heads: [*]Head,
    /// Raised when the item is removed. A handle made earlier no longer matches.
    gen: u32 = 0,
};

pub const Text = []const u8;

fn checkValue(comptime T: type) void {
    switch (@typeInfo(T)) {
        .bool, .int, .@"enum" => {},
        .optional => |o| if (hasText(o.child)) @compileError("optional text is not supported") else checkValue(o.child),
        .@"struct" => |r| for (r.field_types) |F| checkValue(F),
        else => if (T != Text) @compileError("state holds values and text only, found " ++ @typeName(T)),
    }
}

/// Leaves under a type, in preorder. A struct is the sum of its fields.
pub fn leafCount(comptime T: type) u16 {
    if (@typeInfo(T) != .@"struct") return 1;
    var count: u16 = 0;
    for (@typeInfo(T).@"struct".field_types) |F| count += leafCount(F);
    return count;
}

fn leafOffset(comptime T: type, comptime name: []const u8) u16 {
    @setEvalBranchQuota(100_000);
    const info = @typeInfo(T).@"struct";
    var at: u16 = 0;
    for (info.field_names, info.field_types) |n, F| {
        if (std.mem.eql(u8, n, name)) return at;
        at += leafCount(F);
    }
    @compileError("unknown field " ++ name);
}

fn hasText(comptime T: type) bool {
    if (T == Text) return true;
    if (@typeInfo(T) != .@"struct") return false;
    for (@typeInfo(T).@"struct".field_types) |F| if (hasText(F)) return true;
    return false;
}

fn Fallible(comptime T: type, comptime R: type) type {
    return if (hasText(T)) Allocator.Error!R else R;
}

fn same(comptime T: type, a: T, b: T) bool {
    return if (T == Text) std.mem.eql(u8, a, b) else std.meta.eql(a, b);
}

/// Writes each leaf that differs and wakes its readers. The store keeps its
/// own copy of any text, and frees the copy it replaces.
fn put(comptime T: type, rec: *Record, leaf: u16, ptr: *T, value: T) Fallible(T, void) {
    if (@typeInfo(T) == .@"struct") {
        const info = @typeInfo(T).@"struct";
        comptime var at: u16 = 0;
        inline for (info.field_names, info.field_types) |name, F| {
            if (comptime hasText(F))
                try put(F, rec, leaf + at, &@field(ptr, name), @field(value, name))
            else
                put(F, rec, leaf + at, &@field(ptr, name), @field(value, name));
            at += comptime leafCount(F);
        }
        return;
    }
    if (same(T, ptr.*, value)) return;
    if (T == Text) {
        const copy: Text = if (value.len == 0) "" else try rec.core.a.dupe(u8, value);
        if (ptr.len != 0) rec.core.a.free(ptr.*);
        ptr.* = copy;
    } else ptr.* = value;
    rec.core.wake(&rec.heads[leaf]);
}

fn exchange(comptime T: type, ra: ?*Record, la: u16, pa: *T, rb: ?*Record, lb: u16, pb: *T) void {
    if (@typeInfo(T) == .@"struct") {
        const info = @typeInfo(T).@"struct";
        comptime var at: u16 = 0;
        inline for (info.field_names, info.field_types) |name, F| {
            exchange(F, ra, la + at, &@field(pa, name), rb, lb + at, &@field(pb, name));
            at += comptime leafCount(F);
        }
        return;
    }
    if (same(T, pa.*, pb.*)) return;
    std.mem.swap(T, pa, pb);
    if (ra) |rec| rec.core.wake(&rec.heads[la]);
    if (rb) |rec| rec.core.wake(&rec.heads[lb]);
}

/// After foreign code has had a plain pointer: wake the leaves it changed.
/// Text it assigned is copied and the old copy freed. Bytes changed in place
/// inside a text are not seen, because the kept copy shares them.
fn settle(comptime T: type, rec: *Record, leaf: u16, ptr: *T, old: *const T) Fallible(T, void) {
    if (@typeInfo(T) == .@"struct") {
        const info = @typeInfo(T).@"struct";
        comptime var at: u16 = 0;
        inline for (info.field_names, info.field_types) |name, F| {
            if (comptime hasText(F))
                try settle(F, rec, leaf + at, &@field(ptr, name), &@field(old, name))
            else
                settle(F, rec, leaf + at, &@field(ptr, name), &@field(old, name));
            at += comptime leafCount(F);
        }
        return;
    }
    if (T == Text) {
        if (ptr.ptr == old.ptr and ptr.len == old.len) return;
        const new = ptr.*;
        ptr.* = old.*;
        return put(T, rec, leaf, ptr, new);
    }
    if (!same(T, ptr.*, old.*)) rec.core.wake(&rec.heads[leaf]);
}

fn blank(comptime T: type, ptr: *T) void {
    if (T == Text) ptr.* = "";
    if (@typeInfo(T) != .@"struct") return;
    inline for (@typeInfo(T).@"struct".field_names, @typeInfo(T).@"struct".field_types) |name, F| blank(F, &@field(ptr, name));
}

fn freeText(comptime T: type, a: Allocator, ptr: *T) void {
    if (T == Text) {
        if (ptr.len != 0) a.free(ptr.*);
        ptr.* = "";
    }
    if (@typeInfo(T) != .@"struct") return;
    inline for (@typeInfo(T).@"struct".field_names, @typeInfo(T).@"struct".field_types) |name, F| freeText(F, a, &@field(ptr, name));
}

fn copyText(comptime T: type, a: Allocator, ptr: *T, from: *const T) Allocator.Error!void {
    if (T == Text) {
        if (from.len != 0) ptr.* = try a.dupe(u8, from.*);
    }
    if (@typeInfo(T) != .@"struct") return;
    inline for (@typeInfo(T).@"struct".field_names, @typeInfo(T).@"struct".field_types) |name, F| {
        if (comptime hasText(F)) try copyText(F, a, &@field(ptr, name), &@field(from, name));
    }
}

/// A value somewhere in a store, or a plain value with no store behind it.
/// The type says what it holds and nothing about where it sits.
pub fn Handle(comptime T: type) type {
    comptime checkValue(T);
    return struct {
        ptr: *T,
        rec: ?*Record = null,
        leaf: u16 = 0,
        gen: u32 = 0,

        const Self = @This();
        const leaves = leafCount(T);

        pub fn child(h: Self, comptime name: []const u8) Handle(@FieldType(T, name)) {
            return .{ .ptr = &@field(h.ptr, name), .rec = h.rec, .leaf = h.leaf + comptime leafOffset(T, name), .gen = h.gen };
        }

        /// False once the item this handle was made for has been removed.
        pub fn valid(h: Self) bool {
            const rec = h.rec orelse return true;
            return rec.gen == h.gen;
        }

        /// Text returned here is lent until the next write to that text.
        pub fn get(h: Self) T {
            if (h.rec) |rec| {
                if (rec.gen != h.gen) {
                    rec.core.stats.stale += 1;
                } else if (rec.core.active != null) {
                    rec.core.stats.reads += 1;
                    for (rec.heads[h.leaf..][0..leaves]) |*head| rec.core.track(head);
                }
            }
            return h.ptr.*;
        }

        pub fn set(h: Self, value: T) Fallible(T, void) {
            const rec = h.rec orelse {
                h.ptr.* = value;
                return;
            };
            std.debug.assert(rec.core.active == null);
            if (rec.gen != h.gen) {
                rec.core.stats.stale += 1;
                return;
            }
            rec.core.stats.writes += 1;
            return put(T, rec, h.leaf, h.ptr, value);
        }

        /// Exchanges two values. Text changes hands without being copied.
        pub fn swap(a: Self, b: Self) void {
            if (comptime hasText(T)) std.debug.assert((a.rec == null) == (b.rec == null));
            if (!a.valid() or !b.valid()) {
                (a.rec orelse b.rec.?).core.stats.stale += 1;
                return;
            }
            exchange(T, a.rec, a.leaf, a.ptr, b.rec, b.leaf, b.ptr);
        }

        fn Borrowed(comptime F: type) type {
            return Fallible(T, @typeInfo(F).@"fn".return_type.?);
        }

        /// For code that cannot take a handle. It gets a plain pointer to this
        /// one value, which is compared with a copy when it returns. The cost
        /// follows the size of the value handed out.
        pub fn borrow(h: Self, comptime f: anytype, args: anytype) Borrowed(@TypeOf(f)) {
            var full: std.meta.ArgsTuple(@TypeOf(f)) = undefined;
            inline for (0..args.len) |k| full[k + 1] = args[k];
            var old = h.ptr.*;
            const rec = h.rec orelse {
                full[0] = h.ptr;
                return @call(.auto, f, full);
            };
            if (rec.gen != h.gen) {
                rec.core.stats.stale += 1;
                full[0] = &old;
                return @call(.auto, f, full);
            }
            full[0] = h.ptr;
            const out = @call(.auto, f, full);
            if (comptime hasText(T)) try settle(T, rec, h.leaf, h.ptr, &old) else settle(T, rec, h.leaf, h.ptr, &old);
            return out;
        }
    };
}

/// A handle to a plain value, such as a local draft. Writes through it go
/// straight to the value and wake nothing.
pub fn plain(ptr: anytype) Handle(@TypeOf(ptr.*)) {
    return .{ .ptr = ptr };
}

/// A few standalone values and one keyed list. The store must stay where it
/// is once `init` has run, because items point back at it.
pub fn Store(comptime Root: type, comptime Item: type) type {
    // 018: 016 refused text outside the list here. The window's note and
    // filter text are that. Such text starts empty and is freed in `deinit`.
    return struct {
        const Self = @This();
        const item_leaves = leafCount(Item);

        pub const Slot = struct {
            rec: Record,
            key: u32,
            present: bool = false,
            /// Listed for release once nothing reads it.
            waiting: bool = false,
            /// Readers that asked whether this key exists.
            presence: Head = .{},
            heads: [item_leaves]Head = @splat(.{}),
            value: Item = undefined,
            /// Every slot ever made, for teardown.
            made: ?*Slot,
            free: ?*Slot = null,
        };

        /// One place in the list. The key sits beside the pointer so a walk
        /// over the list's keys reads one block of memory.
        pub const Entry = struct { slot: *Slot, key: u32 };

        /// What the latest change of shape was, for a reader that saw the
        /// shape just before it. Dioxus's store announces a different extent
        /// for push, insert, remove and clear in the same way.
        pub const Change = union(enum) { other, insert: usize, remove: usize, swap: [2]usize };

        core: Core,
        root_rec: Record,
        root_heads: [leafCount(Root)]Head,
        data: Root,
        order: std.ArrayList(Entry) = .empty,
        keys: std.AutoArrayHashMapUnmanaged(u32, *Slot) = .empty,
        /// Readers of which items exist and in what order.
        shape: Head = .{},
        /// Counts changes of membership or order.
        shaped: usize = 0,
        last: Change = .other,
        /// Absent keys that still have a slot: just removed, or being watched.
        waiting: std.ArrayList(*Slot) = .empty,
        unswept: bool = false,
        swept_at: usize = 0,
        made: ?*Slot = null,
        free: ?*Slot = null,

        pub fn init(s: *Self, a: Allocator, root_value: Root) void {
            s.* = .{ .core = .{ .a = a }, .root_rec = undefined, .root_heads = @splat(.{}), .data = root_value };
            blank(Root, &s.data); // 018
            s.root_rec = .{ .core = &s.core, .heads = &s.root_heads };
        }

        pub fn deinit(s: *Self) void {
            const a = s.core.a;
            for (s.order.items) |entry| freeText(Item, a, &entry.slot.value);
            freeText(Root, a, &s.data); // 018
            while (s.made) |slot| {
                s.made = slot.made;
                a.destroy(slot);
            }
            s.order.deinit(a);
            s.keys.deinit(a);
            s.waiting.deinit(a);
            s.core.deinit();
            s.* = undefined;
        }

        pub fn mount(s: *Self, comptime view: fn (*Self, u32) u16, arg: u32) !*Cell {
            const thunk = struct {
                fn run(ctx: *anyopaque, x: u32) u16 {
                    return view(@ptrCast(@alignCast(ctx)), x);
                }
            }.run;
            return s.core.mount(thunk, s, arg);
        }

        pub fn unmount(s: *Self, cell: *Cell) void {
            s.core.unmount(cell);
        }

        pub fn flush(s: *Self) !void {
            try s.core.flush();
            if (s.waiting.items.len != 0 and (s.unswept or s.swept_at != s.core.ran)) s.sweep();
        }

        pub fn root(s: *Self) Handle(Root) {
            return .{ .ptr = &s.data, .rec = &s.root_rec };
        }

        pub fn field(s: *Self, comptime name: []const u8) Handle(@FieldType(Root, name)) {
            return s.root().child(name);
        }

        fn handle(slot: *Slot) Handle(Item) {
            return .{ .ptr = &slot.value, .rec = &slot.rec, .gen = slot.rec.gen };
        }

        /// How many items. A view that asks is told when the shape changes.
        pub fn len(s: *Self) usize {
            s.core.track(&s.shape);
            return s.order.items.len;
        }

        /// The item at a position. A view that asks follows the position.
        pub fn at(s: *Self, i: usize) Handle(Item) {
            s.core.track(&s.shape);
            return handle(s.order.items[i].slot);
        }

        pub fn keyAt(s: *Self, i: usize) u32 {
            s.core.track(&s.shape);
            return s.order.items[i].key;
        }

        /// The item with this key. A view that asks follows the item wherever
        /// it moves, and is told when the key leaves or comes back.
        pub fn item(s: *Self, key: u32) ?Handle(Item) {
            if (s.core.active == null) {
                const slot = s.keys.get(key) orelse return null;
                return if (slot.present) handle(slot) else null;
            }
            const slot = s.keys.get(key) orelse s.watch(key) catch {
                s.core.failed = true;
                return null;
            };
            s.core.track(&slot.presence);
            return if (slot.present) handle(slot) else null;
        }

        pub fn has(s: *Self, key: u32) bool {
            const slot = s.keys.get(key) orelse return false;
            return slot.present;
        }

        fn obtain(s: *Self, key: u32) !*Slot {
            const a = s.core.a;
            // Removal and release never allocate.
            try s.waiting.ensureTotalCapacity(a, s.keys.count() + 1);
            try s.keys.ensureUnusedCapacity(a, 1);
            const slot = s.free orelse fresh: {
                const new = try a.create(Slot);
                new.* = .{ .rec = .{ .core = &s.core, .heads = &new.heads }, .key = key, .made = s.made };
                s.made = new;
                break :fresh new;
            };
            if (s.free != null) s.free = slot.free;
            slot.key = key;
            slot.free = null;
            s.keys.putAssumeCapacity(key, slot);
            return slot;
        }

        fn release(s: *Self, slot: *Slot) void {
            std.debug.assert(!slot.present and slot.presence.first == null);
            _ = s.keys.swapRemove(slot.key);
            slot.free = s.free;
            s.free = slot;
        }

        fn watch(s: *Self, key: u32) !*Slot {
            const slot = try s.obtain(key);
            s.park(slot);
            return slot;
        }

        fn park(s: *Self, slot: *Slot) void {
            s.unswept = true;
            if (slot.waiting) return;
            slot.waiting = true;
            s.waiting.appendAssumeCapacity(slot);
        }

        fn unread(slot: *const Slot) bool {
            if (slot.presence.first != null) return false;
            for (slot.heads) |head| if (head.first != null) return false;
            return true;
        }

        /// Releases absent keys that nothing reads any more.
        fn sweep(s: *Self) void {
            s.unswept = false;
            s.swept_at = s.core.ran;
            var i: usize = 0;
            while (i < s.waiting.items.len) {
                const slot = s.waiting.items[i];
                if (!slot.present and !unread(slot)) {
                    i += 1;
                    continue;
                }
                slot.waiting = false;
                _ = s.waiting.swapRemove(i);
                if (!slot.present) s.release(slot);
            }
        }

        fn reshape(s: *Self, change: Change) void {
            s.shaped += 1;
            s.last = change;
            s.core.wake(&s.shape);
        }

        fn retire(s: *Self, slot: *Slot) void {
            freeText(Item, s.core.a, &slot.value);
            slot.present = false;
            slot.rec.gen +%= 1;
            s.core.wake(&slot.presence);
            s.park(slot);
        }

        pub fn insert(s: *Self, i: usize, key: u32, value: Item) !Handle(Item) {
            std.debug.assert(s.core.active == null);
            const a = s.core.a;
            try s.order.ensureUnusedCapacity(a, 1);
            const known = s.keys.get(key);
            if (known) |slot| if (slot.present) return error.DuplicateKey;
            const slot = known orelse try s.obtain(key);
            errdefer if (known == null) s.release(slot);
            slot.value = value;
            blank(Item, &slot.value);
            errdefer freeText(Item, a, &slot.value);
            if (comptime hasText(Item)) try copyText(Item, a, &slot.value, &value);
            slot.present = true;
            s.order.insertAssumeCapacity(i, .{ .slot = slot, .key = key });
            s.core.wake(&slot.presence);
            s.reshape(.{ .insert = i });
            return handle(slot);
        }

        pub fn append(s: *Self, key: u32, value: Item) !Handle(Item) {
            return s.insert(s.order.items.len, key, value);
        }

        pub fn remove(s: *Self, i: usize) void {
            std.debug.assert(s.core.active == null);
            s.retire(s.order.orderedRemove(i).slot);
            s.reshape(.{ .remove = i });
        }

        pub fn swapRemove(s: *Self, i: usize) void {
            std.debug.assert(s.core.active == null);
            const end = i + 1 == s.order.items.len;
            s.retire(s.order.swapRemove(i).slot);
            s.reshape(if (end) .{ .remove = i } else .other);
        }

        pub fn removeKey(s: *Self, key: u32) bool {
            const slot = s.keys.get(key) orelse return false;
            if (!slot.present) return false;
            for (s.order.items, 0..) |entry, i| {
                if (entry.key == key) {
                    s.remove(i);
                    return true;
                }
            }
            unreachable;
        }

        pub fn clear(s: *Self) void {
            if (s.order.items.len == 0) return;
            for (s.order.items) |entry| s.retire(entry.slot);
            s.order.clearRetainingCapacity();
            s.reshape(.other);
        }

        /// Keeps the items the test accepts, in order.
        pub fn retain(s: *Self, ctx: anytype, comptime keep: fn (@TypeOf(ctx), Item) bool) void {
            const all = s.order.items;
            var kept: usize = 0;
            for (all) |entry| {
                if (keep(ctx, entry.slot.value)) {
                    all[kept] = entry;
                    kept += 1;
                } else s.retire(entry.slot);
            }
            if (kept == all.len) return;
            s.order.shrinkRetainingCapacity(kept);
            s.reshape(.other);
        }

        pub fn swap(s: *Self, i: usize, j: usize) void {
            if (i == j) return;
            std.mem.swap(Entry, &s.order.items[i], &s.order.items[j]);
            s.reshape(.{ .swap = .{ i, j } });
        }

        pub fn reverse(s: *Self) void {
            if (s.order.items.len < 2) return;
            std.mem.reverse(Entry, s.order.items);
            s.reshape(.other);
        }

        pub fn rotate(s: *Self, amount: usize) void {
            const n = s.order.items.len;
            if (n < 2 or amount % n == 0) return;
            std.mem.rotate(Entry, s.order.items, amount);
            s.reshape(.other);
        }

        /// Takes the same comparison a plain `std.mem.sort` over items would.
        pub fn sort(s: *Self, ctx: anytype, comptime less: fn (@TypeOf(ctx), Item, Item) bool) void {
            const by = struct {
                fn f(c: @TypeOf(ctx), x: Entry, y: Entry) bool {
                    return less(c, x.slot.value, y.slot.value);
                }
            }.f;
            // The sort is stable, so a list already in order would not move.
            if (std.sort.isSorted(Entry, s.order.items, ctx, by)) return;
            std.mem.sort(Entry, s.order.items, ctx, by);
            s.reshape(.other);
        }
    };
}

/// Stands in for a keyed each block: one row of mounted views per item. After
/// a change of shape it mounts rows for new keys, unmounts rows for keys that
/// left, and puts the rest in the new order without running them.
///
/// When exactly one insert, removal or swap happened since it last looked, it
/// applies that one change. Otherwise it walks the list and matches by key,
/// which is the walk Svelte's each block makes on every change.
pub fn Each(comptime S: type, comptime views: anytype) type {
    return struct {
        const Self = @This();
        pub const Row = struct { key: u32, cells: [views.len]*Cell };

        s: *S,
        rows: std.ArrayList(Row) = .empty,
        spare: std.ArrayList(Row) = .empty,
        by_key: std.AutoArrayHashMapUnmanaged(u32, Row) = .empty,
        seen: usize = 0,
        mounted: usize = 0,
        unmounted: usize = 0,
        placed: usize = 0,

        pub fn deinit(e: *Self) void {
            const a = e.s.core.a;
            for (e.rows.items) |row| e.drop(row);
            e.rows.deinit(a);
            e.spare.deinit(a);
            e.by_key.deinit(a);
        }

        fn drop(e: *Self, row: Row) void {
            for (row.cells) |cell| e.s.unmount(cell);
            e.unmounted += 1;
        }

        fn mountRow(e: *Self, key: u32) !Row {
            var new: Row = .{ .key = key, .cells = undefined };
            inline for (views, 0..) |view, k| new.cells[k] = try e.s.mount(view, key);
            e.by_key.putAssumeCapacity(key, new);
            e.mounted += 1;
            return new;
        }

        pub fn reconcile(e: *Self) !void {
            if (e.seen == e.s.shaped) return;
            const one = e.seen + 1 == e.s.shaped;
            e.seen = e.s.shaped;
            const a = e.s.core.a;
            const now = e.s.order.items;
            if (one) switch (e.s.last) {
                .other => {},
                .insert => |i| {
                    try e.rows.ensureUnusedCapacity(a, 1);
                    try e.by_key.ensureUnusedCapacity(a, 1);
                    e.rows.insertAssumeCapacity(i, try e.mountRow(now[i].key));
                    return;
                },
                .remove => |i| {
                    const row = e.rows.orderedRemove(i);
                    _ = e.by_key.swapRemove(row.key);
                    e.drop(row);
                    return;
                },
                .swap => |at| {
                    std.mem.swap(Row, &e.rows.items[at[0]], &e.rows.items[at[1]]);
                    e.placed += 2;
                    return;
                },
            };
            const old = e.rows.items;
            const short = @min(now.len, old.len);
            var head: usize = 0;
            while (head < short and now[head].key == old[head].key) head += 1;
            var tail: usize = 0;
            while (tail < short - head and now[now.len - 1 - tail].key == old[old.len - 1 - tail].key) tail += 1;

            e.spare.clearRetainingCapacity();
            try e.spare.ensureTotalCapacity(a, now.len);
            e.spare.appendSliceAssumeCapacity(old[0..head]);
            try e.by_key.ensureUnusedCapacity(a, now.len - tail - head);
            for (now[head .. now.len - tail]) |entry| {
                if (e.by_key.get(entry.key)) |row| {
                    e.spare.appendAssumeCapacity(row);
                    e.placed += 1;
                } else e.spare.appendAssumeCapacity(try e.mountRow(entry.key));
            }
            for (old[head .. old.len - tail]) |row| {
                if (e.s.has(row.key)) continue;
                _ = e.by_key.swapRemove(row.key);
                e.drop(row);
            }
            e.spare.appendSliceAssumeCapacity(old[old.len - tail ..]);
            std.mem.swap(std.ArrayList(Row), &e.rows, &e.spare);
        }
    };
}
