//! Owns the lifecycle of generated .zui template mounts in a native Document.
const std = @import("std");
const g = @import("reactive_graph");
const ui = @import("z_kit").native;

pub const Document = ui.Document;
pub const Node = ui.Node;

/// Fill defaults after the caller assigns supplied props. Return missing
/// required names in declaration order for a diagnostic at the component tag.
pub inline fn finishProps(comptime P: type, args: *P, comptime sources: []const type) ?[]const u8 {
    const fields = @typeInfo(P).@"struct";
    comptime var missing: ?[]const u8 = null;
    inline for (fields.field_names, fields.field_attrs, fields.field_types) |name, attrs, T| {
        inline for (sources) |S| {
            if (@hasField(S, name)) break;
        } else {
            if (comptime attrs.defaultValue(T)) |value| {
                @field(args.*, name) = value;
            } else {
                missing = if (missing) |names| names ++ ", " ++ name else name;
            }
        }
    }
    return missing;
}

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

/// Pair tracked reads with an Owner-scoped setter callback.
pub fn Bound(comptime T: type) type {
    return struct {
        const Self = @This();

        source: union(enum) { signal: g.ReadSignal(T), memo: g.Memo(T) },
        sink: Callback(T),

        pub fn fromSignal(signal: g.ReadSignal(T), sink: Callback(T)) Self {
            return .{ .source = .{ .signal = signal }, .sink = sink };
        }

        pub fn fromMemo(memo: g.Memo(T), sink: Callback(T)) Self {
            return .{ .source = .{ .memo = memo }, .sink = sink };
        }

        pub fn get(self: Self) !T {
            return switch (self.source) {
                inline else => |source| source.get(),
            };
        }

        pub fn getUntracked(self: Self) !T {
            return switch (self.source) {
                inline else => |source| source.getUntracked(),
            };
        }

        pub fn set(self: Self, value: T) !void {
            try self.sink.call(value);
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

/// Copy-valued targets supply get, getUntracked and set. Guard-based targets
/// can supply read and readUntracked in place of the two getters.
pub fn bindChecked(owner: g.Owner, doc: *Document, node: Node, target: anytype) !void {
    try bindCopy(.checked, owner, doc, node, target, {}, null);
}

pub fn bindOpen(owner: g.Owner, doc: *Document, node: Node, target: anytype) !void {
    try bindCopy(.open, owner, doc, node, target, {}, null);
}

pub fn bindPosition(owner: g.Owner, doc: *Document, node: Node, target: anytype) !void {
    try bindCopy(.position, owner, doc, node, target, {}, null);
}

pub fn bindSelectedIndex(owner: g.Owner, doc: *Document, node: Node, target: anytype) !void {
    try bindCopy(.selected_index, owner, doc, node, target, {}, null);
}

pub fn bindAmount(owner: g.Owner, doc: *Document, node: Node, target: anytype) !void {
    try bindCopy(.amount, owner, doc, node, target, {}, null);
}

/// Let generated callers report scalar binding errors at the target expression.
pub fn scalarBindError(comptime Target: type, comptime attr: ui.Attribute) ?[]const u8 {
    const prefix = "bind:" ++ @tagName(attr);
    const invalid = prefix ++ " requires a writable handle";
    const setter = bindingMethod(Target, "set", 2) orelse return invalid;
    const Handle = targetType(Target);
    const getters = hasBindingGetters(Handle);
    const Found = bindingReadValue(Target, if (getters) "get" else "read", getters) orelse return invalid;
    const Untracked = bindingReadValue(Target, if (getters) "getUntracked" else "readUntracked", getters) orelse return invalid;
    if (Found != Untracked or setter.param_types[1] != Found or bindingPayload(setter.return_type) != void)
        return invalid;

    // Read-only and write-only graph handles expose the same declarations.
    // Their direction is enforced inside the methods.
    if (Handle == g.ReadSignal(Found) or Handle == g.ArcReadSignal(Found) or
        Handle == g.Memo(Found) or Handle == g.ArcMemo(Found) or
        Handle == g.WriteSignal(Found) or Handle == g.ArcWriteSignal(Found) or
        Handle == g.Trigger or Handle == g.ArcTrigger)
        return invalid;

    const Expected = ui.AttributeValue(attr);
    return if (Found == Expected) null else prefix ++ " needs a " ++ @typeName(Expected) ++ " target, found " ++ @typeName(Found);
}

/// The model selects every option whose live choice equals its value.
pub fn bindGroup(owner: g.Owner, doc: *Document, node: Node, target: anytype, context: anytype, comptime eval_choice: anytype) !void {
    comptime if (groupTargetHasPointers(@TypeOf(target)))
        @compileError("bind:group requires a value type without pointers");
    try bindCopy(.checked, owner, doc, node, target, context, eval_choice);
}

/// Generated callers use this check to anchor the diagnostic at the binding.
pub fn groupTargetHasPointers(comptime Target: type) bool {
    return containsPointer(bindingValue(Target));
}

fn containsPointer(comptime T: type) bool {
    switch (@typeInfo(T)) {
        .pointer => return true,
        .optional => |info| return containsPointer(info.child),
        .array => |info| return containsPointer(info.child),
        .vector => |info| return containsPointer(info.child),
        .error_union => |info| return containsPointer(info.payload),
        .@"struct" => |info| for (info.field_types) |Field| {
            if (containsPointer(Field)) return true;
        },
        .@"union" => |info| for (info.field_types) |Field| {
            if (containsPointer(Field)) return true;
        },
        else => {},
    }
    return false;
}

fn targetType(comptime T: type) type {
    return switch (@typeInfo(T)) {
        .pointer => |ptr| ptr.child,
        else => T,
    };
}

fn hasBindingGetters(comptime Target: type) bool {
    return @hasDecl(Target, "get") and @hasDecl(Target, "getUntracked");
}

fn bindingMethod(comptime Receiver: type, comptime name: []const u8, comptime arity: usize) ?std.lang.Type.Fn {
    if (!std.meta.hasMethod(Receiver, name)) return null;
    const Target = targetType(Receiver);
    const method = @typeInfo(@TypeOf(@field(Target, name))).@"fn";
    if (method.is_generic or method.attrs.varargs or method.param_types.len != arity) return null;
    const Self = method.param_types[0] orelse return null;
    if (Self != Receiver and Self != Target and Self != *const Target) return null;
    return method;
}

fn bindingPayload(comptime Result: ?type) ?type {
    return switch (@typeInfo(Result orelse return null)) {
        .error_union => |info| info.payload,
        else => null,
    };
}

fn bindingReadValue(comptime Target: type, comptime name: []const u8, comptime getter: bool) ?type {
    const method = bindingMethod(Target, name, 1) orelse return null;
    const Payload = bindingPayload(method.return_type) orelse return null;
    if (getter) return Payload;

    switch (@typeInfo(Payload)) {
        .@"struct", .@"union" => {},
        else => return null,
    }
    if (!@hasField(Payload, "value")) return null;
    const deinit = bindingMethod(*Payload, "deinit", 1) orelse return null;
    if (deinit.return_type != void) return null;
    return switch (@typeInfo(@FieldType(Payload, "value"))) {
        .pointer => |ptr| if (ptr.size == .one) ptr.child else null,
        else => null,
    };
}

fn bindingValue(comptime T: type) type {
    const Target = targetType(T);
    if (comptime hasBindingGetters(Target)) {
        return @typeInfo(@typeInfo(@TypeOf(Target.get)).@"fn".return_type.?).error_union.payload;
    }
    const Result = @typeInfo(@TypeOf(Target.read)).@"fn".return_type.?;
    const Guard = @typeInfo(Result).error_union.payload;
    return @typeInfo(@FieldType(Guard, "value")).pointer.child;
}

fn readBinding(comptime V: type, target: anytype, comptime tracked: bool) anyerror!V {
    if (comptime hasBindingGetters(targetType(@TypeOf(target)))) {
        return if (tracked) target.get() else target.getUntracked();
    }
    var guard = try if (tracked) target.read() else target.readUntracked();
    defer guard.deinit();
    return guard.value.*;
}

fn bindCopy(comptime attr: ui.Attribute, owner: g.Owner, doc: *Document, node: Node, target: anytype, choice_context: anytype, comptime eval_choice: anytype) !void {
    const grouped = @TypeOf(eval_choice) != @TypeOf(null);
    const V = if (grouped) bindingValue(@TypeOf(target)) else ui.AttributeValue(attr);
    const Context = struct {
        owner: g.Owner,
        doc: *Document,
        node: Node,
        target: @TypeOf(target),
        choice_context: @TypeOf(choice_context),

        fn projection(self: @This(), comptime tracked: bool) anyerror!ui.AttributeValue(attr) {
            const choice = if (grouped) try eval_choice(self.choice_context, V, tracked) else {};
            const current = try readBinding(V, self.target, tracked);
            return if (grouped) std.meta.eql(current, choice) else current;
        }

        fn project(self: @This(), comptime tracked: bool) !void {
            const value = self.projection(tracked) catch |err| switch (err) {
                error.Absent, error.Disposed => return,
                else => return err,
            };
            self.doc.setAttribute(self.node, attr, value) catch |err| {
                // A setter can destroy the node while the binding Owner survives.
                if (!tracked and err == error.StaleNode) return;
                return err;
            };
        }

        fn render(self: @This()) anyerror!void {
            try self.project(true);
        }

        fn observed(self: @This(), input: ui.Event) anyerror!?V {
            if (grouped) {
                if (!input.data.toggle) return null;
                return @as(V, try eval_choice(self.choice_context, V, false));
            }
            return switch (attr) {
                .checked, .open => input.data.toggle,
                .position, .selected_index => input.data.change.index,
                .amount => input.data.change.amount,
                else => unreachable,
            };
        }

        fn event(self: @This(), _: *Document, input: ui.Event) anyerror!void {
            if (input.target != self.node) return;
            const observed_value = self.observed(input) catch |err| switch (err) {
                error.Absent, error.Disposed => return,
                else => return err,
            };
            var write_error: ?anyerror = null;
            if (observed_value) |value| {
                const current = readBinding(V, self.target, false) catch |err| switch (err) {
                    error.Absent, error.Disposed => return,
                    else => return err,
                };
                if (!std.meta.eql(current, value)) self.target.set(value) catch |err| {
                    write_error = err;
                };
            }

            // Document already adopted the input. A no-op, a veto, or a
            // normalized write may leave no scheduled effect to correct it.
            if (self.owner.isActive()) try self.project(false);
            if (write_error) |err| switch (err) {
                error.BindingRejected, error.Absent, error.Disposed => {},
                error.NoSpaceLeft => if (attr != .checked or grouped) return err,
                else => return err,
            };
        }
    };

    const binding = try owner.child();
    errdefer binding.deinit();
    const context: Context = .{
        .owner = binding,
        .doc = doc,
        .node = node,
        .target = target,
        .choice_context = choice_context,
    };
    const kind: ui.events.Kind = if (attr == .checked or attr == .open) .toggle else .change;
    try listen(binding, doc, node, kind, context, Context.event);
    _ = try g.RenderEffect.new(binding, context, Context.render);
}

/// Text targets expose read and readUntracked guards over a value with slice().
/// Vec targets use set(V). A custom target can implement setSlice(bytes) to
/// copy, validate, or normalize input. Drop-owned signals can instead use a
/// value with fromSlice(allocator, bytes) and deinit, installed via newWithDrop.
pub fn bindValue(owner: g.Owner, doc: *Document, node: Node, target: anytype) !void {
    const Context = struct {
        owner: g.Owner,
        doc: *Document,
        node: Node,
        target: @TypeOf(target),

        fn render(self: @This()) anyerror!void {
            var guard = self.target.read() catch |err| switch (@as(anyerror, err)) {
                error.Absent, error.Disposed => return,
                else => return err,
            };
            defer guard.deinit();
            try self.doc.setAttribute(self.node, .value, guard.value.slice());
        }

        fn matches(self: @This(), observed: []const u8) !bool {
            var guard = try self.target.readUntracked();
            defer guard.deinit();
            return std.mem.eql(u8, guard.value.slice(), observed);
        }

        fn update(self: @This(), observed: []const u8) !void {
            const Target = targetType(@TypeOf(target));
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
            try self.doc.setAttribute(self.node, .value, guard.value.slice());
        }

        fn event(self: @This(), _: *Document, input: ui.Event) anyerror!void {
            if (input.target != self.node) return;
            const observed = input.data.edit;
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
    try listen(binding, doc, node, .edit, context, Context.event);
    _ = try g.RenderEffect.new(binding, context, Context.render);
}

test "finishProps fills only absent defaults and lists all missing required fields" {
    const Props = struct {
        title: []const u8,
        count: u32 = 3,
        omitted: ?u32 = null,
        fallback: ?u32 = 5,
        id: u32,
    };
    const Partial = struct { title: []const u8, count: u32 };
    const Explicit = struct { count: void, id: void };

    var args: Props = undefined;
    args.title = "from spread";
    args.count = 13;
    args.id = 6;
    try std.testing.expectEqual(null, finishProps(Props, &args, &.{ Partial, @TypeOf(.{}), Explicit }));
    try std.testing.expectEqual(Props{ .title = "from spread", .count = 13, .id = 6 }, args);

    args = undefined;
    try std.testing.expectEqualStrings("title, id", finishProps(Props, &args, &.{}).?);
    try std.testing.expectEqual(@as(u32, 3), args.count);
    try std.testing.expectEqual(null, args.omitted);
    try std.testing.expectEqual(@as(?u32, 5), args.fallback);
    args.title = "supplied";
    try std.testing.expectEqualStrings("id", finishProps(Props, &args, &.{@TypeOf(.{ .title = {} })}).?);

    args = .{ .title = "full spread", .id = 17, .fallback = null };
    try std.testing.expectEqual(null, finishProps(Props, &args, &.{Props}));
    try std.testing.expectEqual(null, args.fallback);
}

const BindingFixture = struct {
    rt: g.Runtime,
    doc: Document,
    owner: g.Owner,
    root: Node,

    fn init(self: *BindingFixture, allocator: std.mem.Allocator, root_element: ui.Element) !void {
        self.rt = .init(allocator);
        errdefer self.rt.deinit();
        self.doc = .init(allocator);
        errdefer self.doc.deinit();
        self.doc.hooks = hooks(&self.rt);
        self.owner = try g.Owner.new(&self.rt);
        errdefer self.owner.deinit();
        self.root = try self.doc.createElement(root_element);
        try self.doc.mount(self.root);
    }

    fn deinit(self: *BindingFixture) void {
        self.owner.deinit();
        self.doc.deinit();
        self.rt.deinit();
    }

    fn at(self: *BindingFixture) Mount {
        return .{ .doc = &self.doc, .owner = self.owner, .parent = self.root };
    }

    fn add(self: *BindingFixture, parent: Node, element: ui.Element) !Node {
        const node = try self.doc.createElement(element);
        try (Mount{ .doc = &self.doc, .owner = self.owner, .parent = parent }).insert(node);
        return node;
    }

    fn send(self: *BindingFixture, node: Node, data: ui.events.Data) !void {
        try self.doc.dispatch(try self.doc.inputFor(node, data));
    }

    fn close(self: *BindingFixture) !void {
        self.owner.deinit();
        if (self.doc.failure) |err| return err;
        try settle(&self.rt);
        try std.testing.expectEqual(0, self.rt.stats.owners);
        try std.testing.expectEqual(0, self.rt.stats.nodes);
        try std.testing.expectEqual(0, self.rt.stats.effects);
        try std.testing.expectEqual(0, self.rt.stats.tasks);
        try std.testing.expectEqual(0, self.rt.stats.guards);
    }
};

fn exerciseBound(allocator: std.mem.Allocator) !void {
    var f: BindingFixture = undefined;
    try f.init(allocator, .column);
    defer f.deinit();

    const value = try g.RwSignal(f64).new(f.owner, 2);
    const author = try f.owner.child();
    const signal_bind = Bound(f64).fromSignal(value.split()[0], try Callback(f64).init(author, value, g.RwSignal(f64).set));
    const Convert = struct {
        fn double(signal: g.RwSignal(f64)) !f64 {
            return 2 * try signal.get();
        }

        fn halve(signal: g.RwSignal(f64), next: f64) !void {
            try signal.set(next / 2);
        }
    };
    const memo = try g.Memo(f64).new(f.owner, value, Convert.double);
    const memo_bind = Bound(f64).fromMemo(memo, try Callback(f64).init(author, value, Convert.halve));
    const signal_node = try f.add(f.root, .number);
    const memo_node = try f.add(f.root, .number);
    try bindAmount(f.owner, &f.doc, signal_node, signal_bind);
    try bindAmount(f.owner, &f.doc, memo_node, memo_bind);
    try f.doc.commit();

    try std.testing.expectEqual(2, try signal_bind.get());
    try std.testing.expectEqual(4, try memo_bind.get());
    try f.send(memo_node, .{ .change = .{ .amount = 12 } });
    try std.testing.expectEqual(6, try signal_bind.getUntracked());
    try std.testing.expectEqual(6, (try f.doc.getAttribute(signal_node, .amount)).?);
    try f.send(signal_node, .{ .change = .{ .amount = 9 } });
    try std.testing.expectEqual(18, try memo_bind.getUntracked());
    try std.testing.expectEqual(18, (try f.doc.getAttribute(memo_node, .amount)).?);

    author.deinit();
    try std.testing.expectError(error.Disposed, signal_bind.set(0));
    try std.testing.expectError(error.Disposed, memo_bind.set(0));
    try f.send(memo_node, .{ .change = .{ .amount = 8 } });
    try std.testing.expectEqual(18, (try f.doc.getAttribute(memo_node, .amount)).?);
    try f.close();
    try std.testing.expectError(error.Disposed, signal_bind.get());
    try std.testing.expectError(error.Disposed, memo_bind.getUntracked());
}

test "Bound pairs ReadSignal and Memo updates with a copyable callback" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, exerciseBound, .{});
}

fn exerciseClosingPopover(allocator: std.mem.Allocator) !void {
    var f: BindingFixture = undefined;
    try f.init(allocator, .column);
    defer f.deinit();

    const Popover = struct {
        open: g.RwSignal(bool),
        node: Node = undefined,

        fn select(self: *@This()) !?usize {
            return if (try self.open.get()) 0 else null;
        }

        fn render(self: *@This(), _: usize, at: Mount) !void {
            self.node = try at.doc.createElement(.popover);
            try at.insert(self.node);
            try bindOpen(at.owner, at.doc, self.node, self.open);
        }
    };
    var popup: Popover = .{ .open = try g.RwSignal(bool).new(f.owner, true) };
    try IfBlock.mount(f.at(), &popup, Popover.select, Popover.render);
    try f.doc.commit();
    try std.testing.expectEqual(true, (try f.doc.getAttribute(popup.node, .open)).?);
    try f.send(popup.node, .{ .toggle = false });
    try std.testing.expectEqual(false, try popup.open.getUntracked());
    try std.testing.expectError(error.StaleNode, f.doc.getAttribute(popup.node, .open));
    try std.testing.expect(!f.doc.stopped);
    try f.close();
}

test "a bindOpen popover can close its own if arm" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, exerciseClosingPopover, .{});
}

test "bindOpen ignores child toggles and respects window model changes" {
    var f: BindingFixture = undefined;
    try f.init(std.testing.allocator, .window);
    defer f.deinit();

    const open = try g.RwSignal(bool).new(f.owner, true);
    const child = try f.add(f.root, .checkbox);
    try bindOpen(f.owner, &f.doc, f.root, open);
    try f.doc.commit();
    try f.send(child, .{ .toggle = false });
    try std.testing.expectEqual(true, try open.getUntracked());
    try std.testing.expectEqual(true, (try f.doc.getAttribute(f.root, .open)).?);
    try f.send(f.root, .{ .toggle = false });
    try std.testing.expectEqual(false, try open.getUntracked());
    try open.set(true);
    try settle(&f.rt);
    try std.testing.expectEqual(true, (try f.doc.getAttribute(f.root, .open)).?);
}

fn exerciseScalars(allocator: std.mem.Allocator) !void {
    const stores = @import("reactive_stores");
    var f: BindingFixture = undefined;
    try f.init(allocator, .column);
    defer f.deinit();

    const position = try g.RwSignal(u32).new(f.owner, 160);
    const split = try f.add(f.root, .split);
    try bindPosition(f.owner, &f.doc, split, position);
    const select = try f.add(split, .select);
    const store = try stores.Store(struct { index: u32 }).new(f.owner, .{ .index = 1 });
    const index = store.field(.index);
    try bindSelectedIndex(f.owner, &f.doc, select, index);
    const number = try f.add(split, .number);
    const Amount = struct {
        value: g.RwSignal(f64),
        calls: usize = 0,

        pub fn get(self: *const @This()) !f64 {
            return self.value.get();
        }

        pub fn getUntracked(self: *const @This()) !f64 {
            return self.value.getUntracked();
        }

        pub fn set(self: *@This(), observed: f64) !void {
            self.calls += 1;
            if (observed < 0) return error.BindingRejected;
            if (observed == 9) {
                try self.value.set(4);
                return error.TestObserverFailed;
            }
            try self.value.set(@min(observed, 5));
        }
    };
    try std.testing.expectEqual(null, comptime scalarBindError(*Amount, .amount));
    var amount: Amount = .{ .value = try g.RwSignal(f64).new(f.owner, 5) };
    try bindAmount(f.owner, &f.doc, number, &amount);
    try f.doc.commit();

    try std.testing.expectEqual(160, (try f.doc.getAttribute(split, .position)).?);
    try std.testing.expectEqual(1, (try f.doc.getAttribute(select, .selected_index)).?);
    try std.testing.expectEqual(5, (try f.doc.getAttribute(number, .amount)).?);
    try f.send(split, .{ .change = .{ .index = 240 } });
    try f.send(select, .{ .change = .{ .index = 2 } });
    try f.send(number, .{ .change = .{ .amount = 5 } });
    try std.testing.expectEqual(0, amount.calls);
    try f.send(number, .{ .change = .{ .amount = 7 } });
    try f.send(number, .{ .change = .{ .amount = -1 } });
    try std.testing.expectEqual(2, amount.calls);
    try std.testing.expectEqual(240, try position.getUntracked());
    try std.testing.expectEqual(2, try index.getUntracked());
    try std.testing.expectEqual(5, try amount.getUntracked());
    try std.testing.expectEqual(5, (try f.doc.getAttribute(number, .amount)).?);
    try f.send(number, .{ .change = .{ .amount = 2.5 } });
    try std.testing.expectEqual(2.5, try amount.getUntracked());
    try position.set(320);
    try index.set(0);
    try amount.value.set(3);
    try settle(&f.rt);
    try std.testing.expectEqual(320, (try f.doc.getAttribute(split, .position)).?);
    try std.testing.expectEqual(0, (try f.doc.getAttribute(select, .selected_index)).?);
    try std.testing.expectEqual(3, (try f.doc.getAttribute(number, .amount)).?);

    if (f.send(number, .{ .change = .{ .amount = 9 } })) |_| {
        return error.TestExpectedError;
    } else |err| {
        if (err != error.TestObserverFailed) return err;
    }
    try std.testing.expectEqual(4, (try f.doc.getAttribute(number, .amount)).?);
}

test "scalar bindings project both ways and restore validated amounts" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, exerciseScalars, .{});
}

test "scalar binding diagnostics distinguish wrong value types and unwritable handles" {
    const stores = @import("reactive_stores");
    try std.testing.expectEqualStrings("bind:amount needs a f64 target, found f32", comptime scalarBindError(g.RwSignal(f32), .amount).?);
    try std.testing.expectEqualStrings("bind:open requires a writable handle", comptime scalarBindError(g.ReadSignal(bool), .open).?);
    try std.testing.expectEqualStrings("bind:open requires a writable handle", comptime scalarBindError(g.WriteSignal(bool), .open).?);
    try std.testing.expectEqualStrings("bind:open requires a writable handle", comptime scalarBindError(bool, .open).?);
    try std.testing.expectEqual(null, comptime scalarBindError(g.RwSignal(u32), .position));
    try std.testing.expectEqual(null, comptime scalarBindError(Bound(u32), .selected_index));
    try std.testing.expectEqual(null, comptime scalarBindError(stores.Field(f64), .amount));
}

test "bindChecked uses complete read guard pairs and releases them before setting" {
    const Guarded = struct {
        signal: g.RwSignal(bool),

        pub fn read(self: @This()) !g.ReadGuard(bool) {
            return self.signal.read();
        }

        pub fn readUntracked(self: @This()) !g.ReadGuard(bool) {
            return self.signal.readUntracked();
        }

        pub fn get(self: @This()) !bool {
            return self.signal.get();
        }

        pub fn set(self: @This(), checked: bool) !void {
            try self.signal.set(checked);
        }
    };
    try std.testing.expect(!comptime groupTargetHasPointers(Guarded));
    try std.testing.expectEqual(null, comptime scalarBindError(Guarded, .checked));
    var f: BindingFixture = undefined;
    try f.init(std.testing.allocator, .column);
    defer f.deinit();
    const checkbox = try f.add(f.root, .checkbox);
    const checked = try g.RwSignal(bool).new(f.owner, false);
    try bindChecked(f.owner, &f.doc, checkbox, Guarded{ .signal = checked });
    try f.doc.commit();
    try f.send(checkbox, .{ .toggle = true });
    try std.testing.expectEqual(true, try checked.getUntracked());
    try checked.set(false);
    try settle(&f.rt);
    try std.testing.expectEqual(false, (try f.doc.getAttribute(checkbox, .checked)).?);
}

const TestChoice = enum { light, dark };

fn exerciseGroup(allocator: std.mem.Allocator) !void {
    var f: BindingFixture = undefined;
    try f.init(allocator, .column);
    defer f.deinit();

    const ChoiceModel = struct {
        value: g.RwSignal(TestChoice),
        writes: usize = 0,
        veto: bool = false,

        pub fn get(self: *const @This()) !TestChoice {
            return self.value.get();
        }

        pub fn getUntracked(self: *const @This()) !TestChoice {
            return self.value.getUntracked();
        }

        pub fn set(self: *@This(), choice: TestChoice) !void {
            self.writes += 1;
            if (self.veto) return error.BindingRejected;
            try self.value.set(choice);
        }

        fn evaluate(choice: TestChoice, comptime V: type, comptime _: bool) anyerror!V {
            return choice;
        }
    };
    const first = try f.owner.child();
    const second = try f.owner.child();
    var model: ChoiceModel = .{ .value = try g.RwSignal(TestChoice).new(first, .light) };
    const other = try g.RwSignal(TestChoice).new(second, .dark);
    const light = try f.add(f.root, .toggle);
    const dark = try f.add(f.root, .toggle);
    const other_dark = try f.add(f.root, .checkbox);
    try bindGroup(first, &f.doc, light, &model, TestChoice.light, ChoiceModel.evaluate);
    try bindGroup(first, &f.doc, dark, &model, TestChoice.dark, ChoiceModel.evaluate);
    try bindGroup(second, &f.doc, other_dark, other, TestChoice.dark, ChoiceModel.evaluate);
    try f.doc.commit();

    try std.testing.expectEqual(true, (try f.doc.getAttribute(light, .checked)).?);
    try std.testing.expectEqual(false, (try f.doc.getAttribute(dark, .checked)).?);

    model.veto = true;
    try f.send(dark, .{ .toggle = true });
    try std.testing.expectEqual(.light, try model.getUntracked());
    try std.testing.expectEqual(true, (try f.doc.getAttribute(light, .checked)).?);
    try std.testing.expectEqual(false, (try f.doc.getAttribute(dark, .checked)).?);
    try std.testing.expectEqual(1, model.writes);

    model.veto = false;
    try f.send(dark, .{ .toggle = true });
    try std.testing.expectEqual(.dark, try model.getUntracked());
    try std.testing.expectEqual(false, (try f.doc.getAttribute(light, .checked)).?);
    try std.testing.expectEqual(true, (try f.doc.getAttribute(dark, .checked)).?);
    try std.testing.expectEqual(true, (try f.doc.getAttribute(other_dark, .checked)).?);
    try std.testing.expectEqual(.dark, try other.getUntracked());

    try f.send(dark, .{ .toggle = false });
    try f.send(dark, .{ .toggle = true });
    try std.testing.expectEqual(true, (try f.doc.getAttribute(dark, .checked)).?);
    try std.testing.expectEqual(2, model.writes);
    try f.send(other_dark, .{ .toggle = false });
    try std.testing.expectEqual(true, (try f.doc.getAttribute(other_dark, .checked)).?);
    try std.testing.expectEqual(.dark, try other.getUntracked());

    // The model can choose a different option before the old widget turns off.
    try model.value.set(.light);
    try f.send(dark, .{ .toggle = false });
    try std.testing.expectEqual(.light, try model.getUntracked());
    try std.testing.expectEqual(false, (try f.doc.getAttribute(dark, .checked)).?);
    try std.testing.expectEqual(2, model.writes);
    try f.close();
}

test "bindGroup picks, vetoes and restores re-clicks in independent groups" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, exerciseGroup, .{});
}

fn exerciseLiveGroupChoice(allocator: std.mem.Allocator) !void {
    var f: BindingFixture = undefined;
    try f.init(allocator, .column);
    defer f.deinit();

    const Choices = EachBlock(u8, ?TestChoice);
    const List = struct {
        entries: g.RwSignal([]const Choices.Entry),
        selected: g.RwSignal(?TestChoice),
        node: Node = undefined,

        fn collect(self: *@This(), _: std.mem.Allocator) ![]const Choices.Entry {
            return self.entries.get();
        }

        fn mount(self: *@This(), row: Choices.Row, at: Mount) !void {
            self.node = try at.doc.createElement(.checkbox);
            try at.insert(self.node);
            try bindGroup(at.owner, at.doc, self.node, self.selected, row.value, evaluate);
        }

        fn evaluate(value: g.ReadSignal(?TestChoice), comptime V: type, comptime tracked: bool) anyerror!V {
            return if (tracked) value.get() else value.getUntracked();
        }
    };
    var list: List = .{
        .entries = try g.RwSignal([]const Choices.Entry).new(f.owner, &.{.{ .key = 1, .value = .light }}),
        .selected = try g.RwSignal(?TestChoice).new(f.owner, .light),
    };
    try Choices.mount(f.at(), &list, List.collect, List.mount, null);
    try f.doc.commit();
    const first_node = list.node;
    try std.testing.expectEqual(true, (try f.doc.getAttribute(first_node, .checked)).?);
    try list.entries.set(&.{.{ .key = 1, .value = null }});
    try settle(&f.rt);
    try f.doc.commit();
    try std.testing.expectEqual(first_node, list.node);
    try std.testing.expectEqual(false, (try f.doc.getAttribute(first_node, .checked)).?);
    try f.send(first_node, .{ .toggle = true });
    try std.testing.expectEqual(null, try list.selected.getUntracked());
    try std.testing.expectEqual(true, (try f.doc.getAttribute(first_node, .checked)).?);

    try list.entries.set(&.{.{ .key = 1, .value = .dark }});
    try settle(&f.rt);
    try f.doc.commit();
    try f.send(first_node, .{ .toggle = true });
    try std.testing.expectEqual(@as(?TestChoice, .dark), try list.selected.getUntracked());
    try list.entries.set(&.{});
    try settle(&f.rt);
    try std.testing.expectError(error.StaleNode, f.doc.getAttribute(first_node, .checked));
    try std.testing.expectEqual(@as(?TestChoice, .dark), try list.selected.getUntracked());
    try f.close();
}

test "bindGroup follows live keyed choices and keeps the selection when a row unmounts" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, exerciseLiveGroupChoice, .{});
}

test "binding restore tolerates a stale node while render reports it" {
    const Close = struct {
        doc: *Document,
        node: Node,

        fn run(self: @This(), _: bool) !void {
            try self.doc.destroyTree(self.node);
        }
    };
    var f: BindingFixture = undefined;
    try f.init(std.testing.allocator, .column);
    defer f.deinit();

    const popover = try f.add(f.root, .popover);
    const open = try g.RwSignal(bool).new(f.owner, true);
    const sink = try Callback(bool).init(f.owner, Close{ .doc = &f.doc, .node = popover }, Close.run);
    try bindOpen(f.owner, &f.doc, popover, Bound(bool).fromSignal(open.split()[0], sink));
    try f.doc.commit();
    try f.send(popover, .{ .toggle = false });
    try std.testing.expect(!f.doc.stopped);

    try open.set(false);
    try std.testing.expectError(error.StaleNode, settle(&f.rt));
}

test "bindOpen skips projection when a write closes its Owner synchronously" {
    const Target = struct {
        scope: g.Owner,
        open: g.RwSignal(bool),

        pub fn get(self: @This()) !bool {
            return self.open.get();
        }

        pub fn getUntracked(self: @This()) !bool {
            try std.testing.expect(self.scope.isActive());
            return self.open.getUntracked();
        }

        pub fn set(self: @This(), open: bool) !void {
            try self.open.set(open);
        }

        fn close(self: @This()) !void {
            if (!try self.open.get()) self.scope.deinit();
        }
    };
    var f: BindingFixture = undefined;
    try f.init(std.testing.allocator, .column);
    defer f.deinit();

    const target: Target = .{
        .scope = try f.owner.child(),
        .open = try g.RwSignal(bool).new(f.owner, true),
    };
    const popover = try f.add(f.root, .popover);
    _ = try g.ImmediateEffect.new(f.owner, target, Target.close);
    try bindOpen(target.scope, &f.doc, popover, target);
    try f.doc.commit();
    try f.send(popover, .{ .toggle = false });
    try std.testing.expect(!target.scope.isActive());
    try std.testing.expectEqual(false, try target.open.getUntracked());
    try f.close();
}

test "group choice pointer detection traverses nested value types" {
    const NestedPointer = struct { choice: [1]?union(enum) { value: u32, bytes: []const u8 } };
    const NestedValue = struct { choice: [1]?union(enum) { value: u32, empty: void } };
    try std.testing.expect(comptime groupTargetHasPointers(g.RwSignal(NestedPointer)));
    try std.testing.expect(!comptime groupTargetHasPointers(*g.RwSignal(NestedValue)));
}
