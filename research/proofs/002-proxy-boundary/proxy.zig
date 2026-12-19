//! Research only. One slot per host, with a distinct host ID for its lifetime.
const std = @import("std");

pub fn Proxy(comptime T: type) type {
    return struct {
        const Self = @This();

        host_id: u64,
        generation: u64,

        pub fn read(self: Self, host: *const Store(T)) !T {
            if (self.host_id != host.id or self.generation != host.generation) return error.Stale;
            return host.value;
        }

        // A generated field write can use this path without exposing a T pointer.
        pub fn set(self: Self, host: *Store(T), comptime field: []const u8, next: @FieldType(T, field)) !void {
            var draft = try self.read(host);
            @field(draft, field) = next;
            host.commit(draft);
        }

        // Separate experiment: only synchronous, trusted, non-retaining helpers.
        pub fn edit(self: Self, host: *Store(T), comptime helper: fn (*T) anyerror!void) !void {
            var draft = try self.read(host);
            try helper(&draft);
            host.commit(draft);
        }
    };
}

pub fn Store(comptime T: type) type {
    // Copying the record isolates the draft only for self-contained data.
    inline for (@typeInfo(T).@"struct".field_types) |Field| {
        switch (@typeInfo(Field)) {
            .bool, .int => {},
            else => @compileError("this proof accepts only scalar task fields"),
        }
    }

    return struct {
        const Self = @This();

        id: u64,
        generation: u64 = 1,
        revision: u64 = 0,
        value: T,

        pub fn proxy(self: *const Self) Proxy(T) {
            return .{ .host_id = self.id, .generation = self.generation };
        }

        fn commit(self: *Self, next: T) void {
            if (std.meta.eql(self.value, next)) return;
            self.value = next;
            self.revision += 1;
        }

        pub fn replace(self: *Self, next: T) void {
            self.generation += 1;
            self.value = next;
            self.revision += 1;
        }
    };
}
