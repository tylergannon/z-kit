const std = @import("std");
const ui = @import("z_kit").native;
const Record = @import("record.zig").Record;
const Document = ui.Document;
const Node = ui.Node;
const expect = std.testing.expect;
const equal = std.testing.expectEqual;
const strings = std.testing.expectEqualStrings;
const fails = std.testing.expectError;
const allocator = std.testing.allocator;

const First = struct {
    root: Node,
    entry: Node,
    editor: ?Node = null,

    fn mount(doc: *Document) !First {
        const root = try doc.createElement(.column);
        const entry = try doc.createElement(.field);
        try doc.insert(root, entry, null);
        const button = try doc.createElement(.button);
        try doc.insert(button, try doc.createText("Add"), null);
        try doc.insert(root, button, null);
        try doc.mount(root);
        return .{ .root = root, .entry = entry };
    }

    fn bind(self: *First, doc: *Document) !void {
        const button = (try doc.getLastChild(self.root)).?;
        _ = try doc.addEventListener(button, .click, add, self, null);
        _ = try doc.addEventListener(self.entry, .edit, edit, null, null);
    }

    fn add(context: ?*anyopaque, doc: *Document, _: ui.Event) !void {
        const self: *First = @ptrCast(@alignCast(context.?));
        const row = try doc.createElement(.row);
        const field = try doc.createElement(.field);
        try doc.setAttribute(field, .value, (try doc.getAttribute(self.entry, .value)).?);
        try doc.insert(row, field, null);
        try doc.insert(self.root, row, null);
        _ = try doc.addEventListener(field, .edit, edit, null, null);
        try doc.setAttribute(self.entry, .value, "");
        self.editor = field;
    }
};

fn edit(_: ?*anyopaque, doc: *Document, event: ui.Event) !void {
    try doc.setAttribute(event.target, .value, event.data.edit);
}

fn send(doc: *Document, node: Node, data: ui.events.Data) !void {
    try doc.dispatch(try doc.inputFor(node, data));
}

/// What a host sends when the user has changed the widget itself.
fn sendNative(doc: *Document, node: Node, data: ui.events.Data) !void {
    var input = try doc.inputFor(node, data);
    input.source = @backingInt(ui.sdk.InputSource.native);
    try doc.dispatch(input);
}

test "Commit: literal first interaction through the recording consumer" {
    var record = Record.init(allocator);
    defer record.deinit();
    var doc = Document.init(allocator);
    defer doc.deinit();
    try doc.bind(record.consumer());
    var first = try First.mount(&doc);
    try first.bind(&doc);
    try doc.commit();
    try send(&doc, first.entry, .{ .edit = "Buy milk" });
    try send(&doc, (try doc.getLastChild(first.root)).?, .click);
    try send(&doc, first.editor.?, .{ .edit = "Buy oat milk" });
    try equal(4, record.calls);
    try strings(@embedFile("fixtures/first-interaction.txt"), record.trace.written());
}

fn order(doc: *const Document, parent: Node, children: []const Node) !void {
    var cursor = try doc.getFirstChild(parent);
    for (children) |node| {
        try equal(node, cursor.?);
        try equal(parent, (try doc.getParent(node)).?);
        cursor = try doc.getNextSibling(node);
    }
    try equal(@as(?Node, null), cursor);
    try equal(if (children.len == 0) null else @as(?Node, children[children.len - 1]), try doc.getLastChild(parent));
}

test "Kinds, Order, Placement, Text and Attributes: literal tree trace" {
    var record = Record.init(allocator);
    defer record.deinit();
    var doc = Document.init(allocator);
    defer doc.deinit();
    try doc.bind(record.consumer());
    const root = try doc.createElement(.column);
    var one = [_]u8{ 'o', 'n', 'e' };
    const text = try doc.createText(&one);
    one[0] = 'x';
    const two = try doc.createText("two");
    const fragment = try doc.createFragment();
    const marker = try doc.createComment("end");
    const field = try doc.createElement(.field);
    try equal(.element, try doc.getNodeType(root));
    try equal(.text, try doc.getNodeType(text));
    try equal(.fragment, try doc.getNodeType(fragment));
    try equal(.comment, try doc.getNodeType(marker));
    try strings("end", try doc.getText(marker));
    try strings("one", try doc.getText(text));
    try fails(error.InvalidTextNode, doc.setText(marker, "new marker"));
    try doc.insert(root, marker, null);
    try doc.insert(fragment, text, null);
    try doc.insert(fragment, two, null);
    try order(&doc, fragment, &.{ text, two });
    try doc.insert(root, fragment, marker);
    try order(&doc, fragment, &.{});
    try order(&doc, root, &.{ text, two, marker });
    try doc.insert(root, field, two);
    try doc.insert(root, two, text);
    try doc.insert(root, two, two);
    try order(&doc, root, &.{ two, text, field, marker });
    var changed = [_]u8{ 'O', 'N', 'E' };
    try doc.setText(text, &changed);
    changed[0] = 'X';
    try strings("ONE", try doc.getText(text));
    var value = [_]u8{ 't', 'y', 'p', 'e', 'd' };
    try doc.setAttribute(field, .value, &value);
    value[0] = 'X';
    try strings("typed", (try doc.getAttribute(field, .value)).?);
    try expect(!try doc.hasAttribute(field, .disabled));
    const runtime_bool = (try doc.getParent(field)).? != root;
    try doc.setAttribute(field, .disabled, runtime_bool);
    try expect(try doc.hasAttribute(field, .disabled));
    try equal(@as(?bool, false), try doc.getAttribute(field, .disabled));
    try doc.removeAttribute(field, .disabled);
    try equal(@as(?bool, null), try doc.getAttribute(field, .disabled));
    try doc.removeAttribute(field, .value);
    try expect(!try doc.hasAttribute(field, .value));
    try fails(error.InvalidAttribute, doc.setAttribute(root, .checked, true));
    try fails(error.InvalidText, doc.setAttribute(field, .value, "nul\x00"));
    try fails(error.InvalidText, doc.setText(text, "\xff"));
    try doc.mount(root);
    try doc.commit();
    try doc.remove(field);
    try equal(@as(?Node, null), try doc.getParent(field));
    try doc.insert(root, field, marker);
    try doc.commit();
    try doc.destroyTree(field);
    try doc.commit();
    try strings(@embedFile("fixtures/document-operations.txt"), record.trace.written());
}

const Mutate = struct {
    calls: [16]u8 = undefined,
    count: usize = 0,
    next: ui.Listener = undefined,
    other: Node = undefined,

    fn log(self: *Mutate, call: u8) void {
        self.calls[self.count] = call;
        self.count += 1;
    }

    fn first(context: ?*anyopaque, doc: *Document, event: ui.Event) !void {
        const self: *Mutate = @ptrCast(@alignCast(context.?));
        self.log('a');
        if (std.mem.eql(u8, event.data.edit, "first")) {
            try doc.removeEventListener(self.next);
            _ = try doc.addEventListener(event.target, .edit, late, self, null);
            var owned = [_]u8{ 'n', 'e', 's', 't' };
            try send(doc, self.other, .{ .edit = &owned });
            owned[0] = 'X';
            try send(doc, event.target, .{ .edit = "retire" });
            try send(doc, event.target, .{ .edit = "stale" });
            try fails(error.Busy, doc.commit());
        } else {
            try strings("retire", event.data.edit);
        }
    }

    fn unexpected(_: ?*anyopaque, _: *Document, _: ui.Event) !void {
        return error.UnexpectedListener;
    }

    fn quiet(_: ?*anyopaque, _: *Document, _: ui.Event) !void {}

    fn otherInput(context: ?*anyopaque, _: *Document, event: ui.Event) !void {
        const self: *Mutate = @ptrCast(@alignCast(context.?));
        try strings("nest", event.data.edit);
        self.log('b');
    }

    fn late(context: ?*anyopaque, doc: *Document, event: ui.Event) !void {
        const self: *Mutate = @ptrCast(@alignCast(context.?));
        self.log('c');
        try doc.destroyTree(event.target);
        try strings("abac", self.calls[0..self.count]);
    }

    fn cleanup(context: ?*anyopaque) void {
        const self: *Mutate = @ptrCast(@alignCast(context.?));
        self.log('d');
    }
};

test "Listeners: bounded eligibility, ordered nested input, destruction and cleanup" {
    var state: Mutate = .{};
    var record = Record.init(allocator);
    defer record.deinit();
    var doc = Document.init(allocator);
    defer doc.deinit();
    try doc.bind(record.consumer());
    const root = try doc.createElement(.column);
    const field = try doc.createElement(.field);
    state.other = try doc.createElement(.field);
    try doc.insert(root, field, null);
    try doc.insert(root, state.other, null);
    try doc.mount(root);
    _ = try doc.addEventListener(field, .edit, Mutate.first, &state, Mutate.cleanup);
    state.next = try doc.addEventListener(field, .edit, Mutate.unexpected, &state, null);
    _ = try doc.addEventListener(state.other, .edit, Mutate.otherInput, &state, null);
    try doc.commit();
    try send(&doc, field, .{ .edit = "first" });
    try strings("abacd", state.calls[0..state.count]);
    try equal(4, record.calls);
    try fails(error.StaleNode, doc.getNodeType(field));
    const token = try doc.addEventListener(state.other, .click, Mutate.unexpected, null, null);
    try doc.removeEventListener(token);
    try send(&doc, state.other, .click);
    try equal(4, record.calls);
}

test "Retirement: detach epoch invalidates pre-delete edit after restoring the same field" {
    var doc = Document.init(allocator);
    defer doc.deinit();
    const root = try doc.createElement(.column);
    const row = try doc.createElement(.row);
    const field = try doc.createElement(.field);
    try doc.insert(row, field, null);
    try doc.insert(root, row, null);
    try doc.mount(root);
    _ = try doc.addEventListener(field, .edit, edit, null, null);
    const old = try doc.inputFor(field, .{ .edit = "late" });
    try doc.remove(row);
    try fails(error.DetachedNode, doc.inputFor(field, .{ .edit = "detached" }));
    try doc.insert(root, row, null);
    const fresh = try doc.inputFor(field, .{ .edit = "fresh" });
    try equal(old.target, fresh.target);
    try expect(old.attachment != fresh.attachment);
    try doc.dispatch(old);
    try equal(@as(?[]const u8, null), try doc.getAttribute(field, .value));
    try doc.dispatch(fresh);
    try strings("fresh", (try doc.getAttribute(field, .value)).?);
}

test "Commit: partial rejection stops input, tears down and never replays" {
    var record = Record.init(allocator);
    defer record.deinit();
    var doc = Document.init(allocator);
    defer doc.deinit();
    try doc.bind(record.consumer());
    const root = try doc.createElement(.column);
    const field = try doc.createElement(.field);
    try doc.insert(root, field, null);
    try doc.mount(root);
    _ = try doc.addEventListener(field, .edit, edit, null, null);
    try doc.commit();
    try doc.commit(); // Explicit empty commits still call the host once.
    try doc.setAttribute(field, .value, "first");
    try doc.setAttribute(field, .value, "second");
    record.reject_after = 1;
    const before = record.applied;
    try fails(error.HostRejectedBatch, doc.commit());
    try equal(before + 1, record.applied);
    try fails(error.DocumentStopped, doc.commit());
    try fails(error.DocumentStopped, send(&doc, field, .{ .edit = "blocked" }));
    try equal(3, record.calls);
    try strings("second", (try doc.getAttribute(field, .value)).?);
}

fn makeRow(doc: *Document, section: Node, anchor: ?Node) !struct { row: Node, field: Node } {
    const container = try doc.createElement(.row);
    const field = try doc.createElement(.field);
    try doc.setAttribute(field, .value, "middle");
    try doc.insert(container, field, null);
    _ = try doc.addEventListener(field, .edit, edit, null, null);
    try doc.insert(section, container, anchor);
    return .{ .row = container, .field = field };
}

test "Retirement: 10,000 fixed-population cycles reuse the original field slot" {
    var doc = Document.init(allocator);
    defer doc.deinit();
    const root = try doc.createElement(.column);
    _ = try makeRow(&doc, root, null);
    var middle = try makeRow(&doc, root, null);
    const last = try makeRow(&doc, root, null);
    try doc.mount(root);
    try doc.commit();
    const original = middle.field;
    const delayed = try doc.inputFor(original, .{ .edit = "retired" });
    var warm = doc.storage();
    for (0..10_000) |i| {
        try doc.destroyTree(middle.row);
        try doc.commit();
        middle = try makeRow(&doc, root, last.row);
        try doc.commit();
        const stats = doc.storage();
        if (i == 0) warm = stats else try equal(warm, stats);
        try equal(original.nativeRef().slot, middle.field.nativeRef().slot);
        try expect(original.nativeRef().generation != middle.field.nativeRef().generation);
        try doc.dispatch(delayed);
        try strings("middle", (try doc.getAttribute(middle.field, .value)).?);
    }
    try fails(error.StaleNode, doc.getParent(original));
    try equal(7, warm.slots);
    try equal(7, warm.live);
}

fn unchanged(doc: *Document, snapshot: []const ui.sdk.Op, payloads: []const []const u8) !void {
    const ops = doc.batch.ops.items;
    try equal(snapshot.len, ops.len);
    for (snapshot, ops, payloads) |old, actual, bytes| {
        try equal(old, actual);
        try strings(bytes, actual.payload());
    }
}

const FailMutation = enum { create, text, attribute, listener, place, fragment, retire };

test "Failure: individual allocation failures preserve the tree and every pending operation" {
    const long_text: [5120]u8 = @splat('x');
    inline for (std.enums.values(FailMutation)) |action| {
        var induced: usize = 0;
        var fail_offset: usize = 0;
        while (true) : (fail_offset += 1) {
            var fault: std.testing.FailingAllocator = .init(allocator, .{});
            var doc = Document.init(fault.allocator());
            defer doc.deinit();
            const root = try doc.createElement(.column);
            const field = try doc.createElement(.field);
            const title = try doc.createText("original");
            const last = try doc.createComment("end");
            const fragment = try doc.createFragment();
            var transfer: [5]Node = undefined;
            for (&transfer) |*node| {
                node.* = try doc.createText("transfer");
                try doc.insert(fragment, node.*, null);
            }
            try doc.insert(root, field, null);
            try doc.insert(root, title, null);
            try doc.insert(root, last, null);
            try doc.setAttribute(field, .value, "stable");
            try doc.mount(root);
            try doc.commit();

            // Fill the current operation buffer so reserve has to grow it.
            try doc.setText(title, "staged");
            var step: usize = 0;
            while (doc.batch.ops.items.len < doc.batch.ops.capacity) : (step += 1) {
                try doc.setText(title, if (step % 2 == 0) "a" else "b");
            }
            const text_before = try doc.getText(title);
            const ops = try allocator.dupe(ui.sdk.Op, doc.batch.ops.items);
            defer allocator.free(ops);
            const bytes = try allocator.alloc([]const u8, ops.len);
            defer allocator.free(bytes);
            var copied: usize = 0;
            defer for (bytes[0..copied]) |payload| allocator.free(payload);
            for (ops, bytes) |op, *payload| {
                payload.* = try allocator.dupe(u8, op.payload());
                copied += 1;
            }
            const live = doc.storage().live;
            // Use up what the batch arena holds in hand, so growing it has to ask for more.
            fault.fail_index = fault.alloc_index;
            fault.resize_fail_index = fault.resize_index;
            while (doc.batch.arena.allocator().alloc(u8, 1)) |_| {} else |err| try equal(error.OutOfMemory, err);
            fault.fail_index = fault.alloc_index + fail_offset;
            fault.resize_fail_index = fault.resize_index;
            const result: anyerror!void = switch (action) {
                .create => if (doc.createText(&long_text)) |_| {} else |err| err,
                .text => doc.setText(title, &long_text),
                .attribute => doc.setAttribute(field, .value, &long_text),
                .listener => if (doc.addEventListener(field, .edit, edit, null, null)) |_| {} else |err| err,
                .place => doc.insert(root, title, field),
                .fragment => doc.insert(root, fragment, title),
                .retire => doc.destroyTree(root),
            };
            if (result) |_| break else |err| try equal(error.OutOfMemory, err);
            induced += 1;
            try unchanged(&doc, ops, bytes);
            try order(&doc, root, &.{ field, title, last });
            try order(&doc, fragment, &transfer);
            try strings(text_before, try doc.getText(title));
            try strings("stable", (try doc.getAttribute(field, .value)).?);
            try equal(live, doc.storage().live);
            try equal(0, doc.listeners.items.len);
        }
        try expect(induced != 0);
    }
}

test "Failure: wrong anchors, cycles, foreign ownership and single-child limits leave everything unchanged" {
    var doc = Document.init(allocator);
    defer doc.deinit();
    var foreign = Document.init(allocator);
    defer foreign.deinit();
    const root = try doc.createElement(.column);
    const button = try doc.createElement(.button);
    const text = try doc.createText("button");
    const marker = try doc.createComment("end");
    const fragment = try doc.createFragment();
    const row = try doc.createElement(.row);
    const child = try doc.createElement(.column);
    const outside = try foreign.createElement(.row);
    try doc.insert(button, text, null);
    try doc.insert(button, marker, null);
    try doc.insert(row, child, null);
    try doc.insert(fragment, row, null);
    try doc.insert(root, button, null);
    const pending = try allocator.dupe(ui.sdk.Op, doc.batch.ops.items);
    defer allocator.free(pending);
    try fails(error.InvalidAnchor, doc.insert(root, fragment, marker));
    try fails(error.Cycle, doc.insert(child, fragment, null));
    try fails(error.ForeignNode, doc.insert(root, outside, null));
    try fails(error.ForeignNode, doc.insert(outside, row, null));
    try fails(error.ChildLimit, doc.insert(button, fragment, marker));
    try fails(error.InvalidParent, doc.insert(text, marker, null));
    try std.testing.expectEqualSlices(ui.sdk.Op, pending, doc.batch.ops.items);
    try order(&doc, root, &.{button});
    try order(&doc, button, &.{ text, marker });
    try order(&doc, fragment, &.{row});
    try order(&doc, row, &.{child});
}

test "Retirement: maximum slot generation stays retired and attachment exhaustion is atomic" {
    var doc = Document.init(allocator);
    defer doc.deinit();
    const root = try doc.createElement(.column);
    var field = try doc.createElement(.field);
    try doc.insert(root, field, null);
    try doc.mount(root);
    try doc.commit();
    const index = field.nativeRef().slot;
    // Seed the previous generation and reach the terminal generation by normal reuse.
    doc.slots.items[index].generation = std.math.maxInt(u32) - 1;
    const mask = @as(u128, std.math.maxInt(u32)) << 32;
    field = @fromBackingInt((@backingInt(field) & ~mask) | (@as(u128, std.math.maxInt(u32) - 1) << 32));
    try doc.destroyTree(field);
    const terminal = try doc.createElement(.field);
    try equal(index, terminal.nativeRef().slot);
    try equal(std.math.maxInt(u32), terminal.nativeRef().generation);
    try doc.insert(root, terminal, null);
    doc.slots.items[index].attachment = std.math.maxInt(u64);
    const pending = doc.batch.ops.items.len;
    try fails(error.AttachmentLimit, doc.remove(terminal));
    try equal(pending, doc.batch.ops.items.len);
    try order(&doc, root, &.{terminal});
    try doc.destroyTree(terminal);
    const new = try doc.createElement(.field);
    try expect(new.nativeRef().slot != index);
    try fails(error.StaleNode, doc.getNodeType(terminal));
}

test "Todo: recording consumer checks adding, moves, Undo fallback, Clear and shutdown with pending Undo" {
    const todo = @import("todo");
    var app: todo.App = .{};
    var record = Record.init(allocator);
    defer record.deinit();
    var doc = Document.init(allocator);
    defer doc.deinit();
    try doc.bind(record.consumer());
    try app.mount(&doc);
    try doc.commit();
    const first = (try doc.getFirstChild(app.active)).?;
    const second = (try doc.getNextSibling(first)).?;
    const completed = (try doc.getFirstChild(app.completed)).?;
    try order(&doc, app.active, &.{ first, second, app.active_end });
    try strings("2 remaining", try doc.getText(app.remaining));
    try equal(true, (try doc.getAttribute(app.undo_button, .disabled)).?);
    try send(&doc, app.field, .{ .edit = " \t\u{2003}" });
    try send(&doc, app.field, .activate);
    try order(&doc, app.active, &.{ first, second, app.active_end });
    try send(&doc, app.field, .{ .edit = "Buy milk" });
    try send(&doc, app.field, .activate);
    const added = (try doc.getNextSibling(second)).?;
    const parts = try todo.Row.get(&doc, added);
    try strings("", (try doc.getAttribute(app.field, .value)).?);
    try send(&doc, parts.field, .{ .edit = "Buy oat milk" });
    try send(&doc, parts.up, .click);
    try order(&doc, app.active, &.{ first, added, second, app.active_end });
    try send(&doc, parts.down, .click);
    try send(&doc, parts.checkbox, .{ .toggle = true });
    try order(&doc, app.completed, &.{ completed, added, app.completed_end });
    try strings("2 remaining", try doc.getText(app.remaining));
    try send(&doc, parts.checkbox, .{ .toggle = false });
    const first_parts = try todo.Row.get(&doc, first);
    const second_parts = try todo.Row.get(&doc, second);
    try send(&doc, first_parts.delete, .click);
    // The remembered successor moves into the other section before Undo.
    try send(&doc, second_parts.checkbox, .{ .toggle = true });
    try send(&doc, app.undo_button, .click);
    try order(&doc, app.active, &.{ added, first, app.active_end });
    try send(&doc, parts.delete, .click);
    try send(&doc, first_parts.delete, .click);
    try fails(error.StaleNode, doc.getNodeType(parts.field));
    try send(&doc, app.clear_button, .click);
    try order(&doc, app.completed, &.{app.completed_end});
    try fails(error.StaleNode, doc.getNodeType(second));
    try send(&doc, app.undo_button, .click);
    try order(&doc, app.active, &.{ first, app.active_end });
    try send(&doc, app.field, .{ .edit = "After Clear" });
    try send(&doc, app.field, .activate);
    const latest = (try doc.getNextSibling(first)).?;
    const latest_parts = try todo.Row.get(&doc, latest);
    try send(&doc, latest_parts.field, .{ .edit = "Still editing" });
    try strings("Still editing", (try doc.getAttribute(latest_parts.field, .value)).?);
    try send(&doc, latest_parts.delete, .click);
    try equal(latest, app.pending.?.row);
    try strings("1 remaining", try doc.getText(app.remaining));
    try equal(21, record.calls);
}

const ReentrantConsumer = struct {
    doc: *Document,
    field: Node,
    calls: usize = 0,
    nested: usize = 0,
    inside_apply: bool = false,

    fn apply(context: ?*anyopaque, version: u32, _: [*]const ui.sdk.Op, _: usize) callconv(.c) c_int {
        const self: *ReentrantConsumer = @ptrCast(@alignCast(context.?));
        if (version != ui.sdk.version or self.inside_apply) return 1;
        self.inside_apply = true;
        defer self.inside_apply = false;
        self.calls += 1;
        if (self.calls != 1) return 0;
        var value = [_]u8{ 'n', 'o', 'w' };
        send(self.doc, self.field, .{ .edit = &value }) catch return 1;
        value[0] = 'X';
        if (self.nested != 0) return 1;
        fails(error.Busy, self.doc.setAttribute(self.field, .value, "during native batch")) catch return 1;
        return 0;
    }

    fn onEdit(context: ?*anyopaque, doc: *Document, event: ui.Event) !void {
        const self: *ReentrantConsumer = @ptrCast(@alignCast(context.?));
        try expect(!self.inside_apply);
        self.nested += 1;
        try strings("now", event.data.edit);
        try edit(null, doc, event);
    }
};

test "Commit: input captured during apply owns its bytes and delivers after the batch returns" {
    var doc = Document.init(allocator);
    defer doc.deinit();
    const root = try doc.createElement(.column);
    const field = try doc.createElement(.field);
    try doc.insert(root, field, null);
    try doc.mount(root);
    var self: ReentrantConsumer = .{ .doc = &doc, .field = field };
    try doc.bind(.{ .context = &self, .apply = ReentrantConsumer.apply });
    _ = try doc.addEventListener(field, .edit, ReentrantConsumer.onEdit, &self, null);
    try doc.commit();
    try strings("now", (try doc.getAttribute(field, .value)).?);
    try equal(2, self.calls);
    try equal(1, self.nested);
}

const Fatal = struct {
    fn handler(_: ?*anyopaque, doc: *Document, event: ui.Event) !void {
        try send(doc, event.target, .{ .edit = "never delivered" });
        try doc.setAttribute(event.target, .value, "not committed");
        return error.HandlerStopped;
    }
};

test "Commit: a fatal handler discards queued input and stops the session before flushing" {
    var record = Record.init(allocator);
    defer record.deinit();
    var doc = Document.init(allocator);
    defer doc.deinit();
    try doc.bind(record.consumer());
    const root = try doc.createElement(.column);
    const field = try doc.createElement(.field);
    try doc.insert(root, field, null);
    try doc.mount(root);
    _ = try doc.addEventListener(field, .edit, Fatal.handler, null, null);
    try doc.commit();
    try send(&doc, field, .{ .edit = "\x00" }); // Invalid GTK text is ignored.
    var malformed = try doc.inputFor(field, .{ .edit = "" });
    malformed.bytes = null;
    malformed.len = 10;
    try doc.dispatch(malformed);
    try equal(1, record.calls);
    try fails(error.HandlerStopped, send(&doc, field, .{ .edit = "trigger" }));
    try fails(error.DocumentStopped, doc.commit());
    try fails(error.DocumentStopped, send(&doc, field, .{ .edit = "retry" }));
    try equal(1, record.calls);
}

test "IDs: getElementById tracks mount, detach, reinsert, destroy and rejects duplicates" {
    var doc = Document.init(allocator);
    defer doc.deinit();
    const root = try doc.createElement(.column);
    const row = try doc.createElement(.row);
    const btn = try doc.createElement(.button);
    try doc.setAttribute(btn, .id, "save");
    try fails(error.InvalidId, doc.setAttribute(btn, .id, ""));
    try equal(@as(?Node, null), doc.getElementById("save")); // not mounted yet
    try doc.insert(row, btn, null);
    try doc.insert(root, row, null);
    try doc.mount(root);
    try equal(@as(?Node, btn), doc.getElementById("save"));
    try equal(@as(?Node, null), doc.getElementById("missing"));

    // Duplicate ID on attached node fails without altering tree.
    const dup = try doc.createElement(.button);
    try doc.setAttribute(dup, .id, "save");
    try fails(error.DuplicateId, doc.insert(root, dup, null));
    try equal(@as(?Node, null), try doc.getParent(dup));
    try fails(error.DuplicateId, doc.setAttribute(row, .id, "save"));

    // Detach hides from lookup; reinsert restores.
    try doc.remove(row);
    try equal(@as(?Node, null), doc.getElementById("save"));
    try doc.insert(root, row, null);
    try equal(@as(?Node, btn), doc.getElementById("save"));

    // Destroy retires lookup permanently.
    try doc.destroyTree(row);
    try equal(@as(?Node, null), doc.getElementById("save"));
}

test "Events: bubbling path, stopPropagation, keydown modifiers, and target-only focus/blur" {
    const Trace = struct {
        entries: [16]u8 = undefined,
        len: usize = 0,
        stop_at_row: bool = false,
        last_key: ui.sdk.Key = .none,
        last_mods: ui.sdk.Modifiers = .{},
        expected_target: Node = undefined,
        row: Node = undefined,
        root: Node = undefined,

        fn push(self: *@This(), ch: u8) void {
            self.entries[self.len] = ch;
            self.len += 1;
        }

        fn onField(ctx: ?*anyopaque, _: *Document, ev: ui.Event) !void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            try equal(self.expected_target, ev.target);
            try equal(self.expected_target, ev.currentTarget);
            if (ev.data == .keydown) {
                self.last_key = ev.data.keydown.key;
                self.last_mods = ev.data.keydown.modifiers;
            }
            self.push('F');
        }

        fn onRow(ctx: ?*anyopaque, _: *Document, ev: ui.Event) !void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            try equal(self.expected_target, ev.target);
            try equal(self.row, ev.currentTarget);
            self.push('R');
            if (self.stop_at_row) ev.stopPropagation();
        }

        fn onRoot(ctx: ?*anyopaque, _: *Document, ev: ui.Event) !void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            try equal(self.expected_target, ev.target);
            try equal(self.root, ev.currentTarget);
            self.push('T');
        }
    };

    var record = Record.init(allocator);
    defer record.deinit();
    var doc = Document.init(allocator);
    defer doc.deinit();
    try doc.bind(record.consumer());
    const root = try doc.createElement(.column);
    const row = try doc.createElement(.row);
    const field = try doc.createElement(.field);
    try doc.insert(row, field, null);
    try doc.insert(root, row, null);
    try doc.mount(root);
    try doc.commit();

    var trace: Trace = .{ .expected_target = field, .row = row, .root = root };
    _ = try doc.addEventListener(field, .keydown, Trace.onField, &trace, null);
    _ = try doc.addEventListener(row, .keydown, Trace.onRow, &trace, null);
    _ = try doc.addEventListener(root, .keydown, Trace.onRoot, &trace, null);
    _ = try doc.addEventListener(field, .focus, Trace.onField, &trace, null);
    _ = try doc.addEventListener(row, .focus, Trace.onRow, &trace, null);
    _ = try doc.addEventListener(field, .blur, Trace.onField, &trace, null);
    _ = try doc.addEventListener(root, .blur, Trace.onRoot, &trace, null);

    // Keydown bubbles F -> R -> T in one commit with modifiers preserved.
    try send(&doc, field, .{ .keydown = .{ .key = .enter, .modifiers = .{ .ctrl = true, .shift = true } } });
    try strings("FRT", trace.entries[0..trace.len]);
    try equal(ui.sdk.Key.enter, trace.last_key);
    try expect(trace.last_mods.ctrl and trace.last_mods.shift and !trace.last_mods.alt);
    try equal(2, record.calls);

    // stopPropagation stops after row.
    trace.len = 0;
    trace.stop_at_row = true;
    try send(&doc, field, .{ .keydown = .{ .key = .escape } });
    try strings("FR", trace.entries[0..trace.len]);
    try equal(ui.sdk.Key.escape, trace.last_key);

    // Focus and blur are target-only and must NOT bubble to row/root.
    trace.len = 0;
    trace.stop_at_row = false;
    try send(&doc, field, .focus);
    try send(&doc, field, .blur);
    try strings("FF", trace.entries[0..trace.len]);
}

fn traced(record: *Record, from: usize) []const u8 {
    return record.trace.written()[from..];
}

test "Labels: text nodes are joined into the one native label through every change" {
    var record = Record.init(allocator);
    defer record.deinit();
    var doc = Document.init(allocator);
    defer doc.deinit();
    try doc.bind(record.consumer());
    const root = try doc.createElement(.column);
    const label = try doc.createElement(.label);
    const count = try doc.createText("3");
    const words = try doc.createText(" left");
    try doc.insert(label, try doc.createComment("anchor"), null);
    try doc.insert(label, count, null);
    try doc.insert(label, words, null);
    try doc.insert(root, label, null);
    try doc.mount(root);
    try doc.commit();
    try expect(std.mem.indexOf(u8, record.trace.written(), "text 1 \"3 left\"\n") != null);
    var from = record.trace.written().len;
    try doc.setText(count, "2");
    try doc.insert(label, words, count);
    try doc.remove(count);
    try doc.insert(root, words, null);
    try doc.commit();
    try strings(
        \\commit
        \\text 2 "2"
        \\text 1 "2 left"
        \\place 3 in 1 after -
        \\text 1 " left2"
        \\remove 2
        \\attachment 2 2
        \\text 1 " left"
        \\place 3 in 0 after 1
        \\text 1 ""
        \\
    , traced(&record, from));
    try doc.insert(label, count, null);
    try doc.commit();
    from = record.trace.written().len;
    try doc.destroyTree(count);
    try doc.commit();
    try strings("commit\ndestroy 2\ntext 1 \"\"\n", traced(&record, from));
    try fails(error.InvalidChild, doc.insert(label, try doc.createElement(.button), null));
}

test "Attributes: each belongs to certain elements, and unset differs from zero" {
    var record = Record.init(allocator);
    defer record.deinit();
    var doc = Document.init(allocator);
    defer doc.deinit();
    try doc.bind(record.consumer());
    const box = try doc.createElement(.row);
    const label = try doc.createElement(.label);
    const surface = try doc.createElement(.surface);
    try doc.setAttribute(box, .gap, 0);
    try doc.setAttribute(box, .gap, 0);
    try doc.removeAttribute(box, .gap);
    try doc.setAttribute(box, .class, "card");
    try doc.setAttribute(label, .@"align", .center);
    try doc.setAttribute(label, .wrap, .word_char);
    try doc.setAttribute(label, .ellipsize, .end);
    try doc.setAttribute(surface, .surface_kind, "chart");
    try doc.commit();
    try strings(
        \\commit
        \\create 0 row
        \\create 1 label
        \\create 2 surface
        \\attr 0 gap 0
        \\attr 0 gap unset
        \\attr 0 class "card"
        \\attr 1 align 2
        \\attr 1 wrap 2
        \\attr 1 ellipsize 3
        \\attr 2 surface_kind "chart"
        \\
    , record.trace.written());
    try fails(error.InvalidAttribute, doc.setAttribute(label, .gap, 1));
    try fails(error.InvalidAttribute, doc.setAttribute(box, .wrap, .word));
    try fails(error.InvalidAttribute, doc.setAttribute(box, .focusable, true));
    try fails(error.InvalidNumber, doc.setAttribute(box, .min_width, std.math.maxInt(u32)));
    try fails(error.InvalidParent, doc.insert(surface, label, null));
}

test "Composition: child limits, and a popover that takes no place among its siblings" {
    var record = Record.init(allocator);
    defer record.deinit();
    var doc = Document.init(allocator);
    defer doc.deinit();
    try doc.bind(record.consumer());
    const split = try doc.createElement(.split);
    for (0..2) |_| try doc.insert(split, try doc.createElement(.column), null);
    try fails(error.ChildLimit, doc.insert(split, try doc.createElement(.column), null));
    const button = try doc.createElement(.button);
    const popover = try doc.createElement(.popover);
    try fails(error.InvalidRoot, doc.mount(popover));
    try fails(error.InvalidChild, doc.insert(split, popover, null));
    try doc.insert(button, popover, null);
    try doc.commit();
    const from = record.trace.written().len;
    try doc.insert(button, try doc.createText("More"), null);
    try doc.commit();
    try strings("commit\ncreate 6 text \"More\"\nplace 6 in 4 after -\n", traced(&record, from));
    try fails(error.ChildLimit, doc.insert(button, try doc.createElement(.icon), null));
}

test "Commands: happen in batch order, on mounted elements that can answer" {
    var record = Record.init(allocator);
    defer record.deinit();
    var doc = Document.init(allocator);
    defer doc.deinit();
    try doc.bind(record.consumer());
    const root = try doc.createElement(.column);
    try doc.mount(root);
    try doc.commit();
    const from = record.trace.written().len;
    const field = try doc.createElement(.field);
    try fails(error.DetachedNode, doc.perform(field, .focus));
    try doc.insert(root, field, null);
    try doc.perform(field, .focus);
    try doc.perform(field, .select_all);
    try fails(error.InvalidCommand, doc.perform(field, .invalidate));
    try fails(error.InvalidCommand, doc.perform(root, .focus));
    try doc.commit();
    try strings("commit\ncreate 1 field\nplace 1 in 0 after -\nperform 1 focus\nperform 1 select_all\n", traced(&record, from));
}

const Refuse = struct {
    seen: usize = 0,

    /// Puts back what the user changed, as a rejecting or normalizing binding does.
    fn onInput(context: ?*anyopaque, doc: *Document, event: ui.Event) !void {
        const self: *Refuse = @ptrCast(@alignCast(context.?));
        self.seen += 1;
        switch (event.data) {
            .edit => {
                try strings("new", (try doc.getAttribute(event.target, .value)).?);
                try doc.setAttribute(event.target, .value, "old");
            },
            .toggle => {
                try equal(@as(?bool, false), try doc.getAttribute(event.target, .checked));
                try doc.setAttribute(event.target, .checked, true);
            },
            else => return error.UnexpectedEvent,
        }
    }
};

test "Input: what the user did is recorded first, so putting it back reaches the host" {
    var record = Record.init(allocator);
    defer record.deinit();
    var doc = Document.init(allocator);
    defer doc.deinit();
    try doc.bind(record.consumer());
    const root = try doc.createElement(.column);
    const field = try doc.createElement(.field);
    const check = try doc.createElement(.checkbox);
    try doc.insert(root, field, null);
    try doc.insert(root, check, null);
    try doc.setAttribute(field, .value, "old");
    try doc.setAttribute(check, .checked, true);
    try doc.mount(root);
    var refuse: Refuse = .{};
    const on_edit = try doc.addEventListener(field, .edit, Refuse.onInput, &refuse, null);
    _ = try doc.addEventListener(check, .toggle, Refuse.onInput, &refuse, null);
    try doc.commit();
    const from = record.trace.written().len;
    try sendNative(&doc, field, .{ .edit = "new" });
    try sendNative(&doc, check, .{ .toggle = false });
    try equal(2, refuse.seen);
    try strings("commit\nattr 1 value \"old\"\ncommit\nattr 2 checked 1\n", traced(&record, from));
    // Simulated input stands for the user's act too, so the widget is changed first.
    const simulated = record.trace.written().len;
    try send(&doc, check, .{ .toggle = false });
    try strings("commit\nattr 2 checked 0\nattr 2 checked 1\n", traced(&record, simulated));
    // With no listener the document still knows what the widget holds.
    try doc.removeEventListener(on_edit);
    try sendNative(&doc, field, .{ .edit = "typed" });
    try strings("typed", (try doc.getAttribute(field, .value)).?);
    // A write not yet sent will replace what the user typed, so it is what the document keeps.
    try doc.setAttribute(field, .value, "written");
    try sendNative(&doc, field, .{ .edit = "typed again" });
    try strings("written", (try doc.getAttribute(field, .value)).?);
}

test "Input: a disabled target hears that it lost the focus and nothing else" {
    var state: Mutate = .{};
    var doc = Document.init(allocator);
    defer doc.deinit();
    const root = try doc.createElement(.column);
    const field = try doc.createElement(.field);
    try doc.insert(root, field, null);
    try doc.mount(root);
    _ = try doc.addEventListener(field, .keydown, Mutate.unexpected, null, null);
    _ = try doc.addEventListener(field, .focus, Mutate.unexpected, null, null);
    const note = struct {
        fn blur(context: ?*anyopaque, _: *Document, _: ui.Event) !void {
            const self: *Mutate = @ptrCast(@alignCast(context.?));
            self.log('b');
        }
    };
    _ = try doc.addEventListener(field, .blur, note.blur, &state, null);
    try doc.setAttribute(root, .disabled, true);
    try send(&doc, field, .{ .keydown = .{ .key = .enter } });
    try send(&doc, field, .focus);
    try send(&doc, field, .blur);
    try strings("b", state.calls[0..state.count]);
}

const Hooked = struct {
    record: *Record,
    text: Node = undefined,
    settled: usize = 0,
    reported: ?anyerror = null,
    settle_error: bool = false,

    fn settle(context: ?*anyopaque, doc: *Document) !void {
        const self: *Hooked = @ptrCast(@alignCast(context.?));
        self.settled += 1;
        try fails(error.Busy, doc.commit());
        try doc.commitPending(); // Leaves it to the event being delivered.
        if (self.settle_error) return error.EffectFailed;
        try doc.setText(self.text, "after");
    }

    fn report(context: ?*anyopaque, err: anyerror) void {
        const self: *Hooked = @ptrCast(@alignCast(context.?));
        self.reported = err;
    }

    fn broken(_: ?*anyopaque, _: *Document, _: ui.Event) !void {
        return error.HandlerFailed;
    }
};

test "Hooks: effects join the event's batch, and a reported error does not end the document" {
    var record = Record.init(allocator);
    defer record.deinit();
    var doc = Document.init(allocator);
    defer doc.deinit();
    try doc.bind(record.consumer());
    var hooked: Hooked = .{ .record = &record };
    const root = try doc.createElement(.column);
    const button = try doc.createElement(.button);
    hooked.text = try doc.createText("before");
    try doc.insert(root, button, null);
    try doc.insert(root, hooked.text, null);
    try doc.mount(root);
    _ = try doc.addEventListener(button, .click, Hooked.broken, null, null);
    _ = try doc.addEventListener(root, .click, Mutate.quiet, null, null);
    try doc.commitPending();
    try doc.commitPending();
    try equal(1, record.calls);
    doc.hooks = .{ .context = &hooked, .settle = Hooked.settle, .report = Hooked.report };
    const from = record.trace.written().len;
    try send(&doc, button, .click);
    try equal(@as(?anyerror, error.HandlerFailed), hooked.reported);
    try strings("commit\ntext 2 \"after\"\n", traced(&record, from));
    hooked.settle_error = true;
    try send(&doc, button, .click);
    try equal(@as(?anyerror, error.EffectFailed), hooked.reported);
    try equal(2, hooked.settled);
    // The host's refusal is final whatever the hooks say.
    record.reject_after = 0;
    try doc.setText(hooked.text, "refused");
    try fails(error.HostRejectedBatch, doc.commitPending());
    try equal(@as(?anyerror, error.HostRejectedBatch), doc.failure);
    try fails(error.DocumentStopped, doc.commitPending());
}

const Count = struct {
    cleaned: usize = 0,
    calls: usize = 0,
    doc: *Document,
    own: ?ui.Listener = null,

    fn cleanup(context: ?*anyopaque) void {
        const self: *Count = @ptrCast(@alignCast(context.?));
        self.cleaned += 1;
        // A cleanup may give back its own token without harm.
        if (self.own) |token| self.doc.removeEventListener(token) catch unreachable;
    }

    fn call(context: ?*anyopaque, _: *Document, _: ui.Event) !void {
        const self: *Count = @ptrCast(@alignCast(context.?));
        self.calls += 1;
    }
};

test "Listeners: a spent token is harmless, and removal needs no memory or running document" {
    var fault: std.testing.FailingAllocator = .init(allocator, .{});
    var doc = Document.init(fault.allocator());
    defer doc.deinit();
    const root = try doc.createElement(.column);
    const button = try doc.createElement(.button);
    try doc.insert(root, button, null);
    try doc.mount(root);
    try doc.commit();
    var count: Count = .{ .doc = &doc };
    const first = try doc.addEventListener(button, .click, Count.call, &count, Count.cleanup);
    count.own = first;
    const middle = try doc.addEventListener(button, .click, Count.call, &count, null);
    _ = try doc.addEventListener(button, .click, Count.call, &count, null);
    fault.fail_index = fault.alloc_index;
    try doc.removeEventListener(first);
    try doc.removeEventListener(first);
    try equal(1, count.cleaned);
    try doc.removeEventListener(middle);
    fault.fail_index = std.math.maxInt(usize);
    // Takes the place the first two left; the old tokens must not reach it.
    const reused = try doc.addEventListener(button, .click, Count.call, &count, Count.cleanup);
    try expect(reused.index == middle.index or reused.index == first.index);
    try doc.removeEventListener(first);
    try doc.removeEventListener(middle);
    try send(&doc, button, .click);
    try equal(2, count.calls);
    // A teardown that cannot report its failure stops the document and keeps the reason.
    fault.fail_index = fault.alloc_index;
    fault.resize_fail_index = fault.resize_index;
    doc.discardTree(root);
    try equal(@as(?anyerror, error.OutOfMemory), doc.failure);
    fault.fail_index = std.math.maxInt(usize);
    doc.discardTree(root);
    try fails(error.DocumentStopped, doc.commit());
    try doc.removeEventListener(reused);
    try equal(2, count.cleaned);
}

test "Listeners: rows clean up their own as they go, and the storage is used again" {
    var doc = Document.init(allocator);
    defer doc.deinit();
    const root = try doc.createElement(.column);
    try doc.mount(root);
    var count: Count = .{ .doc = &doc };
    var rows: [300]Node = undefined;
    for (&rows) |*row| {
        row.* = try doc.createElement(.row);
        for (0..4) |_| _ = try doc.addEventListener(row.*, .click, Count.call, &count, Count.cleanup);
        try doc.insert(root, row.*, null);
    }
    const capacity = doc.storage().listener_capacity;
    var i = rows.len;
    while (i > 0) : (i -= 1) {
        try doc.destroyTree(rows[i - 1]);
        try equal((rows.len - i + 1) * 4, count.cleaned);
    }
    for (0..rows.len * 4) |_| _ = try doc.addEventListener(root, .click, Count.call, &count, null);
    try equal(capacity, doc.storage().listener_capacity);
}

/// Remembers the last event and does as it is told.
const Heard = struct {
    count: usize = 0,
    data: ui.events.Data = .click,
    from: Node = undefined,
    prevent: bool = false,

    fn call(context: ?*anyopaque, _: *Document, event: ui.Event) !void {
        const self: *Heard = @ptrCast(@alignCast(context.?));
        self.count += 1;
        self.data = event.data;
        self.from = event.target;
        if (self.prevent) event.preventDefault();
    }
};

fn addTo(doc: *Document, parent: Node, element: ui.Element) !Node {
    const node = try doc.createElement(element);
    try doc.insert(parent, node, null);
    return node;
}

test "Choices: one of a group, a list and a select, whoever makes the choice" {
    var doc: Document = .init(allocator);
    defer doc.deinit();
    const root = try doc.createElement(.column);
    var radios: [3]Node = undefined;
    for (&radios, [_][]const u8{ "view", "view", "other" }) |*radio, group| {
        radio.* = try addTo(&doc, root, .toggle);
        try doc.setAttribute(radio.*, .group, group);
        try doc.setAttribute(radio.*, .checked, true);
    }
    // The same name on another kind of control is another group.
    const box = try addTo(&doc, root, .checkbox);
    try doc.setAttribute(box, .checked, true);
    try doc.setAttribute(box, .group, "view");
    try equal(@as(?bool, false), try doc.getAttribute(radios[0], .checked));
    for ([_]Node{ radios[1], radios[2], box }) |on| try equal(@as(?bool, true), try doc.getAttribute(on, .checked));

    const list = try addTo(&doc, root, .list);
    var items: [3]Node = undefined;
    for (&items) |*item| item.* = try addTo(&doc, list, .list_item);
    const select = try addTo(&doc, root, .select);
    try doc.setAttribute(select, .choices, "Miles\nKilometres");
    const split = try addTo(&doc, root, .split);
    var heard: Heard = .{};
    _ = try doc.addEventListener(root, .change, Heard.call, &heard, null);
    try doc.mount(root);
    try doc.commit();

    try send(&doc, radios[0], .{ .toggle = true });
    try equal(@as(?bool, false), try doc.getAttribute(radios[1], .checked));
    try doc.setAttribute(items[0], .selected, true);
    try doc.setAttribute(items[1], .selected, true);
    try equal(@as(?bool, false), try doc.getAttribute(items[0], .selected));
    try send(&doc, items[2], .{ .change = .{ .selected = true } });
    try expect(heard.from == items[2] and heard.data.change.selected);
    try equal(@as(?bool, false), try doc.getAttribute(items[1], .selected));
    // One already chosen elsewhere takes over when it comes in.
    const late = try doc.createElement(.list_item);
    try doc.setAttribute(late, .selected, true);
    try doc.insert(list, late, items[0]);
    try equal(@as(?bool, false), try doc.getAttribute(items[2], .selected));

    try send(&doc, select, .{ .change = .{ .index = 1 } });
    try equal(@as(?u32, 1), try doc.getAttribute(select, .selected_index));
    try send(&doc, split, .{ .change = .{ .index = 240 } });
    try equal(@as(?u32, 240), try doc.getAttribute(split, .position));
    try equal(3, heard.count);

    // Out of place.
    try fails(error.InvalidChild, doc.insert(list, try doc.createElement(.row), null));
    try fails(error.InvalidChild, doc.insert(list, try doc.createText("words"), null));
    try fails(error.InvalidChild, doc.insert(root, try doc.createElement(.list_item), null));
    try fails(error.ChildLimit, blk: {
        _ = try addTo(&doc, items[0], .label);
        break :blk doc.insert(items[0], try doc.createElement(.label), null);
    });
}

test "Numbers: signed and fractional amounts cross as they are, and what is no number is refused" {
    var record = Record.init(allocator);
    defer record.deinit();
    var doc: Document = .init(allocator);
    defer doc.deinit();
    try doc.bind(record.consumer());
    const root = try doc.createElement(.column);
    const number = try addTo(&doc, root, .number);
    try doc.setAttribute(number, .min, -10.5);
    try doc.setAttribute(number, .max, 10);
    try doc.setAttribute(number, .step, 0.25);
    try doc.setAttribute(number, .amount, -2.75);
    const progress = try addTo(&doc, root, .progress);
    try doc.setAttribute(progress, .fraction, 0.375);
    var heard: Heard = .{};
    _ = try doc.addEventListener(number, .change, Heard.call, &heard, null);
    try doc.mount(root);
    try doc.commit();
    for ([_][]const u8{ "min -10.5", "max 10", "step 0.25", "amount -2.75", "fraction 0.375" }) |line|
        try expect(std.mem.indexOf(u8, record.trace.written(), line) != null);
    try send(&doc, number, .{ .change = .{ .amount = -0.5 } });
    try equal(-0.5, heard.data.change.amount);
    try equal(@as(?f64, -0.5), try doc.getAttribute(number, .amount));
    try fails(error.InvalidNumber, doc.setAttribute(number, .amount, std.math.nan(f64)));
    try fails(error.InvalidNumber, doc.setAttribute(number, .max, std.math.inf(f64)));
    try fails(error.InvalidNumber, doc.setAttribute(number, .step, 0));
    var forged = try doc.inputFor(number, .{ .change = .{ .amount = 1 } });
    forged.real = std.math.nan(f64);
    try doc.dispatch(forged);
    try equal(1, heard.count);
}

test "Keys: characters are told apart, reach the root from anywhere, and can be kept from the host" {
    var doc: Document = .init(allocator);
    defer doc.deinit();
    const root = try doc.createElement(.column);
    const button = try addTo(&doc, root, .button);
    var heard: Heard = .{ .prevent = true };
    _ = try doc.addEventListener(root, .keydown, Heard.call, &heard, null);
    try doc.mount(root);
    const find: ui.events.Data = .{ .keydown = .{ .key = .character, .character = 'f', .modifiers = .{ .ctrl = true } } };
    var input = try doc.inputFor(button, find);
    try equal(ui.sdk.Answer.prevent, doc.answer(&input));
    try equal(find, heard.data);
    heard.prevent = false;
    try equal(ui.sdk.Answer.proceed, doc.answer(&input));
    // A character that is none, or that a key of another name would not have.
    for ([_]u32{ 0, 0xD800, 0x110000 }) |bad| {
        input.value = bad;
        try doc.dispatch(input);
    }
    input.key = @backingInt(ui.sdk.Key.escape);
    input.value = 'f';
    try doc.dispatch(input);
    try equal(2, heard.count);
    doc.stop(error.Broken);
    try equal(ui.sdk.Answer.stop, doc.answer(&input));
}

test "Simulated input: it reaches the host unheard, the latest wins, and a disabled field takes none" {
    var record = Record.init(allocator);
    defer record.deinit();
    var doc: Document = .init(allocator);
    defer doc.deinit();
    try doc.bind(record.consumer());
    const root = try doc.createElement(.column);
    const field = try addTo(&doc, root, .search);
    try doc.mount(root);
    try doc.commit();
    try send(&doc, field, .{ .edit = "a" });
    try send(&doc, field, .{ .edit = "b" });
    try strings("b", (try doc.getAttribute(field, .value)).?);
    try equal(3, record.calls);
    try doc.setAttribute(root, .disabled, true);
    try doc.commit();
    try send(&doc, field, .{ .edit = "c" });
    try strings("b", (try doc.getAttribute(field, .value)).?);
    const long = try allocator.alloc(u8, ui.sdk.max_field_bytes + 1);
    defer allocator.free(long);
    @memset(long, 'x');
    try fails(error.TextTooLong, doc.setAttribute(field, .value, long));
    try doc.setAttribute(field, .value, long[1..]);
}

test "Windows: one hangs from its parent, takes no place there and tells of being closed" {
    var record = Record.init(allocator);
    defer record.deinit();
    var doc: Document = .init(allocator);
    defer doc.deinit();
    try doc.bind(record.consumer());
    try fails(error.InvalidRoot, doc.mount(try doc.createElement(.popover)));
    const root = try doc.createElement(.column);
    const window = try addTo(&doc, root, .window);
    const after = try addTo(&doc, root, .button);
    try doc.setAttribute(window, .open, true);
    try fails(error.InvalidAttribute, doc.setAttribute(window, .hidden, true));
    try fails(error.InvalidAttribute, doc.setAttribute(root, .anchor_x, 1));
    var heard: Heard = .{};
    _ = try doc.addEventListener(window, .toggle, Heard.call, &heard, null);
    try doc.mount(root);
    try doc.commit();
    var line: [64]u8 = undefined;
    const alone = try std.fmt.bufPrint(&line, "place {d} in {d} after -", .{ after.nativeRef().slot, root.nativeRef().slot });
    try expect(std.mem.indexOf(u8, record.trace.written(), alone) != null);
    try send(&doc, window, .{ .toggle = false });
    try equal(@as(?bool, false), try doc.getAttribute(window, .open));
    try equal(1, heard.count);
}

test "Listeners: a host is told once when it has to look out for an event, and when it no longer has" {
    var fault: std.testing.FailingAllocator = .init(allocator, .{});
    var record: Record = .init(allocator);
    defer record.deinit();
    var doc = Document.init(fault.allocator());
    defer doc.deinit();
    try doc.bind(record.consumer());
    const root = try doc.createElement(.column);
    const card = try doc.createElement(.row);
    try doc.insert(root, card, null);
    var count: Count = .{ .doc = &doc };
    const first = try doc.addEventListener(card, .drop, Count.call, &count, null);
    const second = try doc.addEventListener(card, .drop, Count.call, &count, null);
    const enter = try doc.addEventListener(card, .pointerenter, Count.call, &count, null);
    _ = try doc.addEventListener(card, .keydown, Count.call, &count, null);
    try doc.mount(root);
    try doc.commit();
    const said = struct {
        fn since(r: *Record, text: []const u8) !void {
            const trace = r.trace.written();
            var lines = std.mem.splitScalar(u8, trace, '\n');
            var got: std.ArrayList(u8) = .empty;
            defer got.deinit(allocator);
            while (lines.next()) |line| {
                if (!std.mem.startsWith(u8, line, "listen")) continue;
                try got.appendSlice(allocator, line);
                try got.append(allocator, ';');
            }
            try strings(text, got.items);
            r.trace.clearRetainingCapacity();
        }
    }.since;
    try said(&record, "listen 1 drop 1;listen 1 pointerenter 1;");

    // Taking one off allocates nothing, and is told with the next batch though nothing else changed.
    fault.fail_index = fault.alloc_index;
    try doc.removeEventListener(first);
    try doc.commitPending();
    try said(&record, "");
    try doc.removeEventListener(second);
    try doc.removeEventListener(enter);
    fault.fail_index = std.math.maxInt(usize);
    try doc.commitPending();
    try said(&record, "listen 1 drop 0;listen 1 pointerenter 0;");

    // One swapped for another leaves the host listening. One that goes with its element needs no word.
    const third = try doc.addEventListener(card, .drop, Count.call, &count, null);
    try doc.commit();
    record.trace.clearRetainingCapacity();
    try doc.removeEventListener(third);
    const fourth = try doc.addEventListener(card, .drop, Count.call, &count, null);
    try doc.commit();
    try said(&record, "listen 1 drop 1;");
    try doc.removeEventListener(fourth);
    try doc.destroyTree(card);
    try doc.commit();
    try said(&record, "");
}

test "Pointer and drop: entering is the target's own news, a drop is passed up with its text" {
    var state: Mutate = .{};
    var doc = Document.init(allocator);
    defer doc.deinit();
    const root = try doc.createElement(.column);
    const card = try doc.createElement(.row);
    try doc.insert(root, card, null);
    try doc.mount(root);
    const note = struct {
        fn call(context: ?*anyopaque, inner: *Document, event: ui.Event) !void {
            const self: *Mutate = @ptrCast(@alignCast(context.?));
            switch (event.data) {
                .pointerenter => self.log('e'),
                .pointerleave => self.log('l'),
                .drop => |drop| {
                    try strings("place:7", drop.payload);
                    self.log('d');
                },
                else => unreachable,
            }
            _ = inner;
        }
    }.call;
    for ([_]Node{ root, card }) |node| {
        for ([_]ui.events.Kind{ .pointerenter, .pointerleave, .drop }) |kind| _ = try doc.addEventListener(node, kind, note, &state, null);
    }
    try send(&doc, card, .pointerenter);
    try send(&doc, card, .{ .drop = .{ .payload = "place:7" } });
    try send(&doc, card, .pointerleave);
    try strings("eddl", state.calls[0..state.count]);

    // Empty text is no drop. A disabled element only hears that the pointer has gone.
    state.count = 0;
    try send(&doc, card, .{ .drop = .{ .payload = "" } });
    try doc.setAttribute(root, .disabled, true);
    try send(&doc, card, .pointerenter);
    try send(&doc, card, .{ .drop = .{ .payload = "place:7" } });
    try send(&doc, card, .pointerleave);
    try strings("l", state.calls[0..state.count]);

    // Taken out from under the pointer, it is told so then or when it is back. Entering is no news by then.
    try doc.setAttribute(root, .disabled, false);
    const left = try doc.inputFor(card, .pointerleave);
    const entered = try doc.inputFor(card, .pointerenter);
    try doc.remove(card);
    try doc.dispatch(left);
    try doc.dispatch(entered);
    try doc.insert(root, card, null);
    try doc.dispatch(left);
    try doc.dispatch(entered);
    try strings("lll", state.calls[0..state.count]);
    try doc.destroyTree(card);
    try doc.dispatch(left);
    try equal(3, state.count);
}

test "Attributes: what is dragged fits a field" {
    var doc = Document.init(allocator);
    defer doc.deinit();
    const row = try doc.createElement(.row);
    const long: [ui.sdk.max_field_bytes + 1]u8 = @splat('x');
    try doc.setAttribute(row, .draggable, long[1..]);
    try fails(error.TextTooLong, doc.setAttribute(row, .draggable, &long));
    try expect(!ui.supports(.popover, .draggable) and !ui.supports(.window, .draggable));
}

test "Windows: one can be the root, and holds one header besides one other element" {
    var doc = Document.init(allocator);
    defer doc.deinit();
    const window = try doc.createElement(.window);
    const body = try doc.createElement(.column);
    try doc.insert(window, body, null);
    const header = try doc.createElement(.header);
    try doc.insert(window, header, body);
    try fails(error.ChildLimit, doc.insert(window, try doc.createElement(.header), null));
    try fails(error.ChildLimit, doc.insert(window, try doc.createElement(.row), null));
    const both = try doc.createFragment();
    for ([_]ui.Element{ .header, .header }) |kind| try doc.insert(both, try doc.createElement(kind), null);
    try fails(error.ChildLimit, doc.insert(try doc.createElement(.window), both, null));
    try doc.insert(window, body, header);
    try doc.mount(window);
    try doc.commit();
    var other = Document.init(allocator);
    defer other.deinit();
    try fails(error.InvalidRoot, other.mount(try other.createElement(.popover)));
}
