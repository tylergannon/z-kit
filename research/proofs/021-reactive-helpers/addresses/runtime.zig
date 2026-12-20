//! Borrowed field addresses are meaningful only during the current call.
//! The host must keep the pool stable and own any longer-lived identities.
const std = @import("std");
const d = @import("domain");

const Location = struct { slot: usize, field: d.Field };

fn locate(rows: []const d.Task, ptr: anytype) ?Location {
    if (rows.len == 0) return null;
    // Unsigned wrapping subtraction also excludes addresses below the pool.
    // No end pointer is constructed and no draft is dereferenced as a Task.
    const delta = @intFromPtr(ptr) -% @intFromPtr(rows.ptr);
    if (delta >= rows.len * @sizeOf(d.Task)) return null;

    // Use the actual ABI layout. Zig is free to reorder the fields of Task.
    const offset = delta % @sizeOf(d.Task);
    const field: d.Field = if (std.meta.Child(@TypeOf(ptr)) == []const u8) switch (offset) {
        @offsetOf(d.Task, "title") => .title,
        @offsetOf(d.Task, "note") => .note,
        else => @panic("unregistered text in live Task"),
    } else switch (offset) {
        @offsetOf(d.Task, "done") => .done,
        @offsetOf(d.Task, "points") => .points,
        @offsetOf(d.Task, "flags") + @offsetOf(d.Flags, "urgent") => .flags_urgent,
        @offsetOf(d.Task, "backup") + @offsetOf(d.Flags, "urgent") => .backup_urgent,
        else => @panic("unregistered field in live Task"),
    };
    return .{ .slot = delta / @sizeOf(d.Task), .field = field };
}

pub fn get(ctx: *d.Context, ptr: anytype) std.meta.Child(@TypeOf(ptr)) {
    if (locate(ctx.rows, ptr)) |loc| ctx.read(loc.slot, loc.field);
    return ptr.*;
}

// A by-value read observes every field. Text slices in the copy borrow
// immutable bytes the host must retain until the end of the event.
pub fn copyTask(ctx: *d.Context, ptr: *const d.Task) d.Task {
    if (locate(ctx.rows, &ptr.done)) |loc| {
        inline for (@typeInfo(d.Field).@"enum".field_names) |field| {
            ctx.read(loc.slot, @field(d.Field, field));
        }
    }
    return ptr.*;
}

pub fn set(ctx: *d.Context, ptr: anytype, value: std.meta.Child(@TypeOf(ptr))) void {
    // Resolve the owning field, never a slice's backing bytes.
    if (locate(ctx.rows, ptr)) |loc| {
        ctx.assign(loc.slot, loc.field, ptr, value);
    } else ptr.* = value; // Local drafts borrow only for this call.
}

test "adjacent drafts, empty slices and different subfields of the same slot" {
    var rows: [4]d.Task = @splat(.{});
    const pool = rows[1..3];
    try std.testing.expect(locate(pool, &rows[0].points) == null);
    try std.testing.expect(locate(pool, &rows[3].points) == null);
    try std.testing.expect(locate(rows[2..2], &rows[2].done) == null);
    try std.testing.expectEqual(Location{ .slot = 1, .field = .backup_urgent }, locate(pool, &rows[2].backup.urgent).?);
    try std.testing.expectEqual(Location{ .slot = 1, .field = .flags_urgent }, locate(pool, &rows[2].flags.urgent).?);
    try std.testing.expectEqual(Location{ .slot = 2, .field = .flags_urgent }, locate(&rows, &rows[2].flags.urgent).?);
    if (@hasField(d.Task, "title")) {
        // Identical slice payloads do not alias the owning fields. The
        // outside draft borrows the input while the live field is journaled.
        var ctx = d.Context{ .rows = pool, .allocator = std.testing.allocator };
        defer rows[2].deinit(std.testing.allocator);
        const text: []const u8 = "borrowed";
        set(&ctx, &rows[0].title, text);
        set(&ctx, &rows[2].note, get(&ctx, &rows[0].title));
        try ctx.commit();
        try std.testing.expectEqualStrings(text, rows[2].note);
        try std.testing.expectEqual(text.ptr, rows[0].title.ptr);
        try std.testing.expect(text.ptr != rows[2].note.ptr);
    }
}
