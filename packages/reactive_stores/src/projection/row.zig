//! Resolves a row within a parent location under its key, position or incarnation policy.
const std = @import("std");
const sf = @import("../store_field.zig");
const schema = @import("../schema.zig");
const vec = @import("../vec.zig");
const keyed = @import("../keyed.zig");

pub fn locate(
    comptime Collection: type,
    comptime key: anytype,
    comptime by_key: bool,
    p: sf.Location(Collection),
    c: *sf.Core,
    index: if (by_key) schema.Key(Collection, key) else usize,
    incarnation: if (by_key) ?u64 else void,
    tracked: bool,
) !sf.Location(vec.Element(Collection)) {
    const T = vec.Element(Collection);
    const rows: []T = if (p.ptr) |v| vec.items(v) else &.{};
    const a = c.rt.allocator;
    if (@TypeOf(key) == @TypeOf(null)) return .{
        .path = try p.path.child(a, index),
        .ptr = if (index < rows.len) &rows[index] else null,
    };
    // A positional reader of a keyed list follows its order and the
    // current key's path. No collision between positions and slots.
    if (!by_key) {
        if (tracked) try p.path.track(c.rt, true);
        if (index >= rows.len) return .{ .path = try p.path.child(a, std.math.maxInt(usize)), .ptr = null };
    }
    const wanted = if (by_key) keyed.id(&.{ .index = index }, .index) else keyed.id(&rows[index], key);
    const slot = try p.path.keys.resolve(a, rows, key, wanted);
    const path = try p.path.child(a, slot.segment);
    if (by_key and incarnation != null and incarnation.? != path.incarnation)
        return .{ .path = path, .ptr = null };
    return .{ .path = path, .ptr = if (slot.index) |i| &rows[i] else null };
}
