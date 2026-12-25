//! Generational arena and ownership tree. Only payloads have stable addresses.
//! Remove a slot and unlink it before calling a destructor, which can reenter.
const std = @import("std");
const Sender = @import("channel.zig").Sender;
const Runtime = @import("runtime.zig").Runtime;
const Allocator = std.mem.Allocator;

const Key = struct { index: usize, generation: u64 };
pub const List = struct { first: ?Key = null, last: ?Key = null };
const Slot = struct {
    generation: u64 = 1,
    value: ?*anyopaque = null,
    destroy: *const fn (Allocator, *anyopaque) void = undefined,
    group: ?*List = null,
    prev: ?Key = null,
    next: ?Key = null,
    free_next: ?usize = null,
};

pub const Arena = struct {
    slots: std.ArrayList(Slot) = .empty,
    free: ?usize = null,
    roots: List = .{},

    fn insert(self: *Arena, a: Allocator, group: *List, value: *anyopaque, destroy: *const fn (Allocator, *anyopaque) void) !Key {
        const index = if (self.free) |i| blk: {
            self.free = self.slots.items[i].free_next;
            break :blk i;
        } else blk: {
            try self.slots.append(a, .{});
            break :blk self.slots.items.len - 1;
        };
        const slot = &self.slots.items[index];
        const key = Key{ .index = index, .generation = slot.generation };
        slot.* = .{ .generation = key.generation, .value = value, .destroy = destroy, .group = group, .prev = group.last };
        if (group.last) |last| self.slots.items[last.index].next = key else group.first = key;
        group.last = key;
        return key;
    }

    fn lookup(self: *Arena, key: Key) ?*anyopaque {
        const slot = self.slots.items[key.index];
        return if (slot.generation == key.generation) slot.value else null;
    }

    fn unlink(self: *Arena, key: Key) void {
        const s = &self.slots.items[key.index];
        const group = s.group orelse return;
        if (s.prev) |prev| self.slots.items[prev.index].next = s.next else group.first = s.next;
        if (s.next) |next| self.slots.items[next.index].prev = s.prev else group.last = s.prev;
        s.group = null;
    }

    fn remove(self: *Arena, a: Allocator, key: Key) void {
        const value = self.lookup(key) orelse return;
        self.unlink(key);
        const s = &self.slots.items[key.index];
        const destroy = s.destroy;
        s.value = null;
        if (s.generation != std.math.maxInt(u64)) {
            s.generation += 1;
            s.free_next = self.free;
            self.free = key.index;
        }
        destroy(a, value);
    }

    pub fn deinit(self: *Arena, rt: *Runtime) void {
        while (self.roots.first) |key| (Owner{ .rt = rt, .key = key }).deinit();
        self.slots.deinit(rt.allocator);
    }
};

pub fn ArenaItem(comptime T: type) type {
    return struct {
        const Self = @This();
        key: Key,
        rt: *Runtime,

        pub fn new(owner: Owner, value: T) !Self {
            return newWithDrop(owner, value, null);
        }

        pub fn newWithDrop(owner: Owner, value: T, comptime drop: ?*const fn (*T) void) !Self {
            const data = try owner.active();
            return init(owner.rt, &data.nodes, value, drop);
        }

        fn init(rt: *Runtime, group: *List, value: T, comptime drop: ?*const fn (*T) void) !Self {
            const a = rt.allocator;
            const ptr = try a.create(T);
            errdefer a.destroy(ptr);
            ptr.* = value;
            const key = try rt.arena.insert(a, group, @ptrCast(ptr), struct {
                fn destroy(allocator: Allocator, raw: *anyopaque) void {
                    const item: *T = @ptrCast(@alignCast(raw));
                    if (drop) |f| f(item);
                    allocator.destroy(item);
                }
            }.destroy);
            return .{ .rt = rt, .key = key };
        }

        pub fn get(self: Self) ?*T {
            return @ptrCast(@alignCast(self.rt.arena.lookup(self.key)));
        }

        pub fn dispose(self: Self) void {
            self.rt.arena.remove(self.rt.allocator, self.key);
        }
    };
}

// A monomorphized token distinguishes even unrelated types with equal layout.
fn typeId(comptime T: type) *const u8 {
    return &struct {
        const Type = T;
        var id: u8 = 0;
    }.id;
}

const Context = struct {
    id: *const u8,
    ptr: *anyopaque,
    destroy: *const fn (Allocator, *anyopaque) void,
};

const Data = struct {
    contexts: std.ArrayList(Context) = .empty,
    paused: bool = false,
    delayed_start: ?Sender = null,
    parent: ?Owner,
    children: List = .{},
    cleanups: List = .{},
    nodes: List = .{},
    cleaning: bool = false,
    closing: bool = false,
};

/// Each deferred effect has a dedicated scope. Keep an unstarted effect's
/// first wake there until it can run or the scope is destroyed.
pub fn delayStart(scope: Owner, sender: Sender) void {
    const data = scope.dataPtr() orelse return;
    if (data.delayed_start == null) data.delayed_start = sender.clone();
}

pub const Owner = struct {
    rt: *Runtime,
    key: Key,

    pub fn current(rt: *Runtime) ?Owner {
        return rt.current_owner;
    }

    pub const unpause = @"resume";

    pub fn new(rt: *Runtime) !Owner {
        return create(rt, &rt.arena.roots, null);
    }

    fn create(rt: *Runtime, group: *List, parent: ?Owner) !Owner {
        const item = try ArenaItem(Data).init(rt, group, .{ .parent = parent, .paused = if (parent) |p| p.paused() else false }, null);
        rt.stats.owners += 1;
        return .{ .rt = rt, .key = item.key };
    }

    fn dataPtr(self: Owner) ?*Data {
        return @ptrCast(@alignCast(self.rt.arena.lookup(self.key)));
    }

    fn active(self: Owner) !*Data {
        const data = self.dataPtr() orelse return error.Disposed;
        if (data.closing or data.cleaning) return error.Disposed;
        return data;
    }

    pub fn isDisposed(self: Owner) bool {
        const data = self.dataPtr() orelse return true;
        return data.closing;
    }

    /// False during cleanup as well as after disposal. A paused owner is
    /// still active and can accept resources and worker completions.
    pub fn isActive(self: Owner) bool {
        _ = self.active() catch return false;
        return true;
    }

    pub fn child(self: Owner) !Owner {
        const data = try self.active();
        return create(self.rt, &data.children, self);
    }

    pub fn provideContext(self: Owner, value: anytype) !void {
        const T = @TypeOf(value);
        const data = try self.active();
        for (data.contexts.items) |entry| {
            if (entry.id == typeId(T)) {
                const ptr: *T = @ptrCast(@alignCast(entry.ptr));
                ptr.* = value;
                return;
            }
        }
        const a = self.rt.allocator;
        const ptr = try a.create(T);
        errdefer a.destroy(ptr);
        ptr.* = value;
        try data.contexts.append(a, .{
            .id = typeId(T),
            .ptr = @ptrCast(ptr),
            .destroy = struct {
                fn destroy(allocator: Allocator, raw: *anyopaque) void {
                    const typed: *T = @ptrCast(@alignCast(raw));
                    allocator.destroy(typed);
                }
            }.destroy,
        });
    }

    pub fn useContext(self: Owner, comptime T: type) ?T {
        var cursor: ?Owner = self;
        while (cursor) |owner| {
            const data = owner.dataPtr() orelse return null;
            for (data.contexts.items) |entry| {
                if (entry.id == typeId(T)) {
                    const ptr: *T = @ptrCast(@alignCast(entry.ptr));
                    return ptr.*;
                }
            }
            cursor = data.parent;
        }
        return null;
    }

    pub fn paused(self: Owner) bool {
        return if (self.dataPtr()) |data| data.paused else true;
    }

    fn setPaused(self: Owner, value: bool) void {
        const data = self.dataPtr() orelse return;
        data.paused = value;
        if (!value) {
            if (data.delayed_start) |sender| {
                data.delayed_start = null;
                sender.notify();
                sender.deinit();
            }
        }
        var cursor = data.children.first;
        while (cursor) |key| {
            (Owner{ .rt = self.rt, .key = key }).setPaused(value);
            cursor = self.rt.arena.slots.items[key.index].next;
        }
    }

    pub fn pause(self: Owner) void {
        self.setPaused(true);
    }

    pub fn @"resume"(self: Owner) void {
        self.setPaused(false);
    }

    pub fn with(self: Owner, context: anytype, comptime f: anytype) @typeInfo(@TypeOf(f)).@"fn".return_type.? {
        const prev = self.rt.current_owner;
        self.rt.current_owner = self;
        defer self.rt.current_owner = prev;
        return f(context);
    }

    pub fn withCleanup(self: Owner, context: anytype, comptime f: anytype) @typeInfo(@TypeOf(f)).@"fn".return_type.? {
        self.cleanup();
        return self.with(context, f);
    }

    pub fn onCleanup(self: Owner, context: anytype, comptime f: fn (@TypeOf(context)) void) !void {
        const data = try self.active();
        _ = try ArenaItem(@TypeOf(context)).init(self.rt, &data.cleanups, context, struct {
            fn run(item: *@TypeOf(context)) void {
                f(item.*);
            }
        }.run);
    }

    pub fn cleanup(self: Owner) void {
        const data = self.dataPtr() orelse return;
        if (data.cleaning) return;
        data.cleaning = true;
        const rt = self.rt;
        const prev = rt.observer;
        rt.observer = null;
        defer rt.observer = prev;
        while (data.children.first) |key| (Owner{ .rt = rt, .key = key }).deinit();
        while (data.cleanups.first) |key| rt.arena.remove(rt.allocator, key);
        while (data.nodes.first) |key| rt.arena.remove(rt.allocator, key);
        data.cleaning = false;
        if (data.closing) {
            if (data.delayed_start) |sender| sender.deinit();
            for (data.contexts.items) |entry| entry.destroy(rt.allocator, entry.ptr);
            data.contexts.deinit(rt.allocator);
            rt.stats.owners -= 1;
            rt.arena.remove(rt.allocator, self.key);
        }
    }

    pub fn deinit(self: Owner) void {
        const data = self.dataPtr() orelse return;
        if (data.closing) return;
        data.closing = true;
        self.rt.arena.unlink(self.key);
        self.cleanup();
    }
};
