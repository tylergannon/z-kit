//! Positional subscriptions for a single-threaded value model.
//! A read observes its location and replacements above it. A write notifies
//! its location and aggregates above it. Siblings share no matching key.
const std = @import("std");
const d = @import("domain");
const Allocator = std.mem.Allocator;
const Key = struct { slot: usize, field: usize, children: bool = false };
const Edge = struct {
    key: Key,
    reader: *Cell,
    prev: ?*Edge = null,
    next: ?*Edge = null,
    in_cell: ?*Edge,
};

pub const View = *const fn (*Store, usize) u16;
pub const Cell = struct {
    view: View,
    index: usize,
    value: ?u16 = null,
    edges: ?*Edge = null,
    spare: ?*Edge = null,
    queued: bool = false,
    prev: ?*Cell = null,
    next: ?*Cell = null,
    runs: usize = 0,
    changes: usize = 0,
};
pub const Stats = struct {
    reads: usize = 0,
    writes: usize = 0,
    lookups: usize = 0,
    edges: usize = 0,
    calls: usize = 0,
    patches: usize = 0,
};

pub const Store = struct {
    a: Allocator,
    data: d.Model,
    signals: std.AutoHashMapUnmanaged(Key, *Edge) = .empty,
    active: ?*Cell = null,
    first: ?*Cell = null,
    failed: bool = false,
    stats: Stats = .{},
    living: usize = 0,

    pub fn init(a: Allocator, n: usize) !Store {
        const tasks = try a.alloc(d.Task, n);
        @memset(tasks, .{});
        return .{ .a = a, .data = .{ .tasks = tasks } };
    }

    pub fn deinit(s: *Store) void {
        std.debug.assert(s.living == 0 and s.first == null and s.signals.count() == 0);
        s.signals.deinit(s.a);
        s.a.free(s.data.tasks);
        s.* = undefined;
    }

    // No edge stores a row address. Positions must still exist on next read.
    pub fn grow(s: *Store, n: usize) !void {
        std.debug.assert(s.active == null and n >= s.data.tasks.len);
        const old = s.data.tasks;
        const tasks = try s.a.alloc(d.Task, n);
        @memcpy(tasks[0..old.len], old);
        @memset(tasks[old.len..], .{});
        s.data.tasks = tasks;
        s.a.free(old);
    }

    pub fn mount(s: *Store, view: View, i: usize) !*Cell {
        const cell = try s.a.create(Cell);
        cell.* = .{ .view = view, .index = i };
        s.living += 1;
        s.schedule(cell);
        return cell;
    }

    pub fn unmount(s: *Store, cell: *Cell) void {
        std.debug.assert(s.active == null);
        if (cell.queued) s.unlink(cell);
        s.detach(cell);
        while (cell.spare) |e| {
            cell.spare = e.in_cell;
            s.a.destroy(e);
        }
        s.living -= 1;
        s.a.destroy(cell);
    }

    fn schedule(s: *Store, cell: *Cell) void {
        if (cell.queued) return;
        cell.queued = true;
        cell.next = s.first;
        if (s.first) |f| f.prev = cell;
        s.first = cell;
    }
    fn unlink(s: *Store, cell: *Cell) void {
        if (cell.prev) |p| p.next = cell.next else s.first = cell.next;
        if (cell.next) |n| n.prev = cell.prev;
        cell.prev = null;
        cell.next = null;
        cell.queued = false;
    }

    fn detach(s: *Store, c: *Cell) void {
        while (c.edges) |e| {
            if (e.prev) |p| p.next = e.next else if (e.next) |n|
                s.signals.getPtr(e.key).?.* = n
            else {
                const removed = s.signals.remove(e.key);
                std.debug.assert(removed);
            }
            if (e.next) |n| n.prev = e.prev;
            c.edges = e.in_cell;
            e.in_cell = c.spare;
            c.spare = e;
        }
    }

    fn track(s: *Store, k: Key) void {
        const c = s.active orelse return;
        if (s.failed) return;
        s.attach(k, c) catch {
            s.failed = true;
        };
    }
    fn attach(s: *Store, k: Key, c: *Cell) !void {
        const head = s.signals.get(k);
        // No nested evaluation. This cell is at the head if already linked.
        if (head != null and head.?.reader == c) return;
        const e = c.spare orelse try s.a.create(Edge);
        if (c.spare != null) c.spare = e.in_cell;
        errdefer s.a.destroy(e);
        try s.signals.put(s.a, k, e);
        e.* = .{ .key = k, .reader = c, .next = head, .in_cell = c.edges };
        if (head) |h| h.prev = e;
        c.edges = e;
    }
    fn notify(s: *Store, k: Key) void {
        s.stats.lookups += 1;
        var edge = s.signals.get(k);
        while (edge) |e| : (edge = e.next) {
            s.stats.edges += 1;
            s.schedule(e.reader);
        }
    }

    // One retryable cell at a time. Earlier cells may have published if
    // memory runs out. A failed cell stays queued even with no subscriptions.
    pub fn flush(s: *Store) !void {
        while (s.first) |cell| {
            s.detach(cell);
            s.active = cell;
            s.failed = false;
            const value = cell.view(s, cell.index);
            s.active = null;
            if (s.failed) return error.OutOfMemory;
            s.unlink(cell);
            cell.runs += 1;
            s.stats.calls += 1;
            if (cell.value != value) {
                cell.value = value;
                cell.changes += 1;
                s.stats.patches += 1;
            }
        }
    }

    pub const TaskProxy = Ref(d.Task, &.{0});
    pub fn row(s: *Store, i: usize) TaskProxy {
        return .{ .store = s, .slot = i, .ptr = &s.data.tasks[i] };
    }
    pub fn root(s: *Store) Ref(d.Model, &.{0}) {
        return .{ .store = s, .slot = std.math.maxInt(usize), .ptr = &s.data };
    }
};

// A field number is the preorder position of a node in the type tree.
// The compiler specializes the entire path. No path hashing or reflection
// is performed at runtime.
fn span(comptime T: type) usize {
    var count: usize = 1;
    if (@typeInfo(T) == .@"struct") {
        inline for (@typeInfo(T).@"struct".field_types) |F| count += span(F);
    }
    return count;
}
fn childId(comptime T: type, comptime parent: usize, comptime name: []const u8) usize {
    const fields = @typeInfo(T).@"struct";
    var id = parent + 1;
    inline for (fields.field_names, fields.field_types) |n, F| {
        if (std.mem.eql(u8, n, name)) return id;
        id += span(F);
    }
    @compileError("unknown field " ++ name);
}

fn checkValue(comptime T: type) void {
    switch (@typeInfo(T)) {
        .bool, .int, .@"enum" => {},
        .optional => |o| checkValue(o.child),
        .@"struct" => |r| for (r.field_types) |F| checkValue(F),
        else => @compileError("reactive storage must contain only independent values"),
    }
}
fn Ref(comptime T: type, comptime path: []const usize) type {
    return struct {
        store: *Store,
        slot: usize,
        ptr: *T,
        const Self = @This();
        const id = path[path.len - 1];

        pub fn child(r: Self, comptime name: []const u8) Ref(@FieldType(T, name), path ++ .{childId(T, id, name)}) {
            return .{ .store = r.store, .slot = r.slot, .ptr = &@field(r.ptr, name) };
        }
        pub fn get(r: Self) T {
            comptime checkValue(T);
            if (r.store.active != null) {
                r.store.stats.reads += 1;
                inline for (path) |f| r.store.track(.{ .slot = r.slot, .field = f });
                if (@typeInfo(T) == .@"struct") r.store.track(.{ .slot = r.slot, .field = id, .children = true });
            }
            return r.ptr.*;
        }
        pub fn set(r: Self, value: T) void {
            comptime checkValue(T);
            std.debug.assert(r.store.active == null);
            r.store.stats.writes += 1;
            if (std.meta.eql(r.ptr.*, value)) return;
            r.ptr.* = value;
            inline for (path[0 .. path.len - 1]) |f| r.store.notify(.{ .slot = r.slot, .field = f, .children = true });
            r.store.notify(.{ .slot = r.slot, .field = id });
        }
    };
}
