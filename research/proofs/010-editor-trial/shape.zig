//! Exact value snapshots for an acyclic data subset. No hash equality, no
//! retained pointers into application storage. Optional and union payloads
//! are one invalidation unit. Nested structs split into independent leaves.
const std = @import("std");
const Allocator = std.mem.Allocator;
pub const Mask = u128;

pub const Stats = struct {
    leaves: usize = 0,
    compared_bytes: usize = 0, // equal-length text bytes submitted to eql
    copied_bytes: usize = 0,
};

fn width(comptime T: type) usize {
    if (@typeInfo(T) != .@"struct") return 1;
    var n: usize = 0;
    inline for (@typeInfo(T).@"struct".field_types) |F| n += width(F);
    return n;
}

fn region(comptime T: type, comptime offset: usize) Mask {
    const bits = width(T);
    if (bits + offset > @bitSizeOf(Mask)) @compileError("probe supports 128 leaves");
    return if (bits == 0) 0 else (std.math.maxInt(Mask) >> (128 - bits)) << offset;
}

// A binding passed the whole struct observes every descendant. Optional
// payloads, methods, array subscripts and unknown paths widen conservatively.
fn mask(comptime T: type, comptime path: []const u8, comptime offset: usize) Mask {
    if (path.len == 0 or @typeInfo(T) != .@"struct") return region(T, offset);
    const end = std.mem.findScalar(u8, path, '.') orelse path.len;
    var next = offset;
    const info = @typeInfo(T).@"struct";
    inline for (info.field_names, info.field_types) |name, F| {
        if (std.mem.eql(u8, path[0..end], name)) {
            return mask(F, if (end == path.len) "" else path[end + 1 ..], next);
        }
        next += width(F);
    }
    return region(T, offset);
}

pub fn Observer(comptime Row: type, comptime Context: type) type {
    return struct {
        const Self = @This();
        bits: Mask = 0,
        wide: bool = false,

        pub fn begin(_: *Self) void {}

        pub fn all(self: *Self) void {
            self.bits = std.math.maxInt(Mask);
            self.wide = true;
        }

        pub fn touch(self: *Self, comptime root: usize, comptime path: []const u8, ptr: anytype) @TypeOf(ptr) {
            const seen = comptime if (root == 0) mask(Row, path, 0) else mask(Context, path, width(Row));
            self.bits |= seen;
            return ptr;
        }

        pub fn rowDiff(old: Row, new: Row, stats: *Stats) Mask {
            return changes(Row, old, new, 0, stats);
        }

        pub fn contextDiff(old: Context, new: Context, stats: *Stats) Mask {
            return changes(Context, old, new, comptime width(Row), stats);
        }
    };
}

fn changes(comptime T: type, a: T, b: T, comptime offset: usize, stats: *Stats) Mask {
    if (@typeInfo(T) != .@"struct") {
        stats.leaves += 1;
        return if (same(T, a, b, stats)) 0 else comptime region(T, offset);
    }
    var result: Mask = 0;
    comptime var n = offset;
    const info = @typeInfo(T).@"struct";
    inline for (info.field_names, info.field_types) |name, F| {
        result |= changes(F, @field(a, name), @field(b, name), n, stats);
        n += comptime width(F);
    }
    return result;
}

fn checkSlice(comptime T: type) void {
    const ptr = @typeInfo(T).pointer;
    if (ptr.size != .slice or ptr.sentinel() != null)
        @compileError("only non-sentinel slices are snapshotted");
}

pub fn same(comptime T: type, a: T, b: T, stats: *Stats) bool {
    switch (@typeInfo(T)) {
        .void => return true,
        .int, .bool, .@"enum" => return a == b,
        .float => {
            const Bits = @Int(.unsigned, @bitSizeOf(T));
            return @as(Bits, @bitCast(a)) == @as(Bits, @bitCast(b));
        },
        .pointer => {
            comptime checkSlice(T);
            if (a.len != b.len) return false;
            const F = @typeInfo(T).pointer.child;
            if (F == u8) {
                stats.compared_bytes += a.len;
                return std.mem.eql(u8, a, b);
            }
            for (a, b) |x, y| if (!same(F, x, y, stats)) return false;
            return true;
        },
        .optional => |o| {
            const left = a orelse return b == null;
            return same(o.child, left, b orelse return false, stats);
        },
        .array => |arr| {
            for (a, b) |x, y| if (!same(arr.child, x, y, stats)) return false;
            return true;
        },
        .@"struct" => |s| {
            inline for (s.field_names, s.field_types) |name, F| {
                if (!same(F, @field(a, name), @field(b, name), stats)) return false;
            }
            return true;
        },
        .@"union" => |u| {
            const Tag = u.tag_type orelse @compileError("untagged union");
            if (@as(Tag, a) != @as(Tag, b)) return false;
            return switch (a) {
                inline else => |x, tag| same(@TypeOf(x), x, @field(b, @tagName(tag)), stats),
            };
        },
        else => @compileError("unsupported input: " ++ @typeName(T)),
    }
}

fn clone(comptime T: type, a: Allocator, value: T, stats: *Stats) Allocator.Error!T {
    switch (@typeInfo(T)) {
        .void, .int, .float, .bool, .@"enum" => return value,
        .pointer => {
            comptime checkSlice(T);
            const F = @typeInfo(T).pointer.child;
            stats.copied_bytes += value.len * @sizeOf(F);
            if (F == u8) return try a.dupe(u8, value);
            const owned = try a.alloc(F, value.len);
            for (value, owned) |orig, *dest| dest.* = try clone(F, a, orig, stats);
            return owned;
        },
        .optional => |o| return if (value) |v| try clone(o.child, a, v, stats) else null,
        .array => |arr| {
            var copy: T = value;
            for (&copy) |*item| item.* = try clone(arr.child, a, item.*, stats);
            return copy;
        },
        .@"struct" => |s| {
            var copy: T = value;
            inline for (s.field_names, s.field_types) |name, F| {
                @field(copy, name) = try clone(F, a, @field(value, name), stats);
            }
            return copy;
        },
        .@"union" => return switch (value) {
            inline else => |x, tag| @unionInit(T, @tagName(tag), try clone(@TypeOf(x), a, x, stats)),
        },
        else => @compileError("unsupported input: " ++ @typeName(T)),
    }
}

pub fn Snapshot(comptime T: type) type {
    return struct {
        arena: std.heap.ArenaAllocator,
        value: T,
        pub fn init(gpa: Allocator, value: T, stats: *Stats) !@This() {
            var arena = std.heap.ArenaAllocator.init(gpa);
            errdefer arena.deinit();
            const own = try clone(T, arena.allocator(), value, stats);
            return .{ .arena = arena, .value = own };
        }
        pub fn deinit(self: @This()) void {
            self.arena.deinit();
        }
    };
}
