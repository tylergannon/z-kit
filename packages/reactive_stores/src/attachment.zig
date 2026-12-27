//! An attached editor expires on the first committed absence, even when
//! deletion and restoration happen before the graph drains. Recheck only
//! branches with attachments below the written path. Never allocate here.
const std = @import("std");
const sf = @import("store_field.zig");
const schema = @import("schema.zig");
const vec = @import("vec.zig");
const keyed = @import("keyed.zig");

fn retire(p: *sf.Path) void {
    if (!p.attached) return;
    p.attached = false;
    p.incarnation = null;
    var it = p.paths.valueIterator();
    while (it.next()) |child| retire(child.*);
}

pub fn check(comptime T: type, comptime key: anytype) *const fn (*sf.Path, *T) void {
    return struct {
        fn run(p: *sf.Path, value: *T) void {
            if (!p.attached) return;
            if (comptime @TypeOf(key) != @TypeOf(null)) {
                const rows = vec.items(value);
                var it = p.keys.slots.iterator();
                while (it.next()) |entry| {
                    const slot = entry.value_ptr.*;
                    const child = p.paths.get(slot.segment) orelse continue;
                    if (!child.attached) continue;
                    const wanted = entry.key_ptr.*;
                    const row = find(rows, key, wanted, slot.index) orelse {
                        retire(child);
                        continue;
                    };
                    check(vec.Element(T), null)(child, row);
                }
                return;
            }
            if (comptime vec.isVec(T) or @typeInfo(T) == .array) {
                const rows = vec.items(value);
                var it = p.paths.iterator();
                while (it.next()) |entry| {
                    const i = entry.key_ptr.*;
                    if (i < rows.len) check(vec.Element(T), null)(entry.value_ptr.*, &rows[i]) else retire(entry.value_ptr.*);
                }
                return;
            }
            switch (@typeInfo(T)) {
                .@"struct" => inline for (comptime std.meta.fieldNames(T)) |name| {
                    const f = schema.Field(T, @field(std.meta.FieldEnum(T), name));
                    if (comptime f.skip) continue;
                    if (p.paths.get(f.ordinal)) |child| check(f.Value, f.key)(child, &@field(value.*, name));
                },
                .optional => |o| if (p.paths.get(0)) |child| {
                    if (value.*) |*v| check(o.child, null)(child, v) else retire(child);
                },
                .@"union" => switch (value.*) {
                    inline else => |*v, tag| {
                        const active: usize = @backingInt(@field(std.meta.FieldEnum(T), @tagName(tag)));
                        if (p.variant != active) {
                            var it = p.paths.valueIterator();
                            while (it.next()) |child| retire(child.*);
                        } else check(@TypeOf(v.*), null)(p, v);
                    },
                },
                else => {},
            }
        }
    }.run;
}

fn find(rows: anytype, comptime key: anytype, wanted: u64, index: ?usize) ?*@TypeOf(rows[0]) {
    if (index) |i| {
        if (i < rows.len and keyed.id(&rows[i], key) == wanted) return &rows[i];
    }
    for (rows) |*row| if (keyed.id(row, key) == wanted) return row;
    return null;
}
