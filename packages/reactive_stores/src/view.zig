const std = @import("std");
const g = @import("reactive_graph");
const sf = @import("store_field.zig");
const schema = @import("schema.zig");
const vec = @import("vec.zig");
const keyed = @import("keyed.zig");
const patcher = @import("patch.zig");

pub fn Store(comptime T: type) type {
    return Root(T, false);
}

pub fn ArcStore(comptime T: type) type {
    return Root(T, true);
}

fn Root(comptime T: type, comptime shared: bool) type {
    return View(T, shared, null, struct {
        ref: if (shared) sf.Ref else g.ArenaItem(sf.Ref),

        fn pin(self: @This()) !sf.Ref {
            if (shared) return self.ref.clone();
            return (self.ref.get() orelse return error.Disposed).clone();
        }

        fn locate(_: @This(), c: *sf.Core, _: bool) !sf.Location(T) {
            return .{ .ptr = @ptrCast(@alignCast(c.value)), .path = &c.root };
        }
    });
}

pub fn Subfield(comptime Parent: type, comptime name: std.meta.FieldEnum(Parent.Value)) type {
    if (@typeInfo(Parent.Value) != .@"struct" or vec.isVec(Parent.Value))
        @compileError("field requires a record. Use variantField for a union or atIndex for a sequence");
    const F = schema.Field(Parent.Value, name);
    if (F.skip) @compileError("skipped store field " ++ F.name);
    return View(F.Value, Parent.shared, F.key, struct {
        parent: Parent,

        fn locate(self: @This(), c: *sf.Core, tracked: bool) !sf.Location(F.Value) {
            const p = try self.parent.spec.locate(c, tracked);
            return .{
                .path = try p.path.child(c.rt.allocator, F.ordinal),
                .ptr = if (p.ptr) |v| &@field(v.*, F.name) else null,
            };
        }
    });
}

fn Optional(comptime Parent: type) type {
    const T = @typeInfo(Parent.Value).optional.child;
    return View(T, Parent.shared, null, struct {
        parent: Parent,

        fn locate(self: @This(), c: *sf.Core, tracked: bool) !sf.Location(T) {
            const p = try self.parent.spec.locate(c, tracked);
            return .{
                .path = try p.path.child(c.rt.allocator, 0),
                .ptr = if (p.ptr != null and p.ptr.?.* != null) &p.ptr.?.*.? else null,
            };
        }
    });
}

fn Variant(comptime Parent: type, comptime tag: std.meta.Tag(Parent.Value)) type {
    const T = @FieldType(Parent.Value, @tagName(tag));
    return View(T, Parent.shared, null, struct {
        parent: Parent,

        fn locate(self: @This(), c: *sf.Core, tracked: bool) !sf.Location(T) {
            const p = try self.parent.spec.locate(c, tracked);
            if (p.ptr == null or p.ptr.?.* != tag) return .{ .path = p.path, .ptr = null };
            p.path.variant = @backingInt(@field(std.meta.FieldEnum(Parent.Value), @tagName(tag)));
            return .{ .path = p.path, .ptr = &@field(p.ptr.?.*, @tagName(tag)) };
        }
    });
}

pub fn AtIndex(comptime Parent: type) type {
    return Row(Parent, false);
}

pub fn AtKeyed(comptime Parent: type) type {
    return Row(Parent, true);
}

fn Row(comptime Parent: type, comptime by_key: bool) type {
    const T = vec.Element(Parent.Value);
    const key = Parent.key;
    return View(T, Parent.shared, null, struct {
        parent: Parent,
        index: if (by_key) schema.Key(Parent.Value, key) else usize,
        incarnation: if (by_key) ?u64 else void = if (by_key) null else {},

        fn locate(self: @This(), c: *sf.Core, tracked: bool) !sf.Location(T) {
            if (Parent.erased_collection) {
                const box = try self.parent.spec.get();
                return box.collection.at(box.ctx, self.index, c, tracked);
            }
            const p = try self.parent.spec.locate(c, tracked);
            const rows: []T = if (p.ptr) |v| vec.items(v) else &.{};
            const a = c.rt.allocator;
            if (@TypeOf(key) == @TypeOf(null)) return .{
                .path = try p.path.child(a, self.index),
                .ptr = if (self.index < rows.len) &rows[self.index] else null,
            };
            // A positional reader of a keyed list follows its order and the
            // current key's path. No collision between positions and slots.
            if (!by_key) {
                if (tracked) try p.path.track(c.rt, true);
                if (self.index >= rows.len) return .{ .path = try p.path.child(a, std.math.maxInt(usize)), .ptr = null };
            }
            const wanted = if (by_key) keyed.id(&self, .index) else keyed.id(&rows[self.index], key);
            const slot = try p.path.keys.resolve(a, rows, key, wanted);
            const path = try p.path.child(a, slot.segment);
            if (by_key and self.incarnation != null and self.incarnation.? != path.incarnation)
                return .{ .path = path, .ptr = null };
            return .{ .path = path, .ptr = if (slot.index) |i| &rows[i] else null };
        }
    });
}

pub fn Field(comptime T: type) type {
    return Erased(T, false);
}

pub fn ArcField(comptime T: type) type {
    return Erased(T, true);
}

fn Erased(comptime T: type, comptime shared: bool) type {
    // Erasing a collection must preserve its original keyed semantics.
    const sequence = vec.isVec(T) or @typeInfo(T) == .array;
    const Element = if (sequence) vec.Element(T) else void;
    const Box = struct {
        collection: if (sequence) struct {
            at: *const fn (*anyopaque, usize, *sf.Core, bool) anyerror!sf.Location(Element),
            write: *const fn (*anyopaque) anyerror!sf.WriteGuard(T),
            patch: *const fn (*anyopaque, T) anyerror!void,
        } else void,
        ctx: *anyopaque,
        pinFn: *const fn (*anyopaque) anyerror!sf.Ref,
        project: *const fn (*anyopaque, *sf.Core, bool) anyerror!sf.Location(T),
        release: *const fn (*anyopaque, std.mem.Allocator) void,
        allocator: std.mem.Allocator,

        fn drop(self: *@This()) void {
            self.release(self.ctx, self.allocator);
        }
    };
    return View(T, shared, null, struct {
        ref: if (shared) g.Arc(Box) else g.ArenaItem(Box),

        fn init(source: anytype, owner: ?g.Owner) !@This() {
            const S = @TypeOf(source);
            const h = try source.pin();
            defer h.deinit();
            if (owner) |o| if (o.rt != h.get().rt) return error.WrongRuntime;
            const a = h.get().rt.allocator;
            const ctx = try a.create(S);
            errdefer a.destroy(ctx);
            ctx.* = source.clone();
            errdefer if (S.shared) ctx.deinit();
            const VTable = struct {
                fn from(ptr: *anyopaque) *S {
                    return @ptrCast(@alignCast(ptr));
                }
                fn acquire(ptr: *anyopaque) anyerror!sf.Ref {
                    return from(ptr).pin();
                }
                fn project(ptr: *anyopaque, c: *sf.Core, tracked: bool) anyerror!sf.Location(T) {
                    return from(ptr).spec.locate(c, tracked);
                }
                fn at(ptr: *anyopaque, i: usize, c: *sf.Core, tracked: bool) anyerror!sf.Location(Element) {
                    return from(ptr).atIndex(i).spec.locate(c, tracked);
                }
                fn write(ptr: *anyopaque) anyerror!sf.WriteGuard(T) {
                    return from(ptr).write();
                }
                fn patch(ptr: *anyopaque, value: T) anyerror!void {
                    return from(ptr).patch(value);
                }
                fn release(ptr: *anyopaque, allocator: std.mem.Allocator) void {
                    if (S.shared) from(ptr).deinit();
                    allocator.destroy(from(ptr));
                }
            };
            const box = Box{
                .ctx = ctx,
                .allocator = a,
                .pinFn = VTable.acquire,
                .project = VTable.project,
                .release = VTable.release,
                .collection = if (sequence) .{ .at = VTable.at, .write = VTable.write, .patch = VTable.patch } else {},
            };
            return .{ .ref = if (shared) try g.Arc(Box).newWithDrop(a, box, Box.drop) else try g.ArenaItem(Box).newWithDrop(owner.?, box, Box.drop) };
        }

        pub const erased = true;

        fn get(self: @This()) !*Box {
            if (shared) return self.ref.get();
            return self.ref.get() orelse error.Disposed;
        }

        fn pin(self: @This()) !sf.Ref {
            const box = try self.get();
            return box.pinFn(box.ctx);
        }

        fn locate(self: @This(), c: *sf.Core, tracked: bool) !sf.Location(T) {
            const box = try self.get();
            return box.project(box.ctx, c, tracked);
        }
    });
}

fn View(comptime T: type, comptime is_shared: bool, comptime key_field: anytype, comptime Spec: type) type {
    comptime schema.validate(T);
    return struct {
        const Self = @This();
        pub const Value = T;
        const shared = is_shared;
        const key = key_field;
        const is_projection = @hasField(Spec, "parent");
        const Descriptor = Spec;
        const erased_collection = @hasDecl(Spec, "erased") and (vec.isVec(T) or @typeInfo(T) == .array);
        spec: Spec,

        pub fn new(parent: if (shared) *g.Runtime else g.Owner, value: T) !Self {
            const h = try sf.Core.new(if (shared) parent else parent.rt, value);
            if (shared) return .{ .spec = .{ .ref = h } };
            errdefer h.deinit();
            const item = try g.ArenaItem(sf.Ref).newWithDrop(parent, h, struct {
                fn drop(ref: *sf.Ref) void {
                    ref.deinit();
                }
            }.drop);
            return .{ .spec = .{ .ref = item } };
        }

        fn pin(self: Self) !sf.Ref {
            if (is_projection) return self.spec.parent.pin();
            return self.spec.pin();
        }

        pub fn clone(self: Self) Self {
            if (shared) {
                if (is_projection) _ = self.spec.parent.clone() else _ = self.spec.ref.clone();
            }
            return self;
        }

        pub fn deinit(self: Self) void {
            if (is_projection) return self.spec.parent.deinit();
            if (shared) self.spec.ref.deinit() else self.spec.ref.dispose();
        }

        pub fn erase(self: Self, owner: g.Owner) !Field(T) {
            return .{ .spec = try Field(T).Descriptor.init(self, owner) };
        }

        pub fn eraseArc(self: Self) !ArcField(T) {
            if (!shared) @compileError("eraseArc requires an ArcStore");
            return .{ .spec = try ArcField(T).Descriptor.init(self, null) };
        }

        pub fn field(self: Self, comptime id: std.meta.FieldEnum(T)) Subfield(Self, id) {
            return .{ .spec = .{ .parent = self } };
        }

        pub fn unwrap(self: Self) Optional(Self) {
            return .{ .spec = .{ .parent = self } };
        }

        pub fn is(self: Self, comptime tag: std.meta.Tag(T)) !bool {
            const h = try self.pin();
            defer h.deinit();
            const c = h.get();
            if (c.writing) return error.Borrowed;
            const loc = try self.spec.locate(c, true);
            try loc.path.track(c.rt, true);
            return (loc.ptr orelse return error.Absent).* == tag;
        }

        pub fn variantField(self: Self, comptime tag: std.meta.Tag(T), comptime id: std.meta.FieldEnum(@FieldType(T, @tagName(tag)))) Subfield(Variant(Self, tag), id) {
            const v = Variant(Self, tag){ .spec = .{ .parent = self } };
            return v.field(id);
        }

        pub fn atIndex(self: Self, i: usize) AtIndex(Self) {
            return .{ .spec = .{ .parent = self, .index = i } };
        }

        pub fn atKey(self: Self, id: schema.Key(T, key)) AtKeyed(Self) {
            return .{ .spec = .{ .parent = self, .index = id } };
        }

        /// Bind an editor to the present incarnation of a keyed row.
        pub fn attached(self: Self) !Self {
            const h = try self.pin();
            defer h.deinit();
            const c = h.get();
            if (c.writing) return error.Borrowed;
            const loc = try self.spec.locate(c, false);
            if (loc.ptr == null) return error.Absent;
            if (loc.path.incarnation == null) {
                c.last_incarnation = try std.math.add(u64, c.last_incarnation, 1);
                loc.path.incarnation = c.last_incarnation;
            }
            var p: ?*sf.Path = loc.path;
            while (p) |path| : (p = path.parent) path.attached = true;
            var editor = self;
            editor.spec.incarnation = loc.path.incarnation;
            return editor;
        }

        pub fn len(self: Self) !usize {
            var guard = try self.read();
            defer guard.deinit();
            return guard.value.len;
        }

        pub fn trackMembership(self: Self) !void {
            const h = try self.pin();
            defer h.deinit();
            const c = h.get();
            if (c.writing) return error.Borrowed;
            const loc = try self.spec.locate(c, true);
            try loc.path.track(c.rt, true);
        }

        fn borrow(self: Self, tracked: bool) !sf.ReadGuard(T) {
            const h = try self.pin();
            errdefer h.deinit();
            const c = h.get();
            if (c.writing) return error.Borrowed;
            const loc = try self.spec.locate(c, tracked);
            if (tracked) try loc.path.track(c.rt, false);
            const ptr = loc.ptr orelse return error.Absent;
            c.readers += 1;
            c.rt.stats.guards += 1;
            return .{ .handle = h, .value = ptr };
        }

        pub fn read(self: Self) !sf.ReadGuard(T) {
            return self.borrow(true);
        }

        pub fn readUntracked(self: Self) !sf.ReadGuard(T) {
            return self.borrow(false);
        }

        pub fn get(self: Self) !T {
            var guard = try self.read();
            defer guard.deinit();
            return guard.value.*;
        }

        pub fn tryGet(self: Self) !?T {
            return self.get() catch |err| switch (err) {
                error.Absent => null,
                else => return err,
            };
        }

        pub fn getUntracked(self: Self) !T {
            var guard = try self.readUntracked();
            defer guard.deinit();
            return guard.value.*;
        }

        /// Test whether the projection resolves without copying its value or
        /// subscribing. A present optional field can itself contain null.
        pub fn isPresentUntracked(self: Self) !bool {
            var guard = self.readUntracked() catch |err| switch (err) {
                error.Absent => return false,
                else => return err,
            };
            defer guard.deinit();
            return true;
        }

        fn refresh(c: *sf.Core, path: *sf.Path, value: *T) anyerror!void {
            try path.keys.refresh(c.rt.allocator, vec.items(value), key);
        }

        pub fn write(self: Self) anyerror!sf.WriteGuard(T) {
            if (erased_collection) {
                const box = try self.spec.get();
                return box.collection.write(box.ctx);
            }
            const h = try self.pin();
            errdefer h.deinit();
            const c = h.get();
            if (c.writing or c.readers != 0) return error.Borrowed;
            const loc = try self.spec.locate(c, false);
            const ptr = loc.ptr orelse return error.Absent;
            c.writing = true;
            c.rt.stats.guards += 1;
            return .{
                .handle = h,
                .value = ptr,
                .path = loc.path,
                .checkAttachments = @import("attachment.zig").check(T, key),
                .refresh = if (@TypeOf(key) != @TypeOf(null)) refresh else null,
            };
        }

        pub fn set(self: Self, value: T) !void {
            var guard = try self.write();
            guard.value.* = value;
            try guard.commit();
        }

        pub fn patch(self: Self, value: T) anyerror!void {
            if (erased_collection) {
                const box = try self.spec.get();
                return box.collection.patch(box.ctx, value);
            }
            var guard = try self.write();
            try patcher.apply(T, key, &guard, value);
        }
    };
}
