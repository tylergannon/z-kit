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
    try send(&doc, app.field, .{ .keydown = .{ .key = .enter } });
    try order(&doc, app.active, &.{ first, second, app.active_end });
    try send(&doc, app.field, .{ .edit = "Buy milk" });
    try send(&doc, app.field, .{ .keydown = .{ .key = .enter } });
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
    try send(&doc, app.field, .{ .keydown = .{ .key = .enter } });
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
