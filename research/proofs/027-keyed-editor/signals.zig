//! The synchronous sources read by this component. Every source has one
//! observing effect. A template reads its item and that item's title.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Id = struct {
    index: usize,
    generation: u64,
};

pub const Task = struct { id: u32, title: Id };
const Value = union(enum) {
    tasks: []const Task,
    item: Task,
    title: []const u8,

    fn free(v: Value, a: Allocator) void {
        switch (v) {
            .tasks => |items| a.free(items),
            .title => |text| a.free(text),
            .item => {},
        }
    }
};

const Slot = struct {
    generation: u64 = 1,
    value: ?Value = null,
    reader: ?*Effect = null,
    next_free: ?usize = null,
};

pub const Effect = struct {
    dirty: bool = true,
    runs: usize = 0,
    deps: [2]Id = undefined,
    len: usize = 0,

    pub fn disconnect(e: *Effect, s: *SignalStore) void {
        for (e.deps[0..e.len]) |id| {
            if (s.slot(id)) |source| {
                std.debug.assert(source.reader == e);
                source.reader = null;
            }
        }
        e.len = 0;
    }

    pub fn begin(e: *Effect, s: *SignalStore) void {
        e.disconnect(s);
        e.runs += 1;
        e.dirty = false;
    }
};

pub const SignalStore = struct {
    a: Allocator,
    slots: std.ArrayList(Slot) = .empty,
    free_head: ?usize = null,
    live: usize = 0,

    pub fn deinit(s: *SignalStore) void {
        for (s.slots.items) |entry| if (entry.value) |v| v.free(s.a);
        s.slots.deinit(s.a);
    }

    pub fn slot(s: *SignalStore, id: Id) ?*Slot {
        if (id.index >= s.slots.items.len) return null;
        const entry = &s.slots.items[id.index];
        return if (id.generation == entry.generation and entry.value != null) entry else null;
    }

    pub fn source(s: *SignalStore, value: Value) !Id {
        const index = s.free_head orelse s.slots.items.len;
        if (s.free_head == null) try s.slots.append(s.a, .{});
        const entry = &s.slots.items[index];
        s.free_head = entry.next_free;
        entry.value = value;
        s.live += 1;
        return .{ .index = index, .generation = entry.generation };
    }

    pub fn task(s: *SignalStore, key: u32, text: []const u8) !Task {
        const bytes = try s.a.dupe(u8, text);
        errdefer s.a.free(bytes);
        return .{ .id = key, .title = try s.source(.{ .title = bytes }) };
    }

    pub fn release(s: *SignalStore, id: Id) void {
        const entry = s.slot(id).?;
        entry.value.?.free(s.a);
        entry.* = .{ .generation = entry.generation + 1, .next_free = s.free_head };
        s.free_head = id.index;
        s.live -= 1;
    }

    pub fn get(s: *SignalStore, id: Id, effect: ?*Effect) Value {
        const entry = s.slot(id).?;
        if (effect) |reader| {
            if (entry.reader == null) {
                reader.deps[reader.len] = id;
                reader.len += 1;
                entry.reader = reader;
            }
            std.debug.assert(entry.reader == reader);
        }
        return entry.value.?;
    }

    // An assignment takes ownership of its new slice. The collection and
    // item sources hold references to title slots, never borrowed title bytes.
    fn set(s: *SignalStore, id: Id, value: Value) void {
        const entry = s.slot(id).?;
        entry.value.?.free(s.a);
        entry.value = value;
        if (entry.reader) |reader| reader.dirty = true;
    }

    pub fn setTitle(s: *SignalStore, id: Id, text: []const u8) !void {
        const entry = s.slot(id) orelse return error.StaleTask;
        if (std.mem.eql(u8, entry.value.?.title, text)) return;
        s.set(id, .{ .title = try s.a.dupe(u8, text) });
    }

    pub fn setItem(s: *SignalStore, id: Id, item: Task) void {
        if (!std.meta.eql(s.get(id, null).item, item)) s.set(id, .{ .item = item });
    }

    pub fn setTasks(s: *SignalStore, id: Id, owned: []const Task) void {
        s.set(id, .{ .tasks = owned });
    }
};
