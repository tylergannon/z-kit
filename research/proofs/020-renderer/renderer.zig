//! The logical renderer is also the in-memory reference implementation.
//! A host can optionally consume the visible mutations at commit time.
const std = @import("std");
const sdk = @import("sdk");
const Allocator = std.mem.Allocator;
const eq = std.mem.eql;

pub const Id = u32; // scoped to this renderer, 1-based and never reused
pub const Kind = enum { element, text, comment, fragment };
pub const Value = union(enum) {
    string: []const u8,
    boolean: bool,
    integer: i32,
    null_value,

    fn copy(v: Value, a: Allocator) !Value {
        return switch (v) {
            .string => |s| .{ .string = try a.dupe(u8, s) },
            else => v,
        };
    }
    fn free(v: Value, a: Allocator) void {
        if (v == .string) a.free(v.string);
    }
};

pub const Event = struct { target: Id, name: []const u8, value: []const u8 };
pub const Handler = struct {
    ctx: *anyopaque,
    call: *const fn (*anyopaque, Event) anyerror!void,
};
pub const Options = struct { capture: bool = false, passive: bool = false };

pub const Host = struct {
    ctx: *anyopaque,
    apply_ops: @typeInfo(sdk.ZvApplyOps).optional.child,
};

comptime {
    if (@sizeOf(sdk.ZvOp) != 16 + 3 * @sizeOf(usize) or
        @offsetOf(sdk.ZvOp, "after") != 12 or @offsetOf(sdk.ZvOp, "name") != 16 or
        @offsetOf(sdk.ZvOp, "number") != 16 + 2 * @sizeOf(usize))
        @compileError("Zig/C mismatch in ZvOp");
}

const Listener = struct {
    name: []const u8,
    handler: Handler,
    serial: usize,
    fn matches(l: Listener, name: []const u8, h: Handler) bool {
        return eq(u8, l.name, name) and l.handler.ctx == h.ctx and l.handler.call == h.call;
    }
};

const Node = struct {
    retired: bool = false,
    kind: Kind,
    data: []const u8,
    parent: ?Id = null,
    first: ?Id = null,
    last: ?Id = null,
    prev: ?Id = null,
    next: ?Id = null,
    attrs: std.StringHashMapUnmanaged(Value) = .empty,
    listeners: std.ArrayList(Listener) = .empty,

    fn deinit(n: *Node, a: Allocator) void {
        a.free(n.data);
        var it = n.attrs.iterator();
        while (it.next()) |kv| {
            a.free(kv.key_ptr.*);
            kv.value_ptr.free(a);
        }
        n.attrs.deinit(a);
        for (n.listeners.items) |l| a.free(l.name);
        n.listeners.deinit(a);
    }
};

pub const Renderer = struct {
    a: Allocator,
    nodes: std.ArrayList(Node) = .empty,
    serial: usize = 0,
    host: ?Host,
    frame: std.heap.ArenaAllocator,
    ops: std.ArrayList(sdk.ZvOp) = .empty,
    applying: bool = false,

    pub fn init(a: Allocator, host: ?Host) Renderer {
        return .{ .a = a, .host = host, .frame = .init(a) };
    }

    pub fn deinit(r: *Renderer) void {
        for (r.nodes.items) |*n| if (!n.retired) n.deinit(r.a);
        r.nodes.deinit(r.a);
        r.frame.deinit();
        r.* = undefined;
    }

    fn node(r: *const Renderer, id: Id) *Node {
        std.debug.assert(r.isLive(id));
        return &r.nodes.items[id - 1];
    }

    pub fn isLive(r: *const Renderer, id: Id) bool {
        return id != 0 and id <= r.nodes.items.len and !r.nodes.items[id - 1].retired;
    }

    // Copy transient values even when a second write replaces them in the same batch.
    fn z(r: *Renderer, s: []const u8) ![*:0]const u8 {
        if (std.mem.indexOfScalar(u8, s, 0) != null or !std.unicode.utf8ValidateSlice(s))
            return error.InvalidString;
        return (try r.frame.allocator().dupeSentinel(u8, s, 0)).ptr;
    }

    fn emit(r: *Renderer, op: sdk.ZvOp) !void {
        try r.ops.append(r.frame.allocator(), op);
    }

    /// A host error ends this session. A partially applied native batch cannot be retried.
    pub fn commit(r: *Renderer) !void {
        if (r.applying) return error.ReentrantCommit;
        r.applying = true;
        defer {
            r.applying = false;
            r.ops = .empty;
            _ = r.frame.reset(.retain_capacity);
        }
        if (r.host) |h| {
            if (h.apply_ops(h.ctx, r.ops.items.ptr, r.ops.items.len) == 0) return error.HostRejected;
        }
    }

    fn create(r: *Renderer, kind: Kind, data: []const u8) !Id {
        if (r.nodes.items.len == std.math.maxInt(Id)) return error.TooManyNodes;
        try r.nodes.ensureUnusedCapacity(r.a, 1);
        const id: Id = @intCast(r.nodes.items.len + 1);
        const owned = try r.a.dupe(u8, data);
        errdefer r.a.free(owned);
        switch (kind) {
            .element => try r.emit(.{ .kind = sdk.ZV_ELEMENT, .node = id, .name = try r.z(data) }),
            .text => try r.emit(.{ .kind = sdk.ZV_TEXT, .node = id, .text = try r.z(data) }),
            .fragment, .comment => {},
        }
        r.nodes.appendAssumeCapacity(.{ .kind = kind, .data = owned });
        return id;
    }

    pub fn createFragment(r: *Renderer) !Id {
        return r.create(.fragment, "");
    }
    pub fn createElement(r: *Renderer, name: []const u8) !Id {
        return r.create(.element, name);
    }
    pub fn createComment(r: *Renderer, data: []const u8) !Id {
        return r.create(.comment, data);
    }
    pub fn createText(r: *Renderer, data: []const u8) !Id {
        return r.create(.text, data);
    }

    pub fn getNodeType(r: *const Renderer, id: Id) Kind {
        return r.node(id).kind;
    }
    pub fn getParent(r: *const Renderer, id: Id) ?Id {
        return r.node(id).parent;
    }
    pub fn getFirstChild(r: *const Renderer, id: Id) ?Id {
        return r.node(id).first;
    }
    pub fn getLastChild(r: *const Renderer, id: Id) ?Id {
        return r.node(id).last;
    }
    pub fn getNextSibling(r: *const Renderer, id: Id) ?Id {
        return r.node(id).next;
    }
    pub fn getText(r: *const Renderer, id: Id) ?[]const u8 {
        return switch (r.getNodeType(id)) {
            .text, .comment => r.node(id).data,
            else => null,
        };
    }

    pub fn setText(r: *Renderer, id: Id, data: []const u8) !void {
        const n = r.node(id);
        if (n.kind != .text) return error.ExpectedText;
        if (eq(u8, n.data, data)) return;
        const owned = try r.a.dupe(u8, data);
        errdefer r.a.free(owned);
        try r.emit(.{ .kind = sdk.ZV_SET_TEXT, .node = id, .text = try r.z(data) });
        r.a.free(n.data);
        n.data = owned;
    }

    pub fn getAttribute(r: *const Renderer, id: Id, name: []const u8) ?Value {
        return r.node(id).attrs.get(name);
    }
    pub fn hasAttribute(r: *const Renderer, id: Id, name: []const u8) bool {
        return r.node(id).attrs.contains(name);
    }

    pub fn setAttribute(r: *Renderer, id: Id, name: []const u8, value: Value) !void {
        const n = r.node(id);
        if (n.kind != .element) return error.ExpectedElement;
        var op: sdk.ZvOp = .{ .node = id, .name = try r.z(name) };
        switch (value) {
            .string => |s| {
                op.kind = sdk.ZV_STRING;
                op.text = try r.z(s);
            },
            .integer => |i| {
                op.kind = sdk.ZV_INTEGER;
                op.number = i;
            },
            .boolean => |b| {
                op.kind = sdk.ZV_BOOLEAN;
                op.number = @intFromBool(b);
            },
            .null_value => op.kind = sdk.ZV_NULL,
        }
        const owned = try value.copy(r.a);
        errdefer owned.free(r.a);
        try r.ops.ensureUnusedCapacity(r.frame.allocator(), 1);
        if (n.attrs.getPtr(name)) |old| {
            old.free(r.a);
            old.* = owned;
        } else {
            const key = try r.a.dupe(u8, name);
            errdefer r.a.free(key);
            try n.attrs.put(r.a, key, owned);
        }
        r.ops.appendAssumeCapacity(op);
    }

    pub fn removeAttribute(r: *Renderer, id: Id, name: []const u8) !void {
        const n = r.node(id);
        if (n.kind != .element) return error.ExpectedElement;
        if (!n.attrs.contains(name)) return;
        try r.emit(.{ .kind = sdk.ZV_REMOVE_ATTRIBUTE, .node = id, .name = try r.z(name) });
        const old = n.attrs.fetchRemove(name).?;
        r.a.free(old.key);
        old.value.free(r.a);
    }

    fn unlink(r: *Renderer, id: Id) void {
        const n = r.node(id);
        const p = r.node(n.parent orelse return);
        if (n.prev) |prev| r.node(prev).next = n.next else p.first = n.next;
        if (n.next) |next| r.node(next).prev = n.prev else p.last = n.prev;
        n.parent = null;
        n.prev = null;
        n.next = null;
    }

    // Logical anchors include comments. The host only sees drawable siblings.
    fn place(r: *Renderer, parent: Id, id: Id, before: ?Id) void {
        const n = r.node(id);
        if (n.parent == parent and (before == id or before == n.next)) return;
        const p = r.node(parent);
        const was_visible = if (n.parent) |old| r.getNodeType(old) == .element else false;
        r.unlink(id);
        const prev = if (before) |b| r.node(b).prev else p.last;
        n.parent = parent;
        n.prev = prev;
        n.next = before;
        if (prev) |a| r.node(a).next = id else p.first = id;
        if (before) |b| r.node(b).prev = id else p.last = id;
        if (n.kind == .comment) return;
        if (p.kind == .fragment) {
            if (was_visible) r.ops.appendAssumeCapacity(.{ .kind = sdk.ZV_REMOVE, .node = id });
            return;
        }
        var after = prev;
        while (after) |a| {
            if (r.getNodeType(a) != .comment) break;
            after = r.node(a).prev;
        }
        r.ops.appendAssumeCapacity(.{ .kind = sdk.ZV_INSERT, .node = id, .parent = parent, .after = after orelse 0 });
    }

    pub fn insert(r: *Renderer, parent: Id, id: Id, before: ?Id) !void {
        const p = r.node(parent);
        if (p.kind != .element and p.kind != .fragment) return error.ExpectedParent;
        if (before) |b| if (r.getParent(b) != parent) return error.InvalidAnchor;
        var ancestor: ?Id = parent;
        while (ancestor) |a| : (ancestor = r.getParent(a)) if (a == id) return error.Cycle;
        if (r.getNodeType(id) == .fragment) {
            var count: usize = 0;
            var child = r.getFirstChild(id);
            while (child) |c| : (child = r.getNextSibling(c)) count += 1;
            // No allocation or fallible step after we start draining the fragment.
            try r.ops.ensureUnusedCapacity(r.frame.allocator(), count);
            while (r.getFirstChild(id)) |c| r.place(parent, c, before);
        } else {
            try r.ops.ensureUnusedCapacity(r.frame.allocator(), 1);
            r.place(parent, id, before);
        }
    }

    pub fn remove(r: *Renderer, id: Id) !void {
        const parent = r.getParent(id) orelse return;
        if (r.getNodeType(id) != .comment and r.getNodeType(parent) != .fragment)
            try r.emit(.{ .kind = sdk.ZV_REMOVE, .node = id });
        r.unlink(id);
    }

    /// Q027 branch teardown. remove alone leaves the subtree reusable.
    pub fn destroyTree(r: *Renderer, id: Id) !void {
        try r.remove(id);
        try r.retire(id);
    }

    fn retire(r: *Renderer, id: Id) !void {
        const n = r.node(id);
        var child = n.first;
        while (child) |c| {
            child = r.getNextSibling(c);
            try r.retire(c);
        }
        if (n.kind == .element or n.kind == .text)
            try r.emit(.{ .kind = sdk.ZV_DESTROY, .node = id });
        n.deinit(r.a);
        n.* = .{ .retired = true, .kind = .comment, .data = "" };
    }

    pub fn addEventListener(r: *Renderer, id: Id, name: []const u8, handler: Handler, options: Options) !void {
        if (options.capture or options.passive) return error.UnsupportedOptions;
        const n = r.node(id);
        if (n.kind != .element) return error.ExpectedElement;
        for (n.listeners.items) |l| if (l.matches(name, handler)) return;
        const key = try r.a.dupe(u8, name);
        errdefer r.a.free(key);
        r.serial += 1;
        try n.listeners.append(r.a, .{ .name = key, .handler = handler, .serial = r.serial });
    }

    pub fn removeEventListener(r: *Renderer, id: Id, name: []const u8, handler: Handler, options: Options) !void {
        if (options.capture or options.passive) return error.UnsupportedOptions;
        const n = r.node(id);
        for (n.listeners.items, 0..) |l, i| {
            if (l.matches(name, handler)) {
                r.a.free(n.listeners.orderedRemove(i).name);
                return;
            }
        }
    }

    /// Handlers may mutate listeners or create nodes. Reacquire the node after each call.
    pub fn dispatch(r: *Renderer, event: Event) !void {
        if (r.applying) return error.EventDuringCommit;
        if (!r.isLive(event.target)) return error.UnknownTarget;
        const end = r.serial;
        var cursor: usize = 0;
        while (r.isLive(event.target)) {
            const next = for (r.node(event.target).listeners.items) |l| {
                if (l.serial > cursor and l.serial <= end and eq(u8, l.name, event.name)) break l;
            } else return;
            cursor = next.serial;
            try next.handler.call(next.handler.ctx, event);
        }
    }
};
