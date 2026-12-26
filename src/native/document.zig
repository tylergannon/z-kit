const std = @import("std");
pub const sdk = @import("batch.zig");
pub const events = @import("events.zig");

pub const Element = sdk.Element;
pub const NodeType = enum { element, text, comment, fragment };
pub const Attribute = sdk.Attribute;
pub const Align = sdk.Align;
pub const Wrap = sdk.Wrap;
pub const Ellipsize = sdk.Ellipsize;
pub const Cursor = sdk.Cursor;
pub const Command = sdk.Command;

pub fn AttributeValue(comptime key: Attribute) type {
    return switch (key) {
        .disabled, .checked, .hidden, .grow, .open, .focusable, .selectable, .selected, .equal, .passthrough => bool,
        .value, .id, .class, .tooltip, .a11y_label, .placeholder, .surface_kind, .name, .group, .choices, .uri, .icon_fallback, .title, .draggable => []const u8,
        .gap, .min_width, .min_height, .max_width, .max_height, .max_bytes, .selected_index, .position, .columns => u32,
        .anchor_x, .anchor_y, .anchor_w, .anchor_h, .width, .height => u32,
        .amount, .min, .max, .step, .fraction => f64,
        .@"align", .justify => Align,
        .wrap => Wrap,
        .ellipsize => Ellipsize,
        .cursor => Cursor,
    };
}

/// Has a surface of its own, hung from its parent or belonging to it. It takes
/// no place among its siblings and is shown by `open` alone.
fn floats(element: Element) bool {
    return element == .popover or element == .window;
}

/// Whether a host has to make itself ready for an event of this kind, and so
/// is told when someone starts and stops listening for it.
fn announced(kind: events.Kind) bool {
    return kind == .pointerenter or kind == .pointerleave or kind == .drop;
}

/// Whether the keyboard can be in it.
fn takesFocus(element: Element) bool {
    return switch (element) {
        .button, .field, .checkbox, .toggle, .@"switch", .select, .number, .search, .link, .list_item => true,
        else => false,
    };
}

/// Whether an element of this kind has the attribute at all.
pub fn supports(element: Element, key: Attribute) bool {
    return switch (key) {
        .value, .placeholder, .max_bytes => element == .field or element == .search,
        .checked => element == .checkbox or element == .toggle or element == .@"switch",
        .group => element == .checkbox or element == .toggle,
        .gap, .equal => element == .column or element == .row or element == .grid or (key == .gap and element == .header),
        .columns => element == .grid,
        .open => floats(element),
        .hidden, .cursor, .passthrough, .draggable => !floats(element),
        .focusable => takesFocus(element) or element == .label or element == .surface,
        .selectable, .wrap, .ellipsize, .max_width => element == .label,
        .max_height => element == .scroll,
        .surface_kind => element == .surface,
        .name, .icon_fallback => element == .icon,
        .selected => element == .list_item,
        .selected_index, .choices => element == .select,
        .amount, .min, .max, .step => element == .number,
        .fraction => element == .progress,
        .position => element == .split,
        .uri => element == .link,
        .anchor_x, .anchor_y, .anchor_w, .anchor_h => element == .popover,
        .title, .width, .height => element == .window,
        .id, .disabled, .class, .tooltip, .a11y_label, .@"align", .justify, .grow, .min_width, .min_height => true,
    };
}

/// Handles are local to one Document. Compare them with eql.
pub const Node = enum(u128) {
    _,

    fn init(document_id: u64, ref: sdk.Ref) Node {
        return @fromBackingInt(@intCast((@as(u128, document_id) << 64) | (@as(u128, ref.generation) << 32) | ref.slot));
    }

    fn owner(self: Node) u64 {
        return @truncate(@backingInt(self) >> 64);
    }

    pub fn nativeRef(self: Node) sdk.Ref {
        const bits = @backingInt(self);
        return .{ .slot = @truncate(bits), .generation = @truncate(bits >> 32) };
    }

    pub fn eql(a: Node, b: Node) bool {
        return a == b;
    }
};

/// The event data and propagation flag are borrowed until the callback returns.
pub const Event = struct {
    target: Node,
    currentTarget: Node,
    data: events.Data,
    source: sdk.InputSource,
    propagation_stopped: *bool,
    default_prevented: *bool,

    pub fn stopPropagation(self: Event) void {
        self.propagation_stopped.* = true;
    }

    /// Asks the host not to do what it does next itself: act on the key, or
    /// open the link. Other events tell of what has been done already.
    pub fn preventDefault(self: Event) void {
        self.default_prevented.* = true;
    }
};
/// Names one registration exactly. A spent token stays harmless after its place is reused.
pub const Listener = struct { owner: u64, index: u32, serial: u64 };
pub const Callback = *const fn (?*anyopaque, *Document, Event) anyerror!void;
pub const Cleanup = *const fn (?*anyopaque) void;

/// What the program around the document may add to event delivery.
pub const Hooks = struct {
    context: ?*anyopaque = null,
    /// Runs after an event's listeners and before their changes are sent, so
    /// that reactive effects land in the same batch. It may change the
    /// document but not commit it.
    settle: ?*const fn (?*anyopaque, *Document) anyerror!void = null,
    /// Given an error from a listener or from `settle`, after which delivery
    /// goes on. Without it such an error stops the document. A batch the host
    /// refuses stops the document either way.
    report: ?*const fn (?*anyopaque, anyerror) void = null,
};

const Index = u32;
const NONE: ?Index = null;
const Slot = struct {
    generation: u32 = 1,
    live: bool = true,
    kind: NodeType,
    element: Element = .column,
    parent: ?Index = null,
    free_next: ?Index = null,
    first: ?Index = null,
    last: ?Index = null,
    prev: ?Index = null,
    next: ?Index = null,
    attachment: u64 = 1,
    first_listener: ?Index = null,
    last_listener: ?Index = null,
    text: ?[]const u8 = null,
    id: ?[]const u8 = null,
    value: ?[]const u8 = null,
    checked: ?bool = null,
    disabled: ?bool = null,
    class: ?[]const u8 = null,
    hidden: ?bool = null,
    tooltip: ?[]const u8 = null,
    a11y_label: ?[]const u8 = null,
    gap: ?u32 = null,
    @"align": ?Align = null,
    justify: ?Align = null,
    grow: ?bool = null,
    min_width: ?u32 = null,
    min_height: ?u32 = null,
    placeholder: ?[]const u8 = null,
    open: ?bool = null,
    focusable: ?bool = null,
    selectable: ?bool = null,
    wrap: ?Wrap = null,
    ellipsize: ?Ellipsize = null,
    surface_kind: ?[]const u8 = null,
    name: ?[]const u8 = null,
    group: ?[]const u8 = null,
    selected: ?bool = null,
    selected_index: ?u32 = null,
    choices: ?[]const u8 = null,
    amount: ?f64 = null,
    min: ?f64 = null,
    max: ?f64 = null,
    step: ?f64 = null,
    fraction: ?f64 = null,
    max_bytes: ?u32 = null,
    max_width: ?u32 = null,
    max_height: ?u32 = null,
    position: ?u32 = null,
    columns: ?u32 = null,
    equal: ?bool = null,
    uri: ?[]const u8 = null,
    icon_fallback: ?[]const u8 = null,
    cursor: ?Cursor = null,
    passthrough: ?bool = null,
    anchor_x: ?u32 = null,
    anchor_y: ?u32 = null,
    anchor_w: ?u32 = null,
    anchor_h: ?u32 = null,
    title: ?[]const u8 = null,
    width: ?u32 = null,
    height: ?u32 = null,
    draggable: ?[]const u8 = null,

    fn visible(slot: Slot) bool {
        return slot.kind == .element or slot.kind == .text;
    }

    fn is(slot: Slot, element: Element) bool {
        return slot.kind == .element and slot.element == element;
    }

    /// Whether the parent lays it out in order beside its siblings.
    fn flows(slot: Slot) bool {
        return slot.visible() and !(slot.kind == .element and floats(slot.element));
    }
};
const Registration = struct {
    serial: u64,
    target: Node,
    kind: events.Kind,
    call: Callback,
    context: ?*anyopaque,
    cleanup: ?Cleanup,
    state: enum { live, removed, free } = .live,
    /// Its node is gone, and the node's list with it.
    orphan: bool = false,
    /// Neighbours in the target's list, which is in registration order.
    prev: ?Index = null,
    next: ?Index = null,
    /// The next one to clean up, or the next free entry.
    chain: ?Index = null,
};
/// The text of a label about to be joined again, allocated before anything changes.
const Joined = struct { label: Index, bytes: []u8 };

var owners: std.atomic.Value(u64) = .init(0);

pub const Document = struct {
    allocator: std.mem.Allocator,
    owner: u64,
    slots: std.ArrayList(Slot) = .empty,
    listeners: std.ArrayList(Registration) = .empty,
    free_listener: ?Index = null,
    /// Removed registrations waiting for their cleanup, oldest first.
    retired_first: ?Index = null,
    retired_last: ?Index = null,
    free_slot: ?Index = null,
    /// Live registrations of the kinds a host is told of. `unheard` always has
    /// room for each of them, as the last one to go is noted there.
    announced_listeners: usize = 0,
    /// Elements someone has stopped listening at, for the next batch to tell the host.
    unheard: std.ArrayList(struct { target: Node, kind: events.Kind }) = .empty,
    hooks: Hooks = .{},
    /// Why the document stopped, once it has.
    failure: ?anyerror = null,
    queue: events.Queue = .{},
    next_listener: u64 = 0,
    root: ?Index = null,
    batch: sdk.Batch,
    consumer: ?sdk.Consumer = null,
    busy: bool = false,
    stopped: bool = false,
    flushing: bool = false,
    has_committed: bool = false,
    /// Whether a listener called `preventDefault` on the last event dispatched.
    default_prevented: bool = false,

    pub fn init(allocator: std.mem.Allocator) Document {
        var seen = owners.load(.monotonic);
        while (true) {
            if (seen == std.math.maxInt(u64)) @panic("document identities exhausted");
            seen = owners.cmpxchgWeak(seen, seen + 1, .monotonic, .monotonic) orelse
                return .{ .allocator = allocator, .owner = seen + 1, .batch = .init(allocator) };
        }
    }

    pub fn bind(self: *Document, consumer: sdk.Consumer) !void {
        try self.running();
        if (self.consumer != null or self.busy or self.has_committed) return error.AlreadyBound;
        self.consumer = consumer;
    }

    pub fn deinit(self: *Document) void {
        std.debug.assert(!self.busy);
        self.stopped = true;
        self.queue.deinit(self.allocator);
        for (self.listeners.items) |*registration| {
            if (registration.state == .free) continue;
            registration.state = .free;
            if (registration.cleanup) |cleanup| cleanup(registration.context);
        }
        self.listeners.deinit(self.allocator);
        self.unheard.deinit(self.allocator);
        for (self.slots.items) |slot| self.freeStrings(slot);
        self.slots.deinit(self.allocator);
        self.batch.reset();
        self.* = undefined;
    }

    fn freeStrings(self: *Document, slot: Slot) void {
        if (slot.text) |bytes| self.allocator.free(bytes);
        inline for (comptime std.enums.values(Attribute)) |key| {
            if (AttributeValue(key) == []const u8) if (@field(slot, @tagName(key))) |bytes| self.allocator.free(bytes);
        }
    }

    /// Permanently stop mutations, dispatch and commits after an unrecoverable tree error.
    /// The first cause stays in failure. This neither calls hooks.report nor removes widgets.
    /// Scope cleanups use discardTree. Ordinary handlers return errors to dispatch.
    pub fn stop(self: *Document, err: anyerror) void {
        self.stopped = true;
        if (self.failure == null) self.failure = err;
    }

    fn running(self: *const Document) !void {
        if (self.stopped) return error.DocumentStopped;
    }

    fn writable(self: *const Document) !void {
        try self.running();
        if (self.flushing) return error.Busy;
    }

    fn index(self: *const Document, node: Node) !Index {
        if (node.owner() != self.owner) return error.ForeignNode;
        const id = node.nativeRef().slot;
        if (id >= self.slots.items.len) return error.StaleNode;
        const slot = self.slots.items[id];
        if (!slot.live or slot.generation != node.nativeRef().generation) return error.StaleNode;
        return id;
    }

    fn handle(self: *const Document, id: Index) Node {
        return .init(self.owner, .{ .slot = id, .generation = self.slots.items[id].generation });
    }

    fn nodeAt(self: *const Document, id: ?Index) ?Node {
        return if (id) |i| self.handle(i) else null;
    }

    fn validText(bytes: []const u8) !void {
        if (bytes.len > std.math.maxInt(c_int) or
            std.mem.indexOfScalar(u8, bytes, 0) != null or
            !std.unicode.utf8ValidateSlice(bytes)) return error.InvalidText;
    }

    fn create(self: *Document, slot: Slot, bytes: ?[]const u8) !Node {
        try self.writable();
        if (bytes) |value| try validText(value);
        const recycled = self.free_slot;
        const id = recycled orelse std.math.cast(Index, self.slots.items.len) orelse return error.NodeLimit;
        var item = slot;
        if (recycled != null) {
            item.generation = self.slots.items[id].generation;
        } else {
            try self.slots.ensureUnusedCapacity(self.allocator, 1);
        }
        item.text = if (bytes) |value| try self.allocator.dupe(u8, value) else null;
        errdefer self.freeStrings(item);
        if (slot.visible()) {
            try self.batch.reserve(1);
            const payload = if (bytes) |value| try self.batch.copy(value) else "";
            self.batch.append(.{
                .code = .create,
                .target = .{ .slot = id, .generation = item.generation },
                .detail = if (slot.kind == .text) @backingInt(sdk.Widget.text) else @backingInt(slot.element),
                .attachment = item.attachment,
                .bytes = payload.ptr,
                .len = payload.len,
            });
        }
        if (recycled != null) {
            self.free_slot = self.slots.items[id].free_next;
            self.slots.items[id] = item;
        } else {
            self.slots.appendAssumeCapacity(item);
        }
        return self.handle(id);
    }

    pub fn createElement(self: *Document, element: Element) !Node {
        return self.create(.{ .kind = .element, .element = element }, null);
    }

    pub fn createText(self: *Document, value: []const u8) !Node {
        return self.create(.{ .kind = .text }, value);
    }

    pub fn createComment(self: *Document, value: []const u8) !Node {
        return self.create(.{ .kind = .comment }, value);
    }

    pub fn createFragment(self: *Document) !Node {
        return self.create(.{ .kind = .fragment }, null);
    }

    pub fn getNodeType(self: *const Document, node: Node) !NodeType {
        return self.slots.items[try self.index(node)].kind;
    }

    pub fn getElement(self: *const Document, node: Node) !Element {
        const slot = self.slots.items[try self.index(node)];
        if (slot.kind != .element) return error.InvalidElement;
        return slot.element;
    }

    pub fn getText(self: *const Document, node: Node) ![]const u8 {
        return self.slots.items[try self.index(node)].text orelse error.InvalidTextNode;
    }

    pub fn setText(self: *Document, node: Node, value: []const u8) !void {
        try self.writable();
        const slot = &self.slots.items[try self.index(node)];
        if (slot.kind != .text) return error.InvalidTextNode;
        try validText(value);
        const old = slot.text.?;
        if (std.mem.eql(u8, old, value)) return;
        const owned = try self.allocator.dupe(u8, value);
        errdefer self.allocator.free(owned);
        const copied = try self.batch.copy(value);
        const joined = try self.prepareJoin(slot.parent, value.len);
        try self.batch.reserve(1 + @as(usize, @intFromBool(joined != null)));
        self.batch.append(.{ .code = .text, .target = node.nativeRef(), .bytes = copied.ptr, .len = copied.len });
        self.allocator.free(old);
        slot.text = owned;
        self.join(joined);
    }

    /// A label is one native widget however many text nodes it holds, so any
    /// change among them sends its whole text again. Allocates what `join`
    /// needs with `extra` more bytes. Null if `parent` is not a label.
    fn prepareJoin(self: *Document, parent: ?Index, extra: usize) !?Joined {
        const label = parent orelse return null;
        if (!self.slots.items[label].is(.label)) return null;
        var size = extra;
        var child = self.slots.items[label].first;
        while (child) |id| : (child = self.slots.items[id].next) {
            if (self.slots.items[id].kind == .text) size += self.slots.items[id].text.?.len;
        }
        if (size > std.math.maxInt(c_int)) return error.InvalidText;
        return .{ .label = label, .bytes = try self.batch.arena.allocator().alloc(u8, size) };
    }

    /// Cannot fail: the caller has reserved the operation.
    fn join(self: *Document, prepared: ?Joined) void {
        const joined = prepared orelse return;
        var len: usize = 0;
        var child = self.slots.items[joined.label].first;
        while (child) |id| : (child = self.slots.items[id].next) {
            const slot = self.slots.items[id];
            if (slot.kind != .text) continue;
            @memcpy(joined.bytes[len..][0..slot.text.?.len], slot.text.?);
            len += slot.text.?.len;
        }
        self.batch.append(.{
            .code = .text,
            .target = self.handle(joined.label).nativeRef(),
            .bytes = joined.bytes.ptr,
            .len = len,
        });
    }

    pub fn getParent(self: *const Document, node: Node) !?Node {
        return self.nodeAt(self.slots.items[try self.index(node)].parent);
    }

    pub fn getFirstChild(self: *const Document, node: Node) !?Node {
        return self.nodeAt(self.slots.items[try self.index(node)].first);
    }

    pub fn getLastChild(self: *const Document, node: Node) !?Node {
        return self.nodeAt(self.slots.items[try self.index(node)].last);
    }

    pub fn getNextSibling(self: *const Document, node: Node) !?Node {
        return self.nodeAt(self.slots.items[try self.index(node)].next);
    }

    pub fn getElementById(self: *const Document, id: []const u8) ?Node {
        const root = self.root orelse return null;
        var cursor: ?Index = root;
        while (cursor) |node| : (cursor = self.subtreeNext(root, node)) {
            const name = self.slots.items[node].id orelse continue;
            if (std.mem.eql(u8, id, name)) return self.handle(node);
        }
        return null;
    }

    fn validateIds(self: *const Document, first: ?Index, fragment: bool) !void {
        const start = first orelse return;
        const slots = self.slots.items;
        // Moving an already-mounted subtree preserves the set of mounted IDs.
        if (!fragment and self.connected(start)) return;
        var incoming: std.StringHashMapUnmanaged(void) = .empty;
        defer incoming.deinit(self.allocator);
        var child: ?Index = start;
        while (child) |top| : (child = if (fragment) slots[top].next else null) {
            var cursor: ?Index = top;
            while (cursor) |node| : (cursor = self.subtreeNext(top, node)) {
                const name = slots[node].id orelse continue;
                const entry = try incoming.getOrPut(self.allocator, name);
                if (entry.found_existing) return error.DuplicateId;
            }
        }
        if (incoming.count() == 0) return;
        if (self.root) |root| {
            var cursor: ?Index = root;
            while (cursor) |node| : (cursor = self.subtreeNext(root, node)) {
                const name = slots[node].id orelse continue;
                if (incoming.contains(name)) return error.DuplicateId;
            }
        }
    }

    pub fn mount(self: *Document, node: Node) !void {
        try self.writable();
        const id = try self.index(node);
        const slot = self.slots.items[id];
        if (self.root != null or slot.parent != null or slot.kind != .element or slot.element == .popover or slot.element == .list_item)
            return error.InvalidRoot;
        try self.validateIds(id, false);
        try self.batch.reserve(1);
        self.batch.append(.{ .code = .mount, .target = node.nativeRef() });
        self.root = id;
    }

    fn unlink(self: *Document, id: Index) void {
        const slots = self.slots.items;
        const slot = slots[id];
        const parent = slot.parent orelse return;
        if (slot.prev) |prev| slots[prev].next = slot.next else slots[parent].first = slot.next;
        if (slot.next) |next| slots[next].prev = slot.prev else slots[parent].last = slot.prev;
        slots[id].parent = null;
        slots[id].prev = null;
        slots[id].next = null;
    }

    fn link(self: *Document, parent: Index, id: Index, before: ?Index) void {
        const slots = self.slots.items;
        const prev = if (before) |anchor| slots[anchor].prev else slots[parent].last;
        if (prev) |p| slots[p].next = id else slots[parent].first = id;
        if (before) |anchor| slots[anchor].prev = id else slots[parent].last = id;
        slots[id].parent = parent;
        slots[id].prev = prev;
        slots[id].next = before;
    }

    fn place(self: *Document, parent: Index, child: Index, before: ?Index) void {
        const slots = self.slots.items;
        const was_connected = self.connected(child);
        const had_native_parent = if (slots[child].parent) |old| slots[old].kind != .fragment else false;
        self.unlink(child);
        self.link(parent, child, before);
        if (slots[child].selected == true) self.deselectOthers(child);
        if (slots[child].visible()) {
            if (slots[parent].kind == .fragment) {
                if (had_native_parent) self.batch.append(.{ .code = .remove, .target = self.handle(child).nativeRef() });
            } else {
                var cursor = slots[child].prev;
                while (cursor) |prev| {
                    if (slots[prev].flows()) break;
                    cursor = slots[prev].prev;
                }
                const prev = if (slots[child].flows()) self.nodeAt(cursor) else null;
                self.batch.append(.{
                    .code = .place,
                    .target = self.handle(child).nativeRef(),
                    .parent = self.handle(parent).nativeRef(),
                    .after = if (prev) |node| node.nativeRef() else .{},
                });
            }
        }
        if (was_connected and !self.connected(child)) self.invalidateAttachment(child);
    }

    /// How many children it can lay out, or null for any number.
    fn childLimit(slot: Slot) ?usize {
        if (slot.kind != .element) return null;
        return switch (slot.element) {
            .button, .toggle, .link, .heading, .scroll, .popover, .window, .list_item => 1,
            .split => 2,
            else => null,
        };
    }

    /// A window holds a title bar besides what it is for.
    fn isTitleBar(parent: Slot, child: Slot) bool {
        return parent.is(.window) and child.is(.header);
    }

    fn validateChild(self: *const Document, parent: Index, child: Index) !void {
        const slots = self.slots.items;
        if (self.root == child) return error.InvalidChild;
        var cursor: ?Index = parent;
        while (cursor) |id| : (cursor = slots[id].parent) {
            if (id == child) return error.Cycle;
        }
        if (slots[parent].is(.list) and slots[child].visible() and !slots[child].is(.list_item)) return error.InvalidChild;
        if (slots[child].kind != .element) return;
        if (slots[child].element == .list_item and slots[parent].kind == .element and slots[parent].element != .list) return error.InvalidChild;
        // Headings and labels hold words only.
        if (slots[parent].is(.heading) or slots[parent].is(.label)) return error.InvalidChild;
        if (floats(slots[child].element) and slots[parent].kind == .element) switch (slots[parent].element) {
            .column, .row, .grid, .button, .toggle, .overlay => {},
            else => return error.InvalidChild,
        };
    }

    pub fn insert(self: *Document, parent_node: Node, child_node: Node, before_node: ?Node) !void {
        try self.writable();
        const parent = try self.index(parent_node);
        const child = try self.index(child_node);
        const before = if (before_node) |node| try self.index(node) else NONE;
        const slots = self.slots.items;
        if (before) |anchor| if (slots[anchor].parent != parent) return error.InvalidAnchor;
        const destination = slots[parent];
        if (destination.kind != .fragment and (destination.kind != .element or switch (destination.element) {
            .field, .checkbox, .separator, .spinner, .icon, .surface, .@"switch", .select, .number, .search, .progress => true,
            else => false,
        })) return error.InvalidParent;
        if (child == parent) return error.Cycle;
        if (before == child) return;
        // Already there.
        if (slots[child].parent == parent and slots[child].next == before) return;

        const fragment = slots[child].kind == .fragment;
        const first = if (fragment) slots[child].first else child;
        const parent_connected = self.connected(parent);
        var required: usize = 0;
        var incoming_text: usize = 0;
        var incoming_visible: usize = 0;
        var title_bars: usize = 0;
        var current = first;
        while (current) |id| : (current = if (fragment) slots[id].next else null) {
            try self.validateChild(parent, id);
            if (slots[id].visible()) {
                if (destination.kind != .fragment or
                    (slots[id].parent != null and slots[slots[id].parent.?].kind != .fragment)) required += 1;
                if (slots[id].parent != parent) {
                    if (isTitleBar(destination, slots[id])) title_bars += 1 else if (slots[id].flows()) incoming_visible += 1;
                    if (slots[id].kind == .text) incoming_text += slots[id].text.?.len;
                }
            }
            if (!parent_connected and self.connected(id)) required += try self.attachmentOps(id);
        }
        if (childLimit(destination)) |limit| if (incoming_visible + title_bars != 0) {
            var count = incoming_visible;
            current = destination.first;
            while (current) |id| : (current = slots[id].next) {
                if (isTitleBar(destination, slots[id])) title_bars += 1 else if (slots[id].flows()) count += 1;
            }
            if (count > limit or title_bars > 1) return error.ChildLimit;
        };
        if (parent_connected) try self.validateIds(first, fragment);
        const left = if (slots[child].parent != parent) try self.prepareJoin(slots[child].parent, 0) else null;
        const entered = try self.prepareJoin(parent, incoming_text);
        try self.batch.reserve(required + @intFromBool(left != null) + @intFromBool(entered != null));
        current = first;
        while (current) |id| {
            const next = if (fragment) slots[id].next else null;
            self.place(parent, id, before);
            current = next;
        }
        self.join(left);
        self.join(entered);
    }

    fn subtreeNext(self: *const Document, top: Index, id: Index) ?Index {
        const slots = self.slots.items;
        if (slots[id].first) |first| return first;
        var cursor = id;
        while (cursor != top) : (cursor = slots[cursor].parent.?) {
            if (slots[cursor].next) |next| return next;
        }
        return null;
    }

    fn attachmentOps(self: *const Document, top: Index) !usize {
        var count: usize = 0;
        var cursor: ?Index = top;
        while (cursor) |id| : (cursor = self.subtreeNext(top, id)) {
            const slot = self.slots.items[id];
            if (slot.attachment == std.math.maxInt(u64)) return error.AttachmentLimit;
            if (slot.visible()) count += 1;
        }
        return count;
    }

    fn invalidateAttachment(self: *Document, top: Index) void {
        var cursor: ?Index = top;
        while (cursor) |id| : (cursor = self.subtreeNext(top, id)) {
            const slot = &self.slots.items[id];
            slot.attachment += 1;
            if (slot.visible()) self.batch.append(.{
                .code = .attachment,
                .target = self.handle(id).nativeRef(),
                .attachment = slot.attachment,
            });
        }
    }

    pub fn remove(self: *Document, node: Node) !void {
        try self.writable();
        const id = try self.index(node);
        const slot = self.slots.items[id];
        if (slot.parent == null and self.root != id) return;
        const native = slot.visible() and (slot.parent == null or self.slots.items[slot.parent.?].kind != .fragment);
        const left = try self.prepareJoin(slot.parent, 0);
        try self.batch.reserve(@as(usize, @intFromBool(left != null)) + @intFromBool(native) + try self.attachmentOps(id));
        self.unlink(id);
        if (self.root == id) self.root = null;
        if (native) self.batch.append(.{ .code = .remove, .target = node.nativeRef() });
        self.invalidateAttachment(id);
        self.join(left);
    }

    /// `destroyTree` for code that cannot return an error, such as a scope's
    /// cleanup. A node already gone, or a stopped document, needs nothing. Any
    /// other failure would leave dead widgets on show, so it stops the
    /// document and is kept in `failure`.
    pub fn discardTree(self: *Document, node: Node) void {
        self.destroyTree(node) catch |err| switch (err) {
            error.StaleNode, error.DocumentStopped => {},
            else => self.stop(err),
        };
    }

    pub fn destroyTree(self: *Document, node: Node) !void {
        try self.writable();
        const top = try self.index(node);
        var count: usize = 0;
        var cursor: ?Index = top;
        while (cursor) |id| : (cursor = self.subtreeNext(top, id)) {
            if (self.slots.items[id].visible()) count += 1;
        }
        const left = try self.prepareJoin(self.slots.items[top].parent, 0);
        try self.batch.reserve(count + @intFromBool(left != null));
        if (self.root == top) self.root = null;
        var id = top;
        while (true) {
            const slot = self.slots.items[id];
            // Push siblings right-to-left so subsequent allocations reuse their slots in tree order.
            if (slot.last) |last| {
                id = last;
                continue;
            }
            const target = self.handle(id);
            if (slot.visible()) self.batch.append(.{ .code = .destroy, .target = target.nativeRef() });
            var listener = slot.first_listener;
            while (listener) |i| : (listener = self.listeners.items[i].next) {
                self.listeners.items[i].orphan = true;
                self.retireListener(i);
            }
            self.unlink(id);
            self.freeStrings(slot);
            // An exhausted slot is tombstoned, so even its last identity stays retired.
            const recycle = slot.generation != std.math.maxInt(u32);
            self.slots.items[id] = .{
                .kind = slot.kind,
                .live = false,
                .generation = if (recycle) slot.generation + 1 else slot.generation,
                .free_next = if (recycle) self.free_slot else null,
            };
            if (recycle) self.free_slot = id;
            if (id == top) break;
            id = slot.parent.?;
        }
        self.join(left);
        if (!self.busy) self.sweepListeners();
    }

    fn attributeSlot(self: *const Document, node: Node, comptime key: Attribute) !Index {
        const id = try self.index(node);
        const slot = self.slots.items[id];
        if (slot.kind != .element or !supports(slot.element, key)) return error.InvalidAttribute;
        return id;
    }

    pub fn getAttribute(self: *const Document, node: Node, comptime key: Attribute) !?AttributeValue(key) {
        return @field(self.slots.items[try self.attributeSlot(node, key)], @tagName(key));
    }

    pub fn hasAttribute(self: *const Document, node: Node, comptime key: Attribute) !bool {
        return (try self.getAttribute(node, key)) != null;
    }

    pub fn setAttribute(self: *Document, node: Node, comptime key: Attribute, value: AttributeValue(key)) !void {
        try self.writable();
        const id = try self.attributeSlot(node, key);
        const slot = &self.slots.items[id];
        const previous = &@field(slot, @tagName(key));
        if (AttributeValue(key) == []const u8) {
            try validText(value);
            if ((key == .value or key == .draggable) and value.len > sdk.max_field_bytes) return error.TextTooLong;
            if (key == .id and value.len == 0) return error.InvalidId;
            if (previous.*) |old| if (std.mem.eql(u8, old, value)) return;
            if (key == .id and self.connected(id) and self.getElementById(value) != null)
                return error.DuplicateId;
            const owned = try self.allocator.dupe(u8, value);
            errdefer self.allocator.free(owned);
            try self.queueAttribute(node, key, value);
            if (previous.*) |old| self.allocator.free(old);
            previous.* = owned;
        } else {
            if (AttributeValue(key) == u32 and value > std.math.maxInt(c_int)) return error.InvalidNumber;
            if (AttributeValue(key) == f64 and !std.math.isFinite(value)) return error.InvalidNumber;
            if ((key == .columns or key == .step) and value <= 0) return error.InvalidNumber;
            if (previous.* == value) return;
            try self.queueAttribute(node, key, value);
            previous.* = value;
        }
        switch (key) {
            .checked, .group => if (slot.checked == true) self.uncheckOthers(id),
            .selected => if (value) self.deselectOthers(id),
            else => {},
        }
    }

    /// The host lets one of a group be on, so turning this one on has turned
    /// the others off there.
    fn uncheckOthers(self: *Document, id: Index) void {
        const chosen = self.slots.items[id];
        const group = chosen.group orelse return;
        for (self.slots.items, 0..) |*slot, other| {
            if (other == id or !slot.live or !slot.is(chosen.element) or slot.checked != true) continue;
            if (slot.group) |name| if (std.mem.eql(u8, name, group)) {
                slot.checked = false;
            };
        }
    }

    /// The same for the items of a list.
    fn deselectOthers(self: *Document, id: Index) void {
        const slots = self.slots.items;
        const parent = slots[id].parent orelse return;
        if (!slots[parent].is(.list)) return;
        var child = slots[parent].first;
        while (child) |other| : (child = slots[other].next) {
            if (other != id and slots[other].selected == true) slots[other].selected = false;
        }
    }

    fn queueAttribute(self: *Document, node: Node, comptime key: Attribute, value: ?AttributeValue(key)) !void {
        if (key == .id) return;
        try self.batch.reserve(1);
        var op: sdk.Op = .{ .code = .attr, .detail = @backingInt(key), .target = node.nativeRef() };
        if (value) |given| {
            op.present = 1;
            switch (AttributeValue(key)) {
                []const u8 => {
                    const copied = try self.batch.copy(given);
                    op.bytes = copied.ptr;
                    op.len = copied.len;
                },
                bool => op.value = @intFromBool(given),
                u32 => op.value = given,
                f64 => op.real = given,
                else => op.value = @backingInt(given),
            }
        }
        self.batch.append(op);
    }

    pub fn removeAttribute(self: *Document, node: Node, comptime key: Attribute) !void {
        try self.writable();
        const slot = &self.slots.items[try self.attributeSlot(node, key)];
        const previous = &@field(slot, @tagName(key));
        const old = previous.* orelse return;
        try self.queueAttribute(node, key, null);
        if (AttributeValue(key) == []const u8) self.allocator.free(old);
        previous.* = null;
    }

    /// Asks the host to do something once. It happens in its place in the
    /// batch, so a node inserted just before can be given the keyboard.
    pub fn perform(self: *Document, node: Node, command: Command) !void {
        try self.writable();
        const id = try self.index(node);
        const slot = self.slots.items[id];
        if (slot.kind != .element or !switch (command) {
            // A window comes to the front.
            .focus => takesFocus(slot.element) or slot.element == .surface or slot.element == .window,
            .select_all => slot.element == .field or slot.element == .search or slot.element == .number,
            .scroll_into_view => !floats(slot.element),
            .invalidate => slot.element == .surface,
        }) return error.InvalidCommand;
        if (!self.connected(id)) return error.DetachedNode;
        try self.batch.reserve(1);
        self.batch.append(.{ .code = .perform, .detail = @backingInt(command), .target = node.nativeRef() });
    }

    pub fn addEventListener(self: *Document, target: Node, kind: events.Kind, call: Callback, context: ?*anyopaque, cleanup: ?Cleanup) !Listener {
        try self.writable();
        const id = try self.index(target);
        const slot = &self.slots.items[id];
        if (slot.kind != .element) return error.InvalidEventTarget;
        const serial = std.math.add(u64, self.next_listener, 1) catch return error.ListenerLimit;
        const place_at = self.free_listener orelse std.math.cast(Index, self.listeners.items.len) orelse return error.ListenerLimit;
        if (self.free_listener == null) try self.listeners.ensureUnusedCapacity(self.allocator, 1);
        const first = announced(kind) and !self.listening(id, kind);
        if (announced(kind)) try self.unheard.ensureUnusedCapacity(self.allocator, self.announced_listeners + 1);
        if (first) try self.batch.reserve(1);
        const registration: Registration = .{
            .serial = serial,
            .target = target,
            .kind = kind,
            .call = call,
            .context = context,
            .cleanup = cleanup,
            .prev = slot.last_listener,
        };
        if (self.free_listener != null) {
            self.free_listener = self.listeners.items[place_at].chain;
            self.listeners.items[place_at] = registration;
        } else self.listeners.appendAssumeCapacity(registration);
        if (slot.last_listener) |last| self.listeners.items[last].next = place_at else slot.first_listener = place_at;
        slot.last_listener = place_at;
        self.next_listener = serial;
        if (announced(kind)) self.announced_listeners += 1;
        if (first) self.batch.append(.{ .code = .listen, .detail = @backingInt(kind), .target = target.nativeRef(), .value = 1 });
        return .{ .owner = self.owner, .index = place_at, .serial = serial };
    }

    /// Allocates nothing and can be called at any time: twice, after the node
    /// has gone, inside a batch or once the document has stopped. The cleanup
    /// runs before this returns, or after the event now being delivered.
    pub fn removeEventListener(self: *Document, listener: Listener) error{ForeignListener}!void {
        if (listener.owner != self.owner) return error.ForeignListener;
        if (listener.index >= self.listeners.items.len) return;
        if (self.listeners.items[listener.index].serial != listener.serial) return;
        self.retireListener(listener.index);
        if (!self.busy) self.sweepListeners();
    }

    /// Ends delivery at once. Its links stay, as delivery may be standing on it.
    fn retireListener(self: *Document, i: Index) void {
        const registration = &self.listeners.items[i];
        if (registration.state != .live) return;
        registration.state = .removed;
        registration.chain = null;
        if (self.retired_last) |last| self.listeners.items[last].chain = i else self.retired_first = i;
        self.retired_last = i;
        if (!announced(registration.kind)) return;
        self.announced_listeners -= 1;
        // Its node takes the rest with it.
        if (registration.orphan) return;
        if (!self.listening(registration.target.nativeRef().slot, registration.kind))
            self.unheard.appendAssumeCapacity(.{ .target = registration.target, .kind = registration.kind });
    }

    fn listening(self: *const Document, id: Index, kind: events.Kind) bool {
        var listener = self.slots.items[id].first_listener;
        while (listener) |i| : (listener = self.listeners.items[i].next) {
            const registration = self.listeners.items[i];
            if (registration.kind == kind and registration.state == .live) return true;
        }
        return false;
    }

    /// Someone may be listening again by now, or the node be gone.
    fn tellUnheard(self: *Document) !void {
        try self.batch.reserve(self.unheard.items.len);
        for (self.unheard.items) |gone| {
            const id = self.index(gone.target) catch continue;
            if (!self.listening(id, gone.kind))
                self.batch.append(.{ .code = .listen, .detail = @backingInt(gone.kind), .target = gone.target.nativeRef() });
        }
        self.unheard.clearRetainingCapacity();
    }

    fn sweepListeners(self: *Document) void {
        while (self.retired_first) |i| {
            const registration = self.listeners.items[i];
            self.retired_first = registration.chain;
            if (registration.chain == null) self.retired_last = null;
            if (!registration.orphan) {
                const slot = &self.slots.items[registration.target.nativeRef().slot];
                if (registration.prev) |prev| self.listeners.items[prev].next = registration.next else slot.first_listener = registration.next;
                if (registration.next) |next| self.listeners.items[next].prev = registration.prev else slot.last_listener = registration.prev;
            }
            self.listeners.items[i].state = .free;
            self.listeners.items[i].chain = self.free_listener;
            self.free_listener = i;
            // Last, as it may add or remove listeners itself.
            if (registration.cleanup) |cleanup| cleanup(registration.context);
        }
    }

    fn connected(self: *const Document, id: Index) bool {
        var cursor = id;
        while (self.slots.items[cursor].parent) |parent| cursor = parent;
        return self.root == cursor;
    }

    fn canOriginate(slot: Slot, kind: events.Kind) bool {
        if (slot.kind != .element) return false;
        return switch (kind) {
            .click => slot.element == .button or slot.element == .link,
            .edit, .reject => slot.element == .field or slot.element == .search,
            // Comes from what holds the keyboard, or from the root when nothing does.
            .keydown => true,
            // From wherever someone listens.
            .pointerenter, .pointerleave, .drop => true,
            .toggle => supports(slot.element, .checked) or supports(slot.element, .open),
            .focus, .blur => takesFocus(slot.element),
            .change => switch (slot.element) {
                .select, .number, .split, .list_item => true,
                else => false,
            },
            .activate => switch (slot.element) {
                .field, .search, .number, .list_item => true,
                else => false,
            },
        };
    }

    fn bubbles(kind: events.Kind) bool {
        return switch (kind) {
            .click, .edit, .toggle, .keydown, .change, .activate, .reject, .drop => true,
            .focus, .blur, .pointerenter, .pointerleave => false,
        };
    }

    pub fn inputFor(self: *const Document, target: Node, data: events.Data) !sdk.Input {
        const id = try self.index(target);
        if (!self.connected(id)) return error.DetachedNode;
        const text: ?[]const u8 = switch (data) {
            .edit => |bytes| bytes,
            .drop => |drop| drop.payload,
            else => null,
        };
        return .{
            .kind = @backingInt(std.meta.activeTag(data)),
            .target = target.nativeRef(),
            .attachment = self.slots.items[id].attachment,
            .checked = if (data == .toggle) @intFromBool(data.toggle) else 0,
            .bytes = if (text) |bytes| bytes.ptr else null,
            .len = if (text) |bytes| bytes.len else 0,
            .key = if (data == .keydown) @backingInt(data.keydown.key) else @backingInt(sdk.Key.none),
            .modifiers = if (data == .keydown) data.keydown.modifiers.toBits() else 0,
            .value = switch (data) {
                .keydown => |event| event.character,
                .change => |change| switch (change) {
                    .index => |number| number,
                    .selected => |on| @intFromBool(on),
                    .amount => 0,
                },
                else => 0,
            },
            .real = if (data == .change and data.change == .amount) data.change.amount else 0,
            .source = @backingInt(sdk.InputSource.test_input),
        };
    }

    /// The element, unless what was done to it was done before it was last put
    /// in. That the pointer has left is so wherever the element is by now.
    fn liveInput(self: *const Document, target: Node, input: sdk.Input) ?Index {
        const id = self.index(target) catch return null;
        if (input.kind == @backingInt(events.Kind.pointerleave)) return id;
        if (self.slots.items[id].attachment != input.attachment or !self.connected(id)) return null;
        return id;
    }

    pub fn dispatch(self: *Document, input: sdk.Input) anyerror!void {
        try self.running();
        const target: Node = .init(self.owner, input.target);
        // Stale input never needs payload storage.
        const id = self.liveInput(target, input) orelse return;
        const kind = std.enums.fromInt(events.Kind, input.kind) orelse return;
        if (!canOriginate(self.slots.items[id], kind)) return;
        const key = std.enums.fromInt(sdk.Key, input.key) orelse return;
        if (std.enums.fromInt(sdk.InputSource, input.source) == null) return;
        if ((kind == .keydown) != (key != .none)) return;
        if (kind != .keydown and input.modifiers != 0) return;
        if ((input.modifiers & ~sdk.Modifiers.valid_mask) != 0) return;
        if (kind != .keydown and kind != .change and input.value != 0) return;
        if (input.real != 0 and !(kind == .change and self.slots.items[id].element == .number)) return;
        if (kind != .edit and kind != .drop and (input.bytes != null or input.len != 0)) return;
        switch (kind) {
            .edit, .drop => {
                if (input.checked != 0 or input.len > sdk.max_field_bytes or
                    (input.bytes == null and input.len != 0) or (kind == .drop and input.len == 0)) return;
                validText(input.payload()) catch return;
            },
            .toggle => if (input.checked > 1) return,
            .keydown => {
                if (input.checked != 0 or (input.value != 0) != (key == .character)) return;
                const character = std.math.cast(u21, input.value) orelse return;
                if (!std.unicode.utf8ValidCodepoint(character)) return;
            },
            .change => {
                if (input.checked != 0) return;
                switch (self.slots.items[id].element) {
                    .list_item => if (input.value > 1) return,
                    .number => if (input.value != 0 or !std.math.isFinite(input.real)) return,
                    else => if (input.value > std.math.maxInt(c_int)) return,
                }
            },
            .click, .focus, .blur, .activate, .reject, .pointerenter, .pointerleave => if (input.checked != 0) return,
        }
        self.queue.push(self.allocator, input) catch |err| {
            self.stop(err);
            return err;
        };
        if (self.busy) return;
        self.busy = true;
        self.default_prevented = false;
        defer self.finish();
        // Nothing waits while the document is idle, so the first is this one.
        try self.deliverNext(&self.default_prevented);
        try self.drain();
    }

    /// `dispatch` for a host's callback, which must give back a number. The
    /// error behind a `stop` is in `failure`.
    pub fn answer(self: *Document, input: *const sdk.Input) sdk.Answer {
        self.dispatch(input.*) catch return .stop;
        return if (self.default_prevented) .prevent else .proceed;
    }

    fn deliver(self: *Document, input: sdk.Input, prevented: *bool) !void {
        const target: Node = .init(self.owner, input.target);
        const origin = self.liveInput(target, input) orelse return;
        const kind: events.Kind = @fromBackingInt(@intCast(input.kind));
        const simulated = input.source == @backingInt(sdk.InputSource.test_input);
        var cursor = origin;
        var depth: usize = 0;
        var disabled = false;
        while (true) {
            const slot = self.slots.items[cursor];
            if (slot.disabled == true) disabled = true;
            depth += 1;
            cursor = slot.parent orelse break;
        }
        // The widget has changed whether or not anyone may hear of it.
        if (!simulated or !disabled) try self.adopt(origin, kind, input);
        // Disabling a widget is itself a way to lose focus, and the pointer still leaves it.
        if (disabled and kind != .blur and kind != .pointerleave) return;
        const should_bubble = bubbles(kind);
        const path_len: usize = if (should_bubble) depth else 1;
        var local_path: [16]Node = undefined;
        const path = if (path_len <= local_path.len) local_path[0..path_len] else try self.allocator.alloc(Node, path_len);
        defer if (path_len > local_path.len) self.allocator.free(path);
        var ancestor: ?Index = origin;
        for (path) |*current| {
            const id = ancestor.?;
            current.* = self.handle(id);
            ancestor = self.slots.items[id].parent;
        }
        const data: events.Data = switch (kind) {
            .click => .click,
            .edit => .{ .edit = input.payload() },
            .toggle => .{ .toggle = input.checked != 0 },
            .keydown => .{ .keydown = .{
                .key = @fromBackingInt(input.key),
                .character = @intCast(input.value),
                .modifiers = sdk.Modifiers.fromBits(input.modifiers),
            } },
            .focus => .focus,
            .blur => .blur,
            .change => .{ .change = switch (self.slots.items[origin].element) {
                .number => .{ .amount = input.real },
                .list_item => .{ .selected = input.value != 0 },
                else => .{ .index = input.value },
            } },
            .activate => .activate,
            .reject => .reject,
            .pointerenter => .pointerenter,
            .pointerleave => .pointerleave,
            .drop => .{ .drop = .{ .payload = input.payload() } },
        };
        const source: sdk.InputSource = @fromBackingInt(input.source);
        // Listeners added from here on wait for the next event.
        const newest = self.next_listener;
        var delivered = false;
        var stopped = false;
        propagation: for (path) |current| {
            const at = self.index(current) catch continue;
            var listener = self.slots.items[at].first_listener;
            while (listener) |i| : (listener = self.listeners.items[i].next) {
                const registration = self.listeners.items[i];
                if (registration.serial > newest) break;
                if (registration.state != .live or registration.kind != kind) continue;
                registration.call(registration.context, self, .{
                    .target = target,
                    .currentTarget = current,
                    .data = data,
                    .source = source,
                    .propagation_stopped = &stopped,
                    .default_prevented = prevented,
                }) catch |err| try self.report(err);
                delivered = true;
                try self.running();
                if (self.liveInput(target, input) == null) break :propagation;
            }
            if (stopped) break;
        }
        // What a simulated act changed has still to reach the widget.
        if (!delivered) return if (simulated and self.batch.ops.items.len != 0) self.flush();
        if (self.hooks.settle) |settle| settle(self.hooks.context, self) catch |err| try self.report(err);
        try self.running();
        try self.flush();
    }

    /// Hands an application error to the hook, or back to stop the document.
    fn report(self: *Document, err: anyerror) !void {
        const hook = self.hooks.report orelse return err;
        hook(self.hooks.context, err);
    }

    /// Records what the user has already done to a widget, before any listener
    /// runs. Setting the old value again is then a change, and reaches the host.
    fn adopt(self: *Document, id: Index, kind: events.Kind, input: sdk.Input) !void {
        const slot = &self.slots.items[id];
        const simulated = input.source == @backingInt(sdk.InputSource.test_input);
        switch (kind) {
            .edit => {
                if (self.overwritten(input.target, .value)) return;
                const owned = try self.allocator.dupe(u8, input.payload());
                errdefer self.allocator.free(owned);
                if (simulated) try self.queueAttribute(self.handle(id), .value, owned);
                if (slot.value) |old| self.allocator.free(old);
                slot.value = owned;
            },
            .toggle => if (floats(slot.element)) {
                try self.take(id, .open, input.checked != 0, simulated);
            } else {
                try self.take(id, .checked, input.checked != 0, simulated);
                if (slot.checked == true) self.uncheckOthers(id);
            },
            .change => switch (slot.element) {
                .select => try self.take(id, .selected_index, input.value, simulated),
                .split => try self.take(id, .position, input.value, simulated),
                .number => try self.take(id, .amount, input.real, simulated),
                .list_item => {
                    try self.take(id, .selected, input.value != 0, simulated);
                    if (slot.selected == true) self.deselectOthers(id);
                },
                else => unreachable,
            },
            else => {},
        }
    }

    /// Whether a write is still waiting to be sent, and will land on top of
    /// what the user did.
    fn overwritten(self: *const Document, target: sdk.Ref, key: Attribute) bool {
        for (self.batch.ops.items) |op| {
            if (op.code == .attr and op.detail == @backingInt(key) and op.target.eql(target)) return true;
        }
        return false;
    }

    /// Simulated input has no widget behind it that has changed, so the
    /// document changes it, as the user's own act would have.
    fn take(self: *Document, id: Index, comptime key: Attribute, value: AttributeValue(key), simulated: bool) !void {
        const node = self.handle(id);
        if (self.overwritten(node.nativeRef(), key)) return;
        if (simulated) try self.queueAttribute(node, key, value);
        @field(self.slots.items[id], @tagName(key)) = value;
    }

    /// Delivers the next input, if there is one.
    fn deliverNext(self: *Document, prevented: *bool) !void {
        const input = self.queue.pop() orelse return;
        defer events.Queue.release(self.allocator, input);
        self.deliver(input, prevented) catch |err| {
            self.stop(err);
            return err;
        };
        self.sweepListeners();
    }

    fn drain(self: *Document) !void {
        var unheard = false;
        while (self.queue.next != self.queue.items.items.len) try self.deliverNext(&unheard);
    }

    fn finish(self: *Document) void {
        if (self.stopped) {
            self.queue.clear(self.allocator);
            self.batch.reset();
        }
        self.sweepListeners();
        self.busy = false;
    }

    pub fn commit(self: *Document) !void {
        try self.running();
        if (self.busy) return error.Busy;
        self.busy = true;
        defer self.finish();
        try self.flush();
        try self.drain();
    }

    /// Commits only if something waits to be sent. For a host loop to call after
    /// its effects have run and before the frame is drawn. Inside an event or a
    /// batch it does nothing, as that sends the changes itself.
    pub fn commitPending(self: *Document) !void {
        try self.running();
        if (self.busy or (self.batch.ops.items.len == 0 and self.unheard.items.len == 0)) return;
        try self.commit();
    }

    fn flush(self: *Document) !void {
        if (self.unheard.items.len != 0) try self.tellUnheard();
        self.flushing = true;
        self.has_committed = true;
        defer self.flushing = false;
        defer self.batch.reset();
        if (self.consumer) |consumer| {
            if (consumer.apply(consumer.context, sdk.version, self.batch.ops.items.ptr, self.batch.ops.items.len) != 0) {
                self.stop(error.HostRejectedBatch);
                return error.HostRejectedBatch;
            }
        }
        try self.running();
    }

    pub const Storage = struct { live: usize, slots: usize, capacity: usize, listener_capacity: usize };

    pub fn storage(self: *const Document) Storage {
        var live: usize = 0;
        for (self.slots.items) |slot| live += @intFromBool(slot.live);
        return .{ .live = live, .slots = self.slots.items.len, .capacity = self.slots.capacity, .listener_capacity = self.listeners.capacity };
    }
};
