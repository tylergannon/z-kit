const std = @import("std");
const Runtime = @import("runtime.zig").Runtime;
const Owner = @import("owner.zig").Owner;
const ArenaItem = @import("owner.zig").ArenaItem;
const graph = @import("graph.zig");
const Node = graph.Node;
const Observer = graph.Observer;

pub fn ReadGuard(comptime T: type) type {
    return struct {
        value: *const T,
        handle: ?Observer,

        pub fn deinit(self: *@This()) void {
            const handle = self.handle orelse return;
            self.handle = null;
            self.value = undefined;
            const n = handle.get();
            n.readers -= 1;
            n.rt.stats.guards -= 1;
            handle.deinit();
        }
    };
}

pub fn WriteGuard(comptime T: type) type {
    return struct {
        value: *T,
        handle: ?Observer,
        publish: bool = true,

        /// Moves value into this guard. The old payload is destroyed
        /// under the exclusive borrow, before any subscriber can run.
        pub fn replace(self: *@This(), value: T) void {
            const node = self.handle.?.get();
            if (node.drop_value) |drop| drop(@ptrCast(self.value));
            self.value.* = value;
        }

        pub fn commit(self: *@This()) anyerror!void {
            const handle = self.handle orelse return;
            const rt = handle.get().rt;
            self.deinit();
            try rt.checkImmediate();
        }

        pub fn untrack(self: *@This()) void {
            self.publish = false;
        }

        pub fn deinit(self: *@This()) void {
            const handle = self.handle orelse return;
            // Disarm before publication. An immediate callback may itself
            // release the same guard or close its owner.
            self.handle = null;
            self.value = undefined;
            const publish = self.publish;
            defer handle.deinit();
            const n = handle.get();
            n.writing = false;
            n.rt.stats.guards -= 1;
            if (publish) n.notify();
        }
    };
}

const Kind = enum { rw, read, write, memo, trigger };

fn release(h: *Observer) void {
    h.deinit();
}

fn Handle(comptime T: type, comptime kind: Kind, comptime shared: bool) type {
    return struct {
        const Self = @This();
        const Ref = if (shared) Observer else ArenaItem(Observer);
        const Parent = if (shared) *Runtime else Owner;
        ref: Ref,

        fn runtime(parent: Parent) *Runtime {
            return if (shared) parent else parent.rt;
        }

        fn wrap(parent: Parent, h: Observer) !Self {
            if (shared) return .{ .ref = h };
            errdefer h.deinit();
            return .{ .ref = try Ref.newWithDrop(parent, h, release) };
        }

        pub const new = switch (kind) {
            .rw => newSignal,
            .trigger => newTrigger,
            .memo => newMemo,
            else => void,
        };

        fn newSignal(parent: Parent, value: T) !Self {
            const Payload = struct {
                value: T,
                fn drop(_: @This()) void {}
            };
            const h = try Node.create(runtime(parent), Payload{ .value = value }, Payload.drop);
            const p: *Payload = @ptrCast(@alignCast(h.get().payload));
            h.get().value = @ptrCast(&p.value);
            return wrap(parent, h);
        }

        /// Ownership transfers only on success. The last guard or strong
        /// handle keeps the payload alive across owner disposal.
        pub fn newWithDrop(parent: Parent, value: T, comptime drop: fn (*T) void) !Self {
            if (kind != .rw) @compileError("requires a read-write signal");
            const self = try newSignal(parent, value);
            const h = try self.resolve();
            h.get().drop_value = struct {
                fn destroy(raw: *anyopaque) void {
                    drop(@ptrCast(@alignCast(raw)));
                }
            }.destroy;
            return self;
        }

        fn newTrigger(parent: Parent) !Self {
            return newSignal(parent, {});
        }

        fn newMemo(parent: Parent, context: anytype, comptime compute: anytype) !Self {
            return newWithCompare(parent, context, compute, struct {
                fn eq(a: T, b: T) bool {
                    return std.meta.eql(a, b);
                }
            }.eq);
        }

        pub fn newWithCompare(parent: Parent, context: anytype, comptime compute: anytype, comptime equals: fn (T, T) bool) !Self {
            if (kind != .memo) @compileError("only memos have a comparator");
            const Payload = struct {
                context: @TypeOf(context),
                value: T = undefined,
                initialized: bool = false,

                fn run(n: *Node) anyerror!bool {
                    const p: *@This() = @ptrCast(@alignCast(n.payload));
                    const value = try @import("callback.zig").call(compute, .{p.context});
                    const changed = !p.initialized or !equals(p.value, value);
                    p.value = value;
                    p.initialized = true;
                    n.value = @ptrCast(&p.value);
                    return changed;
                }

                fn drop(_: @This()) void {}
            };
            const rt = runtime(parent);
            const scope = if (shared) try Owner.new(rt) else try parent.child();
            errdefer scope.deinit();
            const h = try Node.create(rt, Payload{ .context = context }, Payload.drop);
            h.get().compute = Payload.run;
            h.get().scope = scope;
            return wrap(parent, h);
        }

        fn resolve(self: Self) !Observer {
            if (shared) return self.ref;
            return (self.ref.get() orelse return error.Disposed).*;
        }

        pub fn isDisposed(self: Self) bool {
            if (shared) return false;
            return self.ref.get() == null;
        }

        pub fn clone(self: Self) Self {
            return .{ .ref = if (shared) self.ref.clone() else self.ref };
        }

        pub fn deinit(self: Self) void {
            if (shared) self.ref.deinit() else self.ref.dispose();
        }

        pub fn split(self: Self) struct { Handle(T, .read, shared), Handle(T, .write, shared) } {
            if (kind != .rw) @compileError("split requires a read-write signal");
            return .{ .{ .ref = self.clone().ref }, .{ .ref = self.clone().ref } };
        }

        pub fn track(self: Self) !void {
            if (kind == .write) @compileError("write-only signal");
            const h = (try self.resolve()).clone();
            defer h.deinit();
            if (kind == .memo) try Node.refresh(h);
            try Node.track(h);
        }

        /// Includes staged subscriptions and skips stopped subscribers. The
        /// cursor prunes expired edges it encounters before the first live edge.
        /// Call outside subscriber traversal. This neither tracks nor publishes.
        pub fn hasLiveSubscribers(self: Self) bool {
            if (kind != .trigger or !shared) @compileError("requires an ArcTrigger");
            const n = self.ref.get();
            std.debug.assert(n.traversal.parent == null);
            var cursor = n.subscribers.cursor();
            while (cursor.next()) |subscriber| {
                defer subscriber.deinit();
                if (!subscriber.get().stopped) return true;
            }
            return false;
        }

        fn borrow(self: Self, tracked: bool) !ReadGuard(T) {
            if (kind == .write or kind == .trigger) @compileError("not readable");
            const h = (try self.resolve()).clone();
            errdefer h.deinit();
            const n = h.get();
            if (n.writing) return error.Borrowed;
            if (kind == .memo) try Node.refresh(h);
            if (tracked) try Node.track(h);
            n.readers += 1;
            n.rt.stats.guards += 1;
            return .{ .handle = h, .value = @ptrCast(@alignCast(n.value)) };
        }

        pub fn read(self: Self) !ReadGuard(T) {
            return self.borrow(true);
        }

        pub fn readUntracked(self: Self) !ReadGuard(T) {
            return self.borrow(false);
        }

        pub fn get(self: Self) !T {
            var guard = try self.read();
            defer guard.deinit();
            return guard.value.*;
        }

        pub fn getUntracked(self: Self) !T {
            var guard = try self.readUntracked();
            defer guard.deinit();
            return guard.value.*;
        }

        pub fn with(self: Self, context: anytype, comptime f: anytype) anyerror!@import("callback.zig").Payload(f) {
            var guard = try self.read();
            defer guard.deinit();
            return f(context, guard.value);
        }

        pub fn write(self: Self) !WriteGuard(T) {
            if (kind != .rw and kind != .write) @compileError("not writable");
            const h = try self.resolve();
            const n = h.get();
            if (n.readers != 0 or n.writing) return error.Borrowed;
            n.writing = true;
            n.rt.stats.guards += 1;
            return .{ .handle = h.clone(), .value = @ptrCast(@alignCast(n.value)) };
        }

        pub fn set(self: Self, value: T) !void {
            var guard = try self.write();
            guard.replace(value);
            try guard.commit();
        }

        pub fn update(self: Self, context: anytype, comptime f: fn (@TypeOf(context), *T) void) !void {
            var guard = try self.write();
            f(context, guard.value);
            try guard.commit();
        }

        pub fn notify(self: Self) !void {
            if (kind == .read or kind == .memo) @compileError("read-only handle");
            const h = (try self.resolve()).clone();
            defer h.deinit();
            const n = h.get();
            if (n.writing) return error.Borrowed;
            n.notify();
            try n.rt.checkImmediate();
        }
    };
}

pub fn RwSignal(comptime T: type) type {
    return Handle(T, .rw, false);
}
pub fn ReadSignal(comptime T: type) type {
    return Handle(T, .read, false);
}
pub fn WriteSignal(comptime T: type) type {
    return Handle(T, .write, false);
}
pub fn ArcRwSignal(comptime T: type) type {
    return Handle(T, .rw, true);
}
pub fn ArcReadSignal(comptime T: type) type {
    return Handle(T, .read, true);
}
pub fn ArcWriteSignal(comptime T: type) type {
    return Handle(T, .write, true);
}
pub fn Memo(comptime T: type) type {
    return Handle(T, .memo, false);
}
pub fn ArcMemo(comptime T: type) type {
    return Handle(T, .memo, true);
}
pub const Trigger = Handle(void, .trigger, false);
pub const ArcTrigger = Handle(void, .trigger, true);
