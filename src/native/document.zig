const std = @import("std");
pub const sdk = @import("batch.zig");
pub const events = @import("events.zig");

pub const Element = enum(u32) { column = 1, row, button, field, checkbox, scroll, heading };
pub const NodeType = enum { element, text, comment, fragment };
pub const Attribute = enum { disabled, checked, value };

pub fn AttributeValue(comptime key: Attribute) type {
    return switch (key) {
        .disabled, .checked => bool,
        .value => []const u8,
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

pub const Event = struct { target: Node, data: events.Data };
pub const Listener = struct { owner: u64, serial: u64 };
pub const Callback = *const fn (?*anyopaque, *Document, Event) anyerror!void;
pub const Cleanup = *const fn (?*anyopaque) void;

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
    text: ?[]const u8 = null,
    value: ?[]const u8 = null,
    disabled: ?bool = null,
    checked: ?bool = null,

    fn visible(slot: Slot) bool {
        return slot.kind == .element or slot.kind == .text;
    }
};
const Registration = struct {
    serial: u64,
    target: Node,
    kind: events.Kind,
    call: Callback,
    context: ?*anyopaque,
    cleanup: ?Cleanup,
    removed: bool = false,
};

var owners: std.atomic.Value(u64) = .init(0);

pub const Document = struct {
    allocator: std.mem.Allocator,
    owner: u64,
    slots: std.ArrayList(Slot) = .empty,
    listeners: std.ArrayList(Registration) = .empty,
    free_slot: ?Index = null,
    queue: events.Queue = .{},
    next_listener: u64 = 0,
    root: ?Index = null,
    batch: sdk.Batch,
    consumer: ?sdk.Consumer = null,
    busy: bool = false,
    stopped: bool = false,
    flushing: bool = false,
    has_committed: bool = false,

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
        for (self.listeners.items) |registration| {
            if (registration.cleanup) |cleanup| cleanup(registration.context);
        }
        self.listeners.deinit(self.allocator);
        for (self.slots.items) |slot| self.freeStrings(slot);
        self.slots.deinit(self.allocator);
        self.batch.reset();
        self.* = undefined;
    }

    fn freeStrings(self: *Document, slot: Slot) void {
        if (slot.text) |bytes| self.allocator.free(bytes);
        if (slot.value) |bytes| self.allocator.free(bytes);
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
                .detail = if (slot.kind == .text) @backingInt(sdk.Widget.label) else @backingInt(slot.element),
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
        try self.queueText(.text, node, value);
        self.allocator.free(old);
        slot.text = owned;
    }

    fn queueText(self: *Document, code: sdk.Code, node: Node, value: []const u8) !void {
        try self.batch.reserve(1);
        const copied = try self.batch.copy(value);
        self.batch.append(.{ .code = code, .target = node.nativeRef(), .bytes = copied.ptr, .len = copied.len });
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

    pub fn mount(self: *Document, node: Node) !void {
        try self.writable();
        const id = try self.index(node);
        const slot = self.slots.items[id];
        if (self.root != null or slot.parent != null or slot.kind != .element or slot.element != .column)
            return error.InvalidRoot;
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
        if (slots[child].visible()) {
            if (slots[parent].kind == .fragment) {
                if (had_native_parent) self.batch.append(.{ .code = .remove, .target = self.handle(child).nativeRef() });
            } else {
                var cursor = slots[child].prev;
                while (cursor) |prev| {
                    if (slots[prev].visible()) break;
                    cursor = slots[prev].prev;
                }
                const prev = self.nodeAt(cursor);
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

    fn singleChild(slot: Slot) bool {
        return slot.kind == .element and switch (slot.element) {
            .button, .heading, .scroll => true,
            else => false,
        };
    }

    fn validateChild(self: *const Document, parent: Index, child: Index) !void {
        const slots = self.slots.items;
        if (self.root == child) return error.InvalidChild;
        var cursor: ?Index = parent;
        while (cursor) |id| : (cursor = slots[id].parent) {
            if (id == child) return error.Cycle;
        }
        if (slots[parent].kind == .element and slots[parent].element == .heading and
            slots[child].kind == .element) return error.InvalidChild;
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
            .field, .checkbox => true,
            else => false,
        })) return error.InvalidParent;
        if (child == parent) return error.Cycle;
        if (before == child) return;

        const fragment = slots[child].kind == .fragment;
        const first = if (fragment) slots[child].first else child;
        const parent_connected = self.connected(parent);
        var required: usize = 0;
        var incoming_visible: usize = 0;
        var current = first;
        while (current) |id| : (current = if (fragment) slots[id].next else null) {
            try self.validateChild(parent, id);
            if (slots[id].visible()) {
                if (destination.kind != .fragment or
                    (slots[id].parent != null and slots[slots[id].parent.?].kind != .fragment)) required += 1;
                if (slots[id].parent != parent) incoming_visible += 1;
            }
            if (!parent_connected and self.connected(id)) required += try self.attachmentOps(id);
        }
        if (singleChild(destination) and incoming_visible != 0) {
            var count = incoming_visible;
            current = destination.first;
            while (current) |id| : (current = slots[id].next) {
                if (slots[id].visible()) count += 1;
            }
            if (count > 1) return error.ChildLimit;
        }
        try self.batch.reserve(required);
        current = first;
        while (current) |id| {
            const next = if (fragment) slots[id].next else null;
            self.place(parent, id, before);
            current = next;
        }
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
        try self.batch.reserve(@intFromBool(native) + try self.attachmentOps(id));
        self.unlink(id);
        if (self.root == id) self.root = null;
        if (native) self.batch.append(.{ .code = .remove, .target = node.nativeRef() });
        self.invalidateAttachment(id);
    }

    pub fn destroyTree(self: *Document, node: Node) !void {
        try self.writable();
        const top = try self.index(node);
        var count: usize = 0;
        var cursor: ?Index = top;
        while (cursor) |id| : (cursor = self.subtreeNext(top, id)) {
            if (self.slots.items[id].visible()) count += 1;
        }
        try self.batch.reserve(count);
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
            for (self.listeners.items) |*registration| {
                if (registration.target.eql(target)) registration.removed = true;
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
        if (!self.busy) self.sweepListeners();
    }

    fn attributeSlot(self: *const Document, node: Node, comptime key: Attribute) !Index {
        const id = try self.index(node);
        const slot = self.slots.items[id];
        if (slot.kind != .element or switch (key) {
            .value => slot.element != .field,
            .checked => slot.element != .checkbox,
            .disabled => false,
        }) return error.InvalidAttribute;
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
        const slot = &self.slots.items[try self.attributeSlot(node, key)];
        const previous = &@field(slot, @tagName(key));
        if (key == .value) {
            try validText(value);
            if (previous.*) |old| if (std.mem.eql(u8, old, value)) return;
            const owned = try self.allocator.dupe(u8, value);
            errdefer self.allocator.free(owned);
            try self.queueText(.value, node, value);
            if (previous.*) |old| self.allocator.free(old);
            previous.* = owned;
        } else {
            if (previous.* == value) return;
            try self.queueBool(node, key, value);
            previous.* = value;
        }
    }

    fn queueBool(self: *Document, node: Node, comptime key: Attribute, value: bool) !void {
        try self.batch.reserve(1);
        self.batch.append(.{
            .code = if (key == .disabled) .disabled else .checked,
            .target = node.nativeRef(),
            .detail = @intFromBool(value),
        });
    }

    pub fn removeAttribute(self: *Document, node: Node, comptime key: Attribute) !void {
        try self.writable();
        const slot = &self.slots.items[try self.attributeSlot(node, key)];
        const previous = &@field(slot, @tagName(key));
        const old = previous.* orelse return;
        if (key == .value) {
            try self.queueText(.value, node, "");
            self.allocator.free(old);
        } else {
            try self.queueBool(node, key, false);
        }
        previous.* = null;
    }

    pub fn addEventListener(self: *Document, target: Node, kind: events.Kind, call: Callback, context: ?*anyopaque, cleanup: ?Cleanup) !Listener {
        try self.writable();
        if (!supports(self.slots.items[try self.index(target)], kind)) return error.InvalidEventTarget;
        const serial = std.math.add(u64, self.next_listener, 1) catch return error.ListenerLimit;
        try self.listeners.append(self.allocator, .{
            .serial = serial,
            .target = target,
            .kind = kind,
            .call = call,
            .context = context,
            .cleanup = cleanup,
        });
        self.next_listener = serial;
        return .{ .owner = self.owner, .serial = serial };
    }

    pub fn removeEventListener(self: *Document, listener: Listener) !void {
        try self.writable();
        if (listener.owner != self.owner) return error.ForeignListener;
        for (self.listeners.items) |*registration| {
            if (registration.serial == listener.serial) {
                registration.removed = true;
                break;
            }
        }
        if (!self.busy) self.sweepListeners();
    }

    fn sweepListeners(self: *Document) void {
        var i: usize = 0;
        while (i < self.listeners.items.len) {
            if (self.listeners.items[i].removed) {
                const registration = self.listeners.orderedRemove(i);
                if (registration.cleanup) |cleanup| cleanup(registration.context);
            } else {
                i += 1;
            }
        }
    }

    fn connected(self: *const Document, id: Index) bool {
        var cursor = id;
        while (self.slots.items[cursor].parent) |parent| cursor = parent;
        return self.root == cursor;
    }

    fn supports(slot: Slot, kind: events.Kind) bool {
        if (slot.kind != .element) return false;
        return switch (kind) {
            .click => slot.element == .button or slot.element == .field,
            .edit => slot.element == .field,
            .toggle => slot.element == .checkbox,
        };
    }

    pub fn inputFor(self: *const Document, target: Node, data: events.Data) !sdk.Input {
        const id = try self.index(target);
        if (!self.connected(id)) return error.DetachedNode;
        return .{
            .kind = @backingInt(std.meta.activeTag(data)),
            .target = target.nativeRef(),
            .attachment = self.slots.items[id].attachment,
            .checked = if (data == .toggle) @intFromBool(data.toggle) else 0,
            .bytes = if (data == .edit) data.edit.ptr else null,
            .len = if (data == .edit) data.edit.len else 0,
        };
    }

    fn liveInput(self: *const Document, target: Node, attachment: u64) ?Index {
        const id = self.index(target) catch return null;
        if (self.slots.items[id].attachment != attachment or !self.connected(id)) return null;
        return id;
    }

    pub fn dispatch(self: *Document, input: sdk.Input) anyerror!void {
        try self.running();
        const target: Node = .init(self.owner, input.target);
        // Stale input never needs payload storage.
        const id = self.liveInput(target, input.attachment) orelse return;
        const kind = std.enums.fromInt(events.Kind, input.kind) orelse return;
        if (!supports(self.slots.items[id], kind)) return;
        switch (kind) {
            .edit => {
                if (input.bytes == null and input.len != 0) return;
                validText(input.payload()) catch return;
            },
            .toggle => if (input.checked > 1 or input.len != 0) return,
            .click => if (input.len != 0) return,
        }
        errdefer self.stopped = true;
        try self.queue.push(self.allocator, input);
        if (self.busy) return;
        self.busy = true;
        defer self.finish();
        try self.drain();
    }

    fn deliver(self: *Document, input: sdk.Input) !void {
        const target: Node = .init(self.owner, input.target);
        var cursor = self.liveInput(target, input.attachment) orelse return;
        while (true) {
            const slot = self.slots.items[cursor];
            if (slot.disabled == true) return;
            cursor = slot.parent orelse break;
        }
        const kind: events.Kind = @fromBackingInt(@intCast(input.kind));
        const data: events.Data = switch (kind) {
            .click => .click,
            .edit => .{ .edit = input.payload() },
            .toggle => .{ .toggle = input.checked != 0 },
        };
        const limit = self.listeners.items.len;
        var delivered = false;
        for (0..limit) |i| {
            const registration = self.listeners.items[i];
            if (registration.removed or !registration.target.eql(target) or registration.kind != kind) continue;
            try registration.call(registration.context, self, .{ .target = target, .data = data });
            delivered = true;
            try self.running();
            if (self.liveInput(target, input.attachment) == null) break;
        }
        if (delivered) try self.flush();
    }

    fn drain(self: *Document) !void {
        errdefer self.stopped = true;
        while (self.queue.pop()) |input| {
            defer events.Queue.release(self.allocator, input);
            try self.deliver(input);
            self.sweepListeners();
        }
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

    fn flush(self: *Document) !void {
        self.flushing = true;
        self.has_committed = true;
        defer self.flushing = false;
        defer self.batch.reset();
        if (self.consumer) |consumer| {
            if (consumer.apply(consumer.context, sdk.version, self.batch.ops.items.ptr, self.batch.ops.items.len) != 0) {
                self.stopped = true;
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
