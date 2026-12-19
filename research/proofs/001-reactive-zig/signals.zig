//! Proof only. One host-owned slot for a text binding over a fixed value tree.
const std = @import("std");

fn checkShape(comptime T: type) void {
    switch (@typeInfo(T)) {
        .bool, .int => {},
        .array => |array| checkShape(array.child),
        .@"struct" => |record| {
            if (record.layout == .@"packed") @compileError("packed fields have no unique byte offset");
            inline for (record.field_types) |Field| checkShape(Field);
        },
        else => @compileError("only structs and fixed arrays of bool and integer leaves are supported"),
    }
}

pub fn SignalStore(comptime Model: type) type {
    comptime checkShape(Model);
    return struct {
        const Self = @This();
        const Dependencies = std.StaticBitSet(@sizeOf(Model));
        pub const EffectScope = struct { generation: u64 };

        value: Model = .{},
        generation: u64 = 0,
        mounted: bool = false,
        dirty: bool = false,
        tracking: bool = false,
        dependencies: Dependencies = .empty,
        previous: ?[]const u8 = null,
        evaluations: usize = 0,

        // Only scalar leaves have a signal. An offset survives copying the model
        // into the host and avoids allocating a graph node for every field.
        fn offset(self: *Self, field: anytype) usize {
            switch (@typeInfo(@TypeOf(field.*))) {
                .bool, .int => {},
                else => @compileError("bindings require a scalar leaf"),
            }
            return @intFromPtr(field) - @intFromPtr(&self.value);
        }

        pub fn read(self: *Self, field: anytype) @TypeOf(field.*) {
            if (self.tracking) self.dependencies.set(self.offset(field));
            return field.*;
        }

        pub fn write(self: *Self, field: anytype, next: @TypeOf(field.*)) void {
            std.debug.assert(!self.tracking);
            if (field.* == next) return;
            field.* = next;
            if (self.dependencies.isSet(self.offset(field))) self.dirty = true;
        }

        pub fn mount(self: *Self) EffectScope {
            std.debug.assert(!self.mounted);
            self.generation += 1;
            self.mounted = true;
            self.dirty = true;
            return .{ .generation = self.generation };
        }

        pub fn dispose(self: *Self, scope: EffectScope) void {
            if (scope.generation != self.generation) return;
            self.mounted = false;
            self.dirty = false;
            self.dependencies = .empty;
            self.previous = null;
        }

        // A flush returns the single text patch, if any. The example only
        // returns string literals, so retaining the previous slice is safe.
        pub fn flush(self: *Self, scope: EffectScope, comptime binding: fn (*Self) []const u8) ?[]const u8 {
            if (!self.mounted or scope.generation != self.generation or !self.dirty) return null;
            self.dirty = false;
            self.dependencies = .empty;
            self.tracking = true;
            const text = binding(self);
            self.tracking = false;
            self.evaluations += 1;
            if (self.previous) |old| {
                if (std.mem.eql(u8, old, text)) return null;
            }
            self.previous = text;
            return text;
        }
    };
}
