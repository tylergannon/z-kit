//! A bounded, copyable sequence for by-value store models.
const std = @import("std");

pub fn Vec(comptime T: type, comptime capacity: usize) type {
    return struct {
        const Self = @This();
        pub const Element = T;
        pub const store_vec = true;
        buffer: [capacity]T = undefined,
        len: usize = 0,

        pub fn slice(self: *const Self) []const T {
            return self.buffer[0..self.len];
        }

        pub fn items(self: *Self) []T {
            return self.buffer[0..self.len];
        }

        pub fn append(self: *Self, value: T) !void {
            try self.insert(self.len, value);
        }

        pub fn insert(self: *Self, i: usize, value: T) !void {
            if (i > self.len) return error.Absent;
            if (self.len == capacity) return error.NoSpaceLeft;
            std.mem.copyBackwards(T, self.buffer[i + 1 .. self.len + 1], self.buffer[i..self.len]);
            self.buffer[i] = value;
            self.len += 1;
        }

        pub fn orderedRemove(self: *Self, i: usize) !T {
            if (i >= self.len) return error.Absent;
            const old = self.items()[i];
            self.len -= 1;
            std.mem.copyForwards(T, self.buffer[i..self.len], self.buffer[i + 1 .. self.len + 1]);
            return old;
        }
    };
}

pub fn isVec(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "store_vec");
}

pub fn Element(comptime T: type) type {
    if (comptime isVec(T)) return T.Element;
    return @typeInfo(T).array.child;
}

pub fn items(value: anytype) []Element(@TypeOf(value.*)) {
    if (comptime isVec(@TypeOf(value.*))) return value.items();
    return value[0..];
}
