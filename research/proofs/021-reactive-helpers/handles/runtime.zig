//! Borrowed handles, valid for one host call. Classify each incoming *Task
//! or []Task once. A field path (including which Flags) is data, never a
//! specialization parameter of an application helper.
const d = @import("domain");

const Tracking = struct {
    ctx: *d.Context,
    slot: usize,

    fn of(ctx: *d.Context, task: *const d.Task) ?Tracking {
        if (ctx.rows.len == 0) return null;
        const offset = @intFromPtr(task) -% @intFromPtr(ctx.rows.ptr);
        if (offset >= ctx.rows.len * @sizeOf(d.Task) or offset % @sizeOf(d.Task) != 0) return null;
        return .{ .ctx = ctx, .slot = offset / @sizeOf(d.Task) };
    }
};

pub fn borrow(ctx: *d.Context, task: anytype) Ref(@TypeOf(task)) {
    return .{ .ptr = task, .tracking = Tracking.of(ctx, task) };
}

pub fn local(task: *d.Task) Ref(*d.Task) {
    return .{ .ptr = task, .tracking = null };
}

pub const Span = struct {
    rows: []d.Task,
    live: ?struct { ctx: *d.Context, start: usize, len: usize, slot: usize } = null,

    // A larger backing array may contain both the registered pool and drafts.
    // Compute the intersection once. Each captured handle keeps its own slot.
    pub fn init(ctx: *d.Context, rows: []d.Task) Span {
        const plain = Span{ .rows = rows };
        if (rows.len == 0 or ctx.rows.len == 0) return plain;
        const stride = @sizeOf(d.Task);
        const base = @intFromPtr(rows.ptr);
        const pool = @intFromPtr(ctx.rows.ptr);
        const first = @max(base, pool);
        const end = @min(base + rows.len * stride, pool + ctx.rows.len * stride);
        if (end <= first) return plain;
        return .{ .rows = rows, .live = .{
            .ctx = ctx,
            .start = (first - base) / stride,
            .len = (end - first) / stride,
            .slot = (first - pool) / stride,
        } };
    }

    pub fn at(self: Span, i: usize) Ref(*d.Task) {
        var ref = local(&self.rows[i]);
        if (self.live) |live| {
            const offset = i -% live.start;
            if (offset < live.len) ref.tracking = .{ .ctx = live.ctx, .slot = live.slot + offset };
        }
        return ref;
    }
};

pub fn Ref(comptime P: type) type {
    const T = @typeInfo(P).pointer.child;
    const FlagsPtr = if (@typeInfo(P).pointer.attrs.@"const") *const d.Flags else *d.Flags;
    return struct {
        const Self = @This();
        ptr: P,
        tracking: ?Tracking,
        // A Task doesn't need to store a field. Both Flags use the same Ref type.
        path: if (T == d.Flags) d.Field else void = if (T == d.Flags) .flags_urgent else {},

        pub fn child(self: Self, comptime name: []const u8) Ref(FlagsPtr) {
            return .{
                .ptr = &@field(self.ptr, name),
                .tracking = self.tracking,
                .path = @field(d.Field, name ++ "_urgent"),
            };
        }

        pub fn asConst(self: Self) Ref(*const T) {
            return .{ .ptr = self.ptr, .tracking = self.tracking, .path = self.path };
        }

        // Observe in declaration order regardless of Zig's memory layout.
        // Any text slices in the shallow copy are borrowed for this event.
        pub fn copy(self: Self) d.Task {
            if (self.tracking) |live| {
                inline for (.{ .done, .points, .flags_urgent, .backup_urgent }) |f|
                    live.ctx.read(live.slot, f);
                if (@hasField(d.Task, "title")) {
                    live.ctx.read(live.slot, .title);
                    live.ctx.read(live.slot, .note);
                }
            }
            return self.ptr.*;
        }

        fn field(self: Self, comptime name: []const u8) d.Field {
            if (T == d.Flags) return self.path;
            return @field(d.Field, name);
        }

        pub fn get(self: Self, comptime name: []const u8) @FieldType(T, name) {
            if (self.tracking) |live| live.ctx.read(live.slot, self.field(name));
            return @field(self.ptr, name);
        }

        pub fn set(self: Self, comptime name: []const u8, value: @FieldType(T, name)) void {
            const dest = &@field(self.ptr, name);
            if (self.tracking) |live| {
                live.ctx.assign(live.slot, self.field(name), dest, value);
            } else dest.* = value; // Local drafts borrow only for this call.
        }
    };
}

test "drafts do not notify, readonly subfields keep the path and original slot" {
    const t = @import("std").testing;
    const Log = struct {
        calls: usize = 0,
        fn record(raw: *anyopaque, access: d.Context.Access, slot: usize, field: d.Field) void {
            const log: *@This() = @ptrCast(@alignCast(raw));
            if (slot != 2 or field != .backup_urgent or access != (if (log.calls == 0) d.Context.Access.write else .read)) @panic("wrong observation");
            log.calls += 1;
        }
    };
    var log: Log = .{};
    var rows: [3]d.Task = @splat(.{});
    var draft: d.Task = .{};
    var ctx: d.Context = .{ .rows = &rows, .user = &log, .notify = Log.record };
    borrow(&ctx, &draft).set("done", true);
    const child = Span.init(&ctx, rows[1..]).at(1).child("backup");
    child.set("urgent", true);
    child.set("urgent", true);
    try t.expect(child.asConst().get("urgent"));
    try t.expectEqual(2, log.calls);
    try t.expect(draft.done and rows[2].backup.urgent);
}
