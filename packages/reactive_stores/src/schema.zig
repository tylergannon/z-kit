//! The shared derive boundary. Declaration order determines path segments,
//! including the slots occupied by skipped fields.
const std = @import("std");
const vec = @import("vec.zig");

pub fn validate(comptime T: type) void {
    if (@typeInfo(T) != .@"struct" or !@hasDecl(T, "store_options")) return;
    inline for (std.meta.fieldNames(@TypeOf(T.store_options))) |name| {
        if (!@hasField(T, name)) @compileError("unknown store field " ++ name);
        const policy = @field(T.store_options, name);
        const fields = std.meta.fieldNames(@TypeOf(policy));
        if (fields.len != 1) @compileError("expected a single store option for " ++ name);
        const mode = fields[0];
        const V = @FieldType(T, name);
        if (std.mem.eql(u8, mode, "key")) {
            _ = Key(V, policy.key);
        } else if (std.mem.eql(u8, mode, "skip")) {
            if (policy.skip != true) @compileError("expected .skip = true");
        } else if (std.mem.eql(u8, mode, "patch")) {
            _ = @as(*const fn (*V, V) void, policy.patch);
        } else @compileError("unknown store option " ++ mode);
    }
}

pub fn Key(comptime Collection: type, comptime key: anytype) type {
    if (@TypeOf(key) == @TypeOf(null)) @compileError("atKey requires a .key option on the collection");
    const K = @FieldType(vec.Element(Collection), @tagName(key));
    switch (@typeInfo(K)) {
        .int, .@"enum" => return K,
        else => @compileError("expected an integer or enum key field"),
    }
}

pub fn Field(comptime T: type, comptime id: std.meta.FieldEnum(T)) type {
    comptime validate(T);
    return struct {
        pub const name = @tagName(id);
        pub const Value = @FieldType(T, name);
        pub const ordinal: usize = @backingInt(id);
        const options = if (@hasDecl(T, "store_options") and @hasField(@TypeOf(T.store_options), name))
            @field(T.store_options, name)
        else
            .{};
        pub const skip = @hasField(@TypeOf(options), "skip");
        pub const key = if (@hasField(@TypeOf(options), "key")) options.key else null;
        pub const custom = if (@hasField(@TypeOf(options), "patch")) options.patch else null;
    };
}
