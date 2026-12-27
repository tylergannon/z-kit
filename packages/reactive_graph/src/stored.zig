//! Nonreactive values. Pin the storage over callbacks, even if they dispose it.
const Arc = @import("arc.zig").Arc;
const Owner = @import("owner.zig").Owner;
const ArenaItem = @import("owner.zig").ArenaItem;
const Runtime = @import("runtime.zig").Runtime;

pub fn StoredValue(comptime T: type) type {
    return Stored(T, false);
}

pub fn ArcStoredValue(comptime T: type) type {
    return Stored(T, true);
}

fn Stored(comptime T: type, comptime shared: bool) type {
    return struct {
        const Self = @This();
        const Cell = struct {
            value: T,
            readers: usize = 0,
            writing: bool = false,
            drop: ?*const fn (*T) void,

            fn destroy(self: *@This()) void {
                if (self.drop) |f| f(&self.value);
            }
        };
        const Ref = Arc(Cell);
        const Parent = if (shared) *Runtime else Owner;
        ref: if (shared) Ref else ArenaItem(Ref),

        pub fn new(parent: Parent, value: T) !Self {
            return newWithDrop(parent, value, null);
        }

        pub fn newWithDrop(parent: Parent, value: T, drop: ?*const fn (*T) void) !Self {
            const rt = if (shared) parent else parent.rt;
            const h = try Ref.newWithDrop(rt.allocator, .{ .value = value, .drop = null }, Cell.destroy);
            h.get().drop = if (shared) drop else null;
            if (shared) return .{ .ref = h };
            errdefer h.deinit();
            const item = try ArenaItem(Ref).newWithDrop(parent, h, struct {
                fn release(ref: *Ref) void {
                    ref.deinit();
                }
            }.release);
            h.get().drop = drop;
            return .{ .ref = item };
        }

        pub fn clone(self: Self) Self {
            return .{ .ref = if (shared) self.ref.clone() else self.ref };
        }

        pub fn deinit(self: Self) void {
            if (shared) self.ref.deinit() else self.ref.dispose();
        }

        fn resolve(self: Self) !Ref {
            if (shared) return self.ref;
            return (self.ref.get() orelse return error.Disposed).*;
        }

        pub fn getValue(self: Self) !T {
            const cell = (try self.resolve()).get();
            if (cell.writing) return error.Borrowed;
            return cell.value;
        }

        pub fn setValue(self: Self, value: T) !void {
            const h = (try self.resolve()).clone();
            defer h.deinit();
            const cell = h.get();
            if (cell.writing or cell.readers != 0) return error.Borrowed;
            cell.writing = true;
            defer cell.writing = false;
            if (cell.drop) |drop| drop(&cell.value);
            cell.value = value;
        }

        pub fn withValue(self: Self, ctx: anytype, comptime f: anytype) anyerror!@import("callback.zig").Payload(f) {
            const h = (try self.resolve()).clone();
            defer h.deinit();
            const cell = h.get();
            if (cell.writing) return error.Borrowed;
            cell.readers += 1;
            defer cell.readers -= 1;
            return f(ctx, @as(*const T, &cell.value));
        }

        pub fn updateValue(self: Self, ctx: anytype, comptime f: fn (@TypeOf(ctx), *T) void) !void {
            const h = (try self.resolve()).clone();
            defer h.deinit();
            const cell = h.get();
            if (cell.writing or cell.readers != 0) return error.Borrowed;
            cell.writing = true;
            defer cell.writing = false;
            f(ctx, &cell.value);
        }
    };
}
