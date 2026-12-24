//! Key identity lives for the entire store lifetime. Positions are hints.
//! A path segment survives removal, restoration and failed refreshes.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub fn id(row: anytype, comptime key: anytype) u64 {
    const value = @field(row.*, @tagName(key));
    const raw = if (@typeInfo(@TypeOf(value)) == .@"enum") @backingInt(value) else value;
    if (@bitSizeOf(@TypeOf(raw)) > 64) @compileError("store keys must fit in 64 bits");
    return @as(@Int(.unsigned, @bitSizeOf(@TypeOf(raw))), @bitCast(raw));
}

pub const Slot = struct {
    segment: usize,
    index: ?usize = null,
};

pub const FieldKeys = struct {
    slots: std.AutoHashMapUnmanaged(u64, Slot) = .empty,
    warm: bool = false,

    pub fn deinit(self: *FieldKeys, a: Allocator) void {
        self.slots.deinit(a);
    }

    pub fn refresh(self: *FieldKeys, a: Allocator, rows: anytype, comptime key: anytype) !void {
        // Do not clear or reassign a single slot until growth succeeds.
        var added: u32 = 0;
        for (rows) |*item| {
            if (!self.slots.contains(id(item, key))) added += 1;
        }
        try self.slots.ensureUnusedCapacity(a, added);
        var iter = self.slots.valueIterator();
        while (iter.next()) |slot| slot.index = null;
        self.warm = false;
        for (rows, 0..) |*item, i| {
            const slot = self.slots.getOrPutAssumeCapacity(id(item, key));
            if (!slot.found_existing) slot.value_ptr.* = .{ .segment = self.slots.count() - 1 };
            if (slot.value_ptr.index != null) return error.DuplicateKey;
            slot.value_ptr.index = i;
        }
        self.warm = true;
    }

    pub fn resolve(self: *FieldKeys, a: Allocator, rows: anytype, comptime key: anytype, wanted: u64) !Slot {
        if (self.warm) {
            if (self.slots.get(wanted)) |slot| {
                if (slot.index) |i| {
                    if (i < rows.len and id(&rows[i], key) == wanted) return slot;
                } else {
                    for (rows) |*row| {
                        if (id(row, key) == wanted) break;
                    } else return slot;
                }
            }
        }
        try self.refresh(a, rows, key);
        const slot = try self.slots.getOrPut(a, wanted);
        if (!slot.found_existing) slot.value_ptr.* = .{ .segment = self.slots.count() - 1 };
        return slot.value_ptr.*;
    }
};
