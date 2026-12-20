//! The host holds old field values until the entire event can commit.
//! Buffers are immutable and owned separately by each nonempty live field.
const std = @import("std");
const Allocator = std.mem.Allocator;
pub const Flags = struct { urgent: bool = false };
pub const Task = struct {
    done: bool = false,
    points: u32 = 0,
    flags: Flags = .{},
    backup: Flags = .{},
    title: []const u8 = "",
    note: []const u8 = "",

    pub fn deinit(self: *Task, a: Allocator) void {
        a.free(self.title);
        a.free(self.note);
        self.* = .{};
    }
};

pub const Field = enum { done, points, flags_urgent, backup_urgent, title, note };
pub const Key = struct { slot: usize, field: Field };
pub const Observer = struct {
    user: *anyopaque,
    onRead: *const fn (*anyopaque, Key) void,
    onChange: *const fn (*anyopaque, Key) void,
};

fn Saved(comptime T: type) type {
    return struct { dest: *T, original: T };
}

const Change = struct {
    saved: union(enum) { text: Saved([]const u8), flag: Saved(bool), points: Saved(u32) },
    replacement: ?[]const u8 = null,

    fn changed(self: Change) bool {
        return switch (self.saved) {
            .text => self.replacement != null,
            inline else => |s| s.dest.* != s.original,
        };
    }
};

pub const Context = struct {
    rows: []Task,
    allocator: Allocator,
    observer: ?Observer = null,
    changes: std.AutoArrayHashMapUnmanaged(Key, Change) = .empty,
    failed: bool = false,

    pub fn read(self: *Context, slot: usize, field: Field) void {
        if (self.observer) |o| o.onRead(o.user, .{ .slot = slot, .field = field });
    }

    // The author writes plain assignments. A failed journal allocation
    // poisons the event. No subsequent write may reach the pool.
    pub fn assign(self: *Context, slot: usize, field: Field, dest: anytype, value: @TypeOf(dest.*)) void {
        if (self.failed) return;
        const T = @TypeOf(value);
        const equal = if (T == []const u8) std.mem.eql(u8, dest.*, value) else dest.* == value;
        if (equal) return;
        const entry = self.changes.getOrPut(self.allocator, .{ .slot = slot, .field = field }) catch {
            self.failed = true;
            return;
        };
        if (!entry.found_existing) {
            const old = Saved(T){ .dest = dest, .original = dest.* };
            entry.value_ptr.* = .{ .saved = switch (T) {
                []const u8 => .{ .text = old },
                bool => .{ .flag = old },
                u32 => .{ .points = old },
                else => @compileError("unsupported leaf"),
            } };
        }
        // Borrow until commit. A handler can still use any previous slice.
        dest.* = value;
    }

    pub fn commit(self: *Context) Allocator.Error!void {
        const a = self.allocator;
        defer self.changes.deinit(a);
        const entries = self.changes.values();
        errdefer for (entries) |change| {
            switch (change.saved) {
                inline else => |saved| saved.dest.* = saved.original,
            }
            if (change.replacement) |copy| a.free(copy);
        };
        if (self.failed) return error.OutOfMemory;

        // Copy every final value before freeing any source, including the
        // case where one field borrows a sub-slice of another field.
        for (entries) |*change| {
            if (change.saved != .text) continue;
            const text = change.saved.text;
            if (!std.mem.eql(u8, text.original, text.dest.*))
                change.replacement = try a.dupe(u8, text.dest.*);
        }
        for (entries) |change| {
            if (change.saved != .text) continue;
            const text = change.saved.text;
            text.dest.* = change.replacement orelse text.original;
            if (change.replacement != null) a.free(text.original);
        }
        if (self.observer) |o| {
            for (self.changes.keys(), entries) |key, change| if (change.changed()) {
                o.onChange(o.user, key);
            };
        }
    }
};
