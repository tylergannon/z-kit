//! UI-thread reference counts. A live strong group holds one implicit weak.
//! Assignment borrows a handle. clone/downgrade/upgrade transfer a new reference.
const std = @import("std");

pub fn Arc(comptime T: type) type {
    return struct {
        const Self = @This();
        const Block = struct {
            allocator: std.mem.Allocator,
            strong: usize = 1,
            weak: usize = 1,
            drop: ?*const fn (*T) void,
            value: T,

            fn releaseWeak(b: *Block) void {
                b.weak -= 1;
                if (b.weak == 0) b.allocator.destroy(b);
            }
        };
        block: *Block,

        pub fn new(allocator: std.mem.Allocator, value: T) !Self {
            return newWithDrop(allocator, value, null);
        }

        pub fn newWithDrop(allocator: std.mem.Allocator, value: T, drop: ?*const fn (*T) void) !Self {
            const b = try allocator.create(Block);
            b.* = .{ .allocator = allocator, .value = value, .drop = drop };
            return .{ .block = b };
        }

        pub fn get(self: Self) *T {
            return &self.block.value;
        }

        pub fn clone(self: Self) Self {
            std.debug.assert(self.block.strong > 0);
            self.block.strong += 1;
            return self;
        }

        pub fn downgrade(self: Self) Weak(T) {
            self.block.weak += 1;
            return .{ .block = self.block };
        }

        pub fn deinit(self: Self) void {
            const b = self.block;
            b.strong -= 1;
            if (b.strong == 0) {
                if (b.drop) |drop| drop(&b.value);
                b.releaseWeak();
            }
        }
    };
}

pub fn Weak(comptime T: type) type {
    return struct {
        const Self = @This();
        block: *Arc(T).Block,

        pub fn upgrade(self: Self) ?Arc(T) {
            if (self.block.strong == 0) return null;
            self.block.strong += 1;
            return .{ .block = self.block };
        }

        pub fn clone(self: Self) Self {
            self.block.weak += 1;
            return self;
        }

        pub fn deinit(self: Self) void {
            self.block.releaseWeak();
        }
    };
}
