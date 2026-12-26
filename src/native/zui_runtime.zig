//! Owns the lifecycle of generated .zui template mounts in a native Document.
const std = @import("std");
const g = @import("reactive_graph");
const ui = @import("z_kit").native;

pub const Document = ui.Document;
pub const Node = ui.Node;

/// Hold instance storage until both its Owner and any executing handler release it.
pub fn pinState(owner: g.Owner, value: anytype) !g.ArenaItem(g.Arc(@TypeOf(value))) {
    const Pin = g.Arc(@TypeOf(value));
    const pin = try Pin.new(owner.rt.allocator, value);
    errdefer pin.deinit();
    return g.ArenaItem(Pin).newWithDrop(owner, pin, struct {
        fn release(p: *Pin) void {
            p.deinit();
        }
    }.release);
}

pub fn setCaption(doc: *Document, node: Node, parts: []const []const u8) !void {
    const joined = try std.mem.join(doc.allocator, "", parts);
    defer doc.allocator.free(joined);
    try doc.setText(node, joined);
}

pub const Class = struct { name: []const u8, enabled: bool };

pub fn setClasses(doc: *Document, node: Node, base: []const u8, toggles: []const Class) !void {
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(doc.allocator);
    try bytes.appendSlice(doc.allocator, base);
    for (toggles) |toggle| {
        if (!toggle.enabled) continue;
        if (bytes.items.len != 0) try bytes.append(doc.allocator, ' ');
        try bytes.appendSlice(doc.allocator, toggle.name);
    }
    try doc.setAttribute(node, .class, bytes.items);
}

const Detach = struct {
    doc: *Document,
    listener: ui.Listener,

    fn run(self: Detach) void {
        self.doc.removeEventListener(self.listener) catch |err| self.doc.stop(err);
    }
};

/// The registration owns the callback box, including during in-flight dispatch.
/// Context should carry generational handles for state that the callback can close.
pub fn listen(
    owner: g.Owner,
    doc: *Document,
    node: Node,
    kind: ui.events.Kind,
    context: anytype,
    comptime callback: fn (@TypeOf(context), *Document, ui.Event) anyerror!void,
) !void {
    if (!owner.isActive()) return error.Disposed;
    const Box = struct {
        allocator: std.mem.Allocator,
        owner: g.Owner,
        context: @TypeOf(context),

        fn call(raw: ?*anyopaque, document: *Document, event: ui.Event) anyerror!void {
            const self: *const @This() = @ptrCast(@alignCast(raw.?));
            if (self.owner.isActive()) try callback(self.context, document, event);
        }

        fn drop(raw: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            self.allocator.destroy(self);
        }
    };
    const allocator = owner.rt.allocator;
    const box = try allocator.create(Box);
    box.* = .{ .allocator = allocator, .owner = owner, .context = context };
    const listener = doc.addEventListener(node, kind, Box.call, box, Box.drop) catch |err| {
        allocator.destroy(box);
        return err;
    };
    const detach: Detach = .{ .doc = doc, .listener = listener };
    errdefer detach.run();
    try owner.onCleanup(detach, Detach.run);
}

/// Install once per document with a pinned Runtime, before registering listeners.
/// Apps with a custom hook context can call settle from their own hook instead.
pub fn hooks(rt: *g.Runtime) ui.Hooks {
    return .{ .context = rt, .settle = struct {
        fn afterEvent(raw: ?*anyopaque, _: *Document) anyerror!void {
            try settle(@ptrCast(@alignCast(raw.?)));
        }
    }.afterEvent };
}

/// Report application errors and continue delivery. A rejected host batch
/// still stops the Document. The reporter receives one error at a time.
pub fn hooksWithReport(rt: *g.Runtime, comptime report: anytype) ui.Hooks {
    var result = hooks(rt);
    result.report = struct {
        fn onError(_: ?*anyopaque, err: anyerror) void {
            report(err);
        }
    }.onError;
    return result;
}

/// Document flushes once after this hook returns. A running executor owns its turn.
pub fn settle(rt: *g.Runtime) !void {
    if (!rt.executor.running) try rt.executor.runUntilIdle();
}

fn destroyIfLive(doc: *Document, node: Node) !void {
    doc.destroyTree(node) catch |err| switch (err) {
        error.StaleNode => {},
        else => return err,
    };
}

pub const Mount = struct {
    owner: g.Owner,
    doc: *Document,
    parent: Node,
    before: ?Node = null,

    /// Takes responsibility for a new detached node even if insertion fails.
    pub fn insert(self: Mount, node: Node) !void {
        errdefer self.doc.discardTree(node);
        try self.doc.insert(self.parent, node, self.before);
    }
};

/// A copyable callback prop. The creating Owner owns the capture. Its
/// generation can expire even while the Owner survives a cleanup cycle.
pub fn Callback(comptime T: type) type {
    return struct {
        pub const Payload = T;
        const Self = @This();
        const Entry = struct {
            owner: g.Owner,
            data: *anyopaque,
            invoke: *const fn (*anyopaque, T) anyerror!void,
            destroy: *const fn (std.mem.Allocator, *anyopaque) void,

            fn drop(entry: *Entry) void {
                entry.destroy(entry.owner.rt.allocator, entry.data);
            }
        };
        entry: g.ArenaItem(Entry),

        pub fn init(owner: g.Owner, context: anytype, comptime callback: fn (@TypeOf(context), T) anyerror!void) !Self {
            if (!owner.isActive()) return error.Disposed;
            const Context = @TypeOf(context);
            const Box = struct {
                fn invoke(raw: *anyopaque, event: T) anyerror!void {
                    // The callback may close its own Owner. Pass a value snapshot.
                    const ctx: *const Context = @ptrCast(@alignCast(raw));
                    const snapshot = ctx.*;
                    return callback(snapshot, event);
                }

                fn destroy(allocator: std.mem.Allocator, raw: *anyopaque) void {
                    const ctx: *Context = @ptrCast(@alignCast(raw));
                    allocator.destroy(ctx);
                }
            };
            const ctx = try owner.rt.allocator.create(Context);
            errdefer owner.rt.allocator.destroy(ctx);
            ctx.* = context;
            return .{ .entry = try g.ArenaItem(Entry).newWithDrop(owner, .{
                .owner = owner,
                .data = @ptrCast(ctx),
                .invoke = Box.invoke,
                .destroy = Box.destroy,
            }, Entry.drop) };
        }

        pub fn call(self: Self, event: T) !void {
            const entry = self.entry.get() orelse return error.Disposed;
            if (!entry.owner.isActive()) return error.Disposed;
            return entry.invoke(entry.data, event);
        }
    };
}

/// The author owns the captured handles. Each invocation mounts untracked
/// under the receiving component's Owner, just like a block body.
pub const Snippet = struct {
    callback: Callback(Mount),

    pub fn init(owner: g.Owner, context: anytype, comptime body: fn (@TypeOf(context), Mount) anyerror!void) !Snippet {
        return .{ .callback = try Callback(Mount).init(owner, context, body) };
    }

    pub fn render(self: Snippet, at: Mount) !void {
        if (!at.owner.isActive()) return error.Disposed;
        try mountUntracked(at, self.callback, Callback(Mount).call);
    }
};

fn mountUntracked(at: Mount, context: anytype, comptime mount: anytype) !void {
    const rt = at.owner.rt;
    const observer = rt.observer;
    rt.observer = null;
    defer rt.observer = observer;
    try at.owner.with(.{ context, at }, struct {
        fn invoke(args: @TypeOf(.{ context, at })) anyerror!void {
            return mount(args[0], args[1]);
        }
    }.invoke);
    if (!at.owner.isActive()) return error.Disposed;
}

const Anchor = struct {
    doc: *Document,
    node: Node,

    fn create(owner: g.Owner, at: Mount) !Anchor {
        const node = try at.doc.createComment("");
        errdefer at.doc.discardTree(node);
        try at.doc.insert(at.parent, node, at.before);
        const anchor: Anchor = .{ .doc = at.doc, .node = node };
        try owner.onCleanup(anchor, cleanup);
        return anchor;
    }

    fn cleanup(self: Anchor) void {
        self.doc.discardTree(self.node);
    }
};

const Range = struct {
    owner: g.Owner,
    doc: *Document,
    fragment: ?Node = null,
    first: ?Node = null,
    last: ?Node = null,
    armed: bool = true,

    fn new(block: g.Owner, doc: *Document) !*Range {
        const owner = try block.child();
        errdefer owner.deinit();
        const item = try g.ArenaItem(Range).new(owner, .{ .owner = owner, .doc = doc });
        const range = item.get().?;
        try owner.onCleanup(range, cleanup);
        const fragment = try doc.createFragment();
        range.fragment = fragment;
        range.first = try doc.createComment("");
        try doc.insert(fragment, range.first.?, null);
        range.last = try doc.createComment("");
        try doc.insert(fragment, range.last.?, null);
        return range;
    }

    fn mountPoint(self: Range) Mount {
        return .{ .owner = self.owner, .doc = self.doc, .parent = self.fragment.?, .before = self.last };
    }

    fn place(self: *Range, parent: Node, before: Node) !void {
        const fragment = self.fragment.?;
        try self.doc.insert(parent, fragment, before);
        try self.doc.destroyTree(fragment);
        self.fragment = null;
    }

    fn move(self: Range, parent: Node, before: Node) !void {
        if (try self.doc.getNextSibling(self.last.?) == before) return;
        var node = self.first.?;
        while (true) {
            const next = try self.doc.getNextSibling(node);
            try self.doc.insert(parent, node, before);
            if (node == self.last.?) return;
            node = next orelse return error.InvalidRange;
        }
    }

    fn retire(self: *Range) !void {
        const range = self.*;
        self.armed = false;
        range.owner.deinit();
        range.destroy() catch |err| {
            range.doc.stop(err);
            return err;
        };
    }

    fn cleanup(self: *Range) void {
        if (!self.armed) return;
        self.destroy() catch |err| self.doc.stop(err);
    }

    fn destroy(self: Range) !void {
        const doc = self.doc;
        if (self.first) |first| {
            const result = doc.getParent(first);
            if (result) |parent| {
                if (parent != null and parent != self.fragment) {
                    var node = first;
                    while (true) {
                        const next = try doc.getNextSibling(node);
                        try doc.destroyTree(node);
                        if (node == self.last.?) break;
                        node = next orelse return error.InvalidRange;
                    }
                }
            } else |err| if (err != error.StaleNode) return err;
        }
        if (self.fragment) |fragment| try destroyIfLive(doc, fragment);
        if (self.first) |first| try destroyIfLive(doc, first);
        if (self.last) |last| try destroyIfLive(doc, last);
    }
};

// Structural effects retire stale subtrees before ordinary effects can
// read them. Inherit depth through row, component and snippet scopes so
// nested selectors also run only after their enclosing blocks settle.
const BlockDepth = struct { value: u32 };

fn blockEffect(owner: g.Owner, context: anytype, comptime run: anytype) !void {
    const depth = if (owner.useContext(BlockDepth)) |parent| parent.value + 1 else 0;
    try owner.provideContext(BlockDepth{ .value = depth });
    _ = try g.RenderEffect.newOrdered(owner, depth, context, run);
}

pub const IfBlock = struct {
    owner: g.Owner,
    anchor: Anchor,
    active: ?*Range = null,
    tag: ?usize = null,

    /// select(context) tracks dependencies and returns an arm index or null.
    /// render(context, arm, at) mounts the selected arm under at.owner.
    pub fn mount(at: Mount, context: anytype, comptime select: anytype, comptime render: anytype) !void {
        const owner = try at.owner.child();
        errdefer owner.deinit();
        const anchor = try Anchor.create(owner, at);
        const cell = try g.ArenaItem(IfBlock).new(owner, .{ .owner = owner, .anchor = anchor });
        const Effect = struct {
            state: g.ArenaItem(IfBlock),
            context: @TypeOf(context),

            fn run(self: @This()) anyerror!void {
                // A failed selector or replacement cannot vouch for the old
                // arm's guard. Its children may already be queued. Reacquire
                // the cell because user code may have closed the whole block.
                self.refresh() catch |err| {
                    if (self.state.get()) |live| try live.retireActive();
                    return err;
                };
            }

            fn refresh(self: @This()) anyerror!void {
                const tag: ?usize = try select(self.context);
                const state = self.state.get() orelse return error.Disposed;
                try state.update(tag, self.context, render);
            }
        };
        try blockEffect(owner, Effect{ .state = cell, .context = context }, Effect.run);
    }

    fn retireActive(self: *IfBlock) !void {
        const old = self.active;
        self.active = null;
        self.tag = null;
        if (old) |range| try range.retire();
    }

    fn update(self: *IfBlock, tag: ?usize, context: anytype, comptime render: anytype) !void {
        if (self.tag == tag) return;
        const owner = self.owner;
        const anchor = self.anchor;
        if (anchor.doc.stopped) return error.DocumentStopped;
        const Stage = struct {
            context: @TypeOf(context),
            arm: usize,

            fn run(stage: @This(), at: Mount) anyerror!void {
                return render(stage.context, stage.arm, at);
            }
        };
        var staged_owner: ?g.Owner = null;
        errdefer if (staged_owner) |staged| staged.deinit();
        const next = if (tag) |arm| range: {
            const range = try Range.new(owner, anchor.doc);
            staged_owner = range.owner;
            try mountUntracked(range.mountPoint(), Stage{ .context = context, .arm = arm }, Stage.run);
            if (!owner.isActive()) return error.Disposed;
            break :range range;
        } else null;
        const parent = (try anchor.doc.getParent(anchor.node)) orelse return error.DetachedNode;
        const replacing = self.active != null;
        try self.retireActive();
        if (!owner.isActive()) return error.Disposed;
        if (next) |range| range.place(parent, anchor.node) catch |err| {
            // An old arm has already been retired. Stop before a partial view is committed.
            if (replacing) anchor.doc.stop(err);
            return err;
        };
        self.active = next;
        self.tag = tag;
    }
};

/// Reconciles keyed sibling ranges while keeping their owners and native identities.
pub fn EachBlock(comptime Key: type, comptime Value: type) type {
    const string_key = Key == []const u8;
    return struct {
        const Self = @This();
        const Map = if (string_key) std.StringHashMapUnmanaged(*RowState) else std.AutoHashMapUnmanaged(Key, *RowState);
        const KeySet = if (string_key) std.StringHashMapUnmanaged(void) else std.AutoHashMapUnmanaged(Key, void);
        const Publication = struct { entries: []const Entry, desired: []*RowState };
        const OwnedKey = struct {
            allocator: std.mem.Allocator,
            bytes: []u8,

            fn release(self: @This()) void {
                self.allocator.free(self.bytes);
            }
        };

        pub const Entry = struct { key: Key, value: Value };
        pub const Row = struct {
            key: Key,
            value: g.ReadSignal(Value),
            index: g.ReadSignal(usize),
        };

        const RowState = struct {
            key: Key,
            range: *Range,
            value: g.RwSignal(Value),
            index: g.RwSignal(usize),
            prev: ?*RowState = null,
            next: ?*RowState = null,

            fn handles(self: RowState) Row {
                return .{ .key = self.key, .value = self.value.split()[0], .index = self.index.split()[0] };
            }
        };

        owner: g.Owner,
        anchor: Anchor,
        rows: Map = .empty,
        first: ?*RowState = null,
        last: ?*RowState = null,
        fallback: ?*Range = null,

        fn drop(self: *Self) void {
            self.rows.deinit(self.owner.rt.allocator);
        }

        /// collect(context, scratch) returns an ordered snapshot. Copy borrowed
        /// keys into scratch and release model guards before returning. Value
        /// is copied into a row signal, so any pointees must outlive that copy.
        /// render(context, row, at) mounts a row. render_empty may be null.
        pub fn mount(
            at: Mount,
            context: anytype,
            comptime collect: anytype,
            comptime render: anytype,
            comptime render_empty: ?*const fn (@TypeOf(context), Mount) anyerror!void,
        ) !void {
            const owner = try at.owner.child();
            errdefer owner.deinit();
            const anchor = try Anchor.create(owner, at);
            const cell = try g.ArenaItem(Self).newWithDrop(owner, .{ .owner = owner, .anchor = anchor }, drop);
            const Effect = struct {
                state: g.ArenaItem(Self),
                owner: g.Owner,
                context: @TypeOf(context),

                fn run(self: @This()) anyerror!void {
                    var scratch = std.heap.ArenaAllocator.init(self.owner.rt.allocator);
                    defer scratch.deinit();
                    const entries: []const Entry = try collect(self.context, scratch.allocator());
                    const state = self.state.get() orelse return error.Disposed;
                    try state.update(entries, scratch.allocator(), self.context, render, render_empty);
                }
            };
            try blockEffect(owner, Effect{ .state = cell, .owner = owner, .context = context }, Effect.run);
        }

        fn newRow(self: *Self, entry: Entry, index: usize, context: anytype, comptime render: anytype) !*RowState {
            const range = try Range.new(self.owner, self.anchor.doc);
            const owner = range.owner;
            errdefer owner.deinit();
            const key = if (string_key) key: {
                const allocator = owner.rt.allocator;
                const bytes = try allocator.dupe(u8, entry.key);
                errdefer allocator.free(bytes);
                try owner.onCleanup(OwnedKey{ .allocator = allocator, .bytes = bytes }, OwnedKey.release);
                break :key bytes;
            } else entry.key;
            const item = try g.ArenaItem(RowState).new(owner, .{
                .key = key,
                .range = range,
                .value = try g.RwSignal(Value).new(owner, entry.value),
                .index = try g.RwSignal(usize).new(owner, index),
            });
            const row = item.get().?;
            const Stage = struct {
                context: @TypeOf(context),
                row: Row,

                fn run(stage: @This(), at: Mount) anyerror!void {
                    return render(stage.context, stage.row, at);
                }
            };
            try mountUntracked(range.mountPoint(), Stage{ .context = context, .row = row.handles() }, Stage.run);
            return row;
        }

        fn unlink(self: *Self, row: *RowState) void {
            if (row.prev) |prev| prev.next = row.next else self.first = row.next;
            if (row.next) |next| next.prev = row.prev else self.last = row.prev;
        }

        fn link(self: *Self, row: *RowState, before: ?*RowState) void {
            row.next = before;
            row.prev = if (before) |next| next.prev else self.last;
            if (row.prev) |prev| prev.next = row else self.first = row;
            if (before) |next| next.prev = row else self.last = row;
        }

        fn move(self: *Self, row: *RowState, parent: Node, before: ?*RowState) !void {
            if (row.next == before) return;
            try row.range.move(parent, self.destination(before));
            self.unlink(row);
            self.link(row, before);
        }

        fn destination(self: Self, before: ?*RowState) Node {
            return if (before) |row| row.range.first.? else self.anchor.node;
        }

        fn update(
            self: *Self,
            entries: []const Entry,
            scratch: std.mem.Allocator,
            context: anytype,
            comptime render: anytype,
            comptime render_empty: ?*const fn (@TypeOf(context), Mount) anyerror!void,
        ) !void {
            const owner = self.owner;
            const doc = self.anchor.doc;
            if (doc.stopped) return error.DocumentStopped;
            var wanted: KeySet = .empty;
            for (entries) |entry| {
                const slot = try wanted.getOrPut(scratch, entry.key);
                if (slot.found_existing) return error.DuplicateKey;
            }
            const desired = try scratch.alloc(*RowState, entries.len);
            const staged = try scratch.alloc(g.Owner, entries.len);
            var staged_len: usize = 0;
            errdefer for (staged[0..staged_len]) |row_owner| row_owner.deinit();

            var seen: std.AutoHashMapUnmanaged(*RowState, void) = .empty;
            try seen.ensureTotalCapacity(scratch, self.rows.count());
            var stashed: std.ArrayList(*RowState) = .empty;
            try stashed.ensureTotalCapacity(scratch, self.rows.count());
            var matched: std.ArrayList(*RowState) = .empty;
            try matched.ensureTotalCapacity(scratch, entries.len);
            try self.rows.ensureTotalCapacity(owner.rt.allocator, @intCast(@max(self.rows.count(), entries.len)));

            for (entries, desired, 0..) |entry, *slot, index| {
                if (self.rows.get(entry.key)) |row| {
                    slot.* = row;
                } else {
                    const row = try self.newRow(entry, index, context, render);
                    slot.* = row;
                    staged[staged_len] = row.range.owner;
                    staged_len += 1;
                }
            }
            var empty_owner: ?g.Owner = null;
            errdefer if (empty_owner) |scope| scope.deinit();
            const next_fallback = if (comptime render_empty != null) fallback: {
                if (entries.len != 0) break :fallback null;
                if (self.fallback) |current| break :fallback current;
                const range = try Range.new(owner, doc);
                empty_owner = range.owner;
                try mountUntracked(range.mountPoint(), context, render_empty.?);
                break :fallback range;
            } else null;

            const parent = (try doc.getParent(self.anchor.node)) orelse return error.DetachedNode;
            self.reconcile(desired, &wanted, next_fallback, parent, &seen, &stashed, &matched) catch |err| {
                if (owner.isActive()) doc.stop(err);
                return err;
            };
            staged_len = 0;
            empty_owner = null;
            try owner.rt.batch(Publication{ .entries = entries, .desired = desired }, publish);
        }

        fn reconcile(
            self: *Self,
            desired: []*RowState,
            wanted: *const KeySet,
            next_fallback: ?*Range,
            parent: Node,
            seen: *std.AutoHashMapUnmanaged(*RowState, void),
            stashed: *std.ArrayList(*RowState),
            matched: *std.ArrayList(*RowState),
        ) !void {
            const owner = self.owner;
            if (self.fallback != next_fallback) {
                const old = self.fallback;
                self.fallback = null;
                if (old) |range| try range.retire();
                if (!owner.isActive()) return error.Disposed;
            }
            var cursor = self.first;
            while (cursor) |row| {
                cursor = row.next;
                if (!wanted.contains(row.key)) {
                    self.unlink(row);
                    _ = self.rows.remove(row.key);
                    try row.range.retire();
                    if (!owner.isActive()) return error.Disposed;
                }
            }
            if (next_fallback != self.fallback) {
                if (next_fallback) |range| try range.place(parent, self.anchor.node);
                self.fallback = next_fallback;
            }

            // Svelte moves the matched run forward only if it is shorter.
            // A tie moves the skipped row back to the current cursor.
            cursor = self.first;
            var index: usize = 0;
            while (index < desired.len) {
                const row = desired[index];
                if (row.range.fragment != null) {
                    try row.range.place(parent, self.destination(cursor));
                    self.link(row, cursor);
                    self.rows.putAssumeCapacity(row.key, row);
                    matched.clearRetainingCapacity();
                    stashed.clearRetainingCapacity();
                } else if (row != cursor and seen.contains(row)) {
                    if (matched.items.len < stashed.items.len) {
                        const start = stashed.items[0];
                        for (matched.items) |item| try self.move(item, parent, start);
                        for (stashed.items) |item| _ = seen.remove(item);
                        cursor = start;
                        matched.clearRetainingCapacity();
                        stashed.clearRetainingCapacity();
                        continue;
                    }
                    try self.move(row, parent, cursor);
                    _ = seen.remove(row);
                } else {
                    if (row != cursor) {
                        matched.clearRetainingCapacity();
                        stashed.clearRetainingCapacity();
                        while (cursor != row) {
                            const skipped = cursor orelse return error.InvalidRange;
                            seen.putAssumeCapacity(skipped, {});
                            stashed.appendAssumeCapacity(skipped);
                            cursor = skipped.next;
                        }
                    }
                    matched.appendAssumeCapacity(row);
                    cursor = row.next;
                }
                index += 1;
            }
            std.debug.assert(self.rows.count() == desired.len);
        }

        fn publish(input: Publication) !void {
            for (input.entries, input.desired, 0..) |entry, row, index| {
                if (!std.meta.eql(try row.value.getUntracked(), entry.value)) try row.value.set(entry.value);
                if (try row.index.getUntracked() != index) try row.index.set(index);
            }
        }
    };
}

/// A boolean signal or store field supplies read, readUntracked and set.
pub fn bindChecked(owner: g.Owner, doc: *Document, node: Node, target: anytype) !void {
    try bind(.checked, owner, doc, node, target);
}

/// Text targets expose read and readUntracked guards over a value with slice().
/// Vec targets use set(V). A custom target can implement setSlice(bytes) to
/// copy, validate, or normalize input. Drop-owned signals can instead use a
/// value with fromSlice(allocator, bytes) and deinit, installed via newWithDrop.
pub fn bindValue(owner: g.Owner, doc: *Document, node: Node, target: anytype) !void {
    try bind(.value, owner, doc, node, target);
}

fn bind(comptime attr: ui.Attribute, owner: g.Owner, doc: *Document, node: Node, target: anytype) !void {
    const Value = ui.AttributeValue(attr);
    const Context = struct {
        owner: g.Owner,
        doc: *Document,
        node: Node,
        target: @TypeOf(target),

        fn view(value: anytype) Value {
            return if (attr == .checked) value.* else value.slice();
        }

        fn equal(a: Value, b: Value) bool {
            return if (attr == .checked) a == b else std.mem.eql(u8, a, b);
        }

        fn render(self: @This()) anyerror!void {
            var guard = self.target.read() catch |err| switch (@as(anyerror, err)) {
                error.Absent, error.Disposed => return,
                else => return err,
            };
            defer guard.deinit();
            try self.doc.setAttribute(self.node, attr, view(guard.value));
        }

        fn matches(self: @This(), observed: Value) !bool {
            var guard = try self.target.readUntracked();
            defer guard.deinit();
            return equal(view(guard.value), observed);
        }

        fn update(self: @This(), observed: Value) !void {
            if (attr == .checked) return self.target.set(observed);
            const Target = switch (@typeInfo(@TypeOf(target))) {
                .pointer => |ptr| ptr.child,
                else => @TypeOf(target),
            };
            if (@hasDecl(Target, "setSlice")) return self.target.setSlice(observed);
            const read_result = @typeInfo(@TypeOf(Target.read)).@"fn".return_type.?;
            const Guard = @typeInfo(read_result).error_union.payload;
            const Text = @typeInfo(@FieldType(Guard, "value")).pointer.child;
            if (@hasDecl(Text, "store_vec") and Text.Element == u8) {
                var value: Text = .{};
                for (observed) |byte| try value.append(byte);
                return self.target.set(value);
            }

            // Transfer ownership once the write guard has been acquired.
            // A fallible commit can report an observer error after transfer.
            var replacement = try Text.fromSlice(self.owner.rt.allocator, observed);
            var guard = self.target.write() catch |err| {
                replacement.deinit();
                return err;
            };
            defer guard.deinit();
            guard.replace(replacement);
            try guard.commit();
        }

        fn restore(self: @This()) !void {
            var guard = self.target.readUntracked() catch |err| switch (@as(anyerror, err)) {
                error.Absent, error.Disposed => return,
                else => return err,
            };
            defer guard.deinit();
            try self.doc.setAttribute(self.node, attr, view(guard.value));
        }

        fn event(self: @This(), _: *Document, input: ui.Event) anyerror!void {
            if (input.target != self.node) return;
            const observed = if (attr == .checked) input.data.toggle else input.data.edit;
            const same = self.matches(observed) catch |err| switch (@as(anyerror, err)) {
                error.Absent, error.Disposed => return,
                else => return err,
            };
            // Document already adopted the native edit before delivery.
            if (!same) self.update(observed) catch |err| {
                // A setter can fail before or after publication. Re-read the live model first.
                if (self.owner.isActive()) try self.restore();
                switch (@as(anyerror, err)) {
                    error.NoSpaceLeft, error.BindingRejected, error.Absent, error.Disposed => return,
                    else => return err,
                }
            };
            // Validation may leave the model unchanged and schedule no effect.
            if (self.owner.isActive()) try self.restore();
        }
    };

    const binding = try owner.child();
    errdefer binding.deinit();
    const context: Context = .{ .owner = binding, .doc = doc, .node = node, .target = target };
    try listen(binding, doc, node, if (attr == .checked) .toggle else .edit, context, Context.event);
    _ = try g.RenderEffect.new(binding, context, Context.render);
}
