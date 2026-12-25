const std = @import("std");
const ui = @import("z_kit").native;
const Document = ui.Document;
const Node = ui.Node;
const Event = ui.Event;

const Undo = struct {
    row: Node,
    section: Node,
    successor: ?Node,
};

pub const Row = struct {
    checkbox: Node,
    field: Node,
    up: Node,
    down: Node,
    delete: Node,

    pub fn get(doc: *const Document, row: Node) !Row {
        const checkbox = (try doc.getFirstChild(row)).?;
        const field = (try doc.getNextSibling(checkbox)).?;
        const up = (try doc.getNextSibling(field)).?;
        const down = (try doc.getNextSibling(up)).?;
        const delete = (try doc.getNextSibling(down)).?;
        return .{ .checkbox = checkbox, .field = field, .up = up, .down = down, .delete = delete };
    }
};

pub const App = struct {
    field: Node = undefined,
    active: Node = undefined,
    completed: Node = undefined,
    active_end: Node = undefined,
    completed_end: Node = undefined,
    remaining: Node = undefined,
    undo_button: Node = undefined,
    clear_button: Node = undefined,
    pending: ?Undo = null,
    accepted_edits: usize = 0,
    last_edit: ?Node = null,

    pub fn mount(self: *App, doc: *Document) !void {
        const root = try doc.createElement(.column);
        try doc.setAttribute(root, .class, "todo");
        try doc.setAttribute(root, .gap, 10);
        const toolbar = try bar(doc, root);
        self.field = try element(doc, toolbar, .field);
        try doc.setAttribute(self.field, .grow, true);
        try self.listen(doc, self.field, .edit, edit);
        try self.listen(doc, self.field, .keydown, addOnEnter);
        _ = try self.button(doc, toolbar, "Add", add);

        const actions = try bar(doc, root);
        self.undo_button = try self.button(doc, actions, "Undo", undo);
        self.clear_button = try self.button(doc, actions, "Clear completed", clear);
        self.remaining = try label(doc, actions, "");

        const scroll = try element(doc, root, .scroll);
        try doc.setAttribute(scroll, .grow, true);
        const list = try section(doc, scroll);
        const active_heading = try element(doc, list, .heading);
        _ = try label(doc, active_heading, "Active");
        self.active = try section(doc, list);
        self.active_end = try doc.createComment("end active");
        try doc.insert(self.active, self.active_end, null);

        const completed_heading = try element(doc, list, .heading);
        _ = try label(doc, completed_heading, "Completed");
        self.completed = try section(doc, list);
        self.completed_end = try doc.createComment("end completed");
        try doc.insert(self.completed, self.completed_end, null);

        try self.seed(doc, self.active, self.active_end, &.{ "hello", "Plan the week" }, false);
        try self.seed(doc, self.completed, self.completed_end, &.{"Set up the list"}, true);
        try self.refresh(doc);
        try doc.mount(root);
    }

    fn element(doc: *Document, parent: Node, kind: ui.Element) !Node {
        const node = try doc.createElement(kind);
        try doc.insert(parent, node, null);
        return node;
    }

    fn section(doc: *Document, parent: Node) !Node {
        const node = try element(doc, parent, .column);
        try doc.setAttribute(node, .gap, 10);
        return node;
    }

    fn bar(doc: *Document, parent: Node) !Node {
        const node = try element(doc, parent, .row);
        try doc.setAttribute(node, .gap, 8);
        return node;
    }

    fn label(doc: *Document, parent: Node, title: []const u8) !Node {
        const node = try doc.createText(title);
        try doc.insert(parent, node, null);
        return node;
    }

    fn listen(self: *App, doc: *Document, node: Node, kind: ui.events.Kind, handler: ui.Callback) !void {
        _ = try doc.addEventListener(node, kind, handler, self, null);
    }

    fn button(self: *App, doc: *Document, parent: Node, title: []const u8, handler: ui.Callback) !Node {
        const node = try element(doc, parent, .button);
        _ = try label(doc, node, title);
        try self.listen(doc, node, .click, handler);
        return node;
    }

    fn seed(self: *App, doc: *Document, into: Node, end: Node, titles: []const []const u8, checked: bool) !void {
        const fragment = try doc.createFragment();
        for (titles) |title| try doc.insert(fragment, try self.makeRow(doc, title, checked), null);
        try doc.insert(into, fragment, end);
        try doc.destroyTree(fragment);
    }

    pub fn makeRow(self: *App, doc: *Document, title: []const u8, checked: bool) !Node {
        const row = try doc.createElement(.row);
        try doc.setAttribute(row, .gap, 8);
        const checkbox = try element(doc, row, .checkbox);
        try doc.setAttribute(checkbox, .checked, checked);
        try self.listen(doc, checkbox, .toggle, toggle);
        const field = try element(doc, row, .field);
        try doc.setAttribute(field, .value, title);
        try doc.setAttribute(field, .grow, true);
        try self.listen(doc, field, .edit, edit);
        _ = try self.button(doc, row, "Up", up);
        _ = try self.button(doc, row, "Down", down);
        _ = try self.button(doc, row, "Delete", delete);
        return row;
    }

    fn app(context: ?*anyopaque) *App {
        return @ptrCast(@alignCast(context.?));
    }

    /// The document already holds what was typed.
    fn edit(context: ?*anyopaque, _: *Document, event: Event) !void {
        const self = app(context);
        self.accepted_edits += 1;
        self.last_edit = event.target;
    }

    fn trim(title: []const u8) []const u8 {
        var iter = (std.unicode.Utf8View.initUnchecked(title)).iterator();
        var start: ?usize = null;
        var end: usize = 0;
        while (true) {
            const at = iter.i;
            const cp = iter.nextCodepoint() orelse break;
            switch (cp) {
                0x09...0x0d, 0x20, 0x85, 0xa0, 0x1680, 0x2000...0x200a, 0x2028...0x2029, 0x202f, 0x205f, 0x3000 => {},
                else => {
                    if (start == null) start = at;
                    end = iter.i;
                },
            }
        }
        return title[start orelse end .. end];
    }

    fn addOnEnter(context: ?*anyopaque, doc: *Document, event: Event) !void {
        if (event.data.keydown.key == .enter and event.data.keydown.modifiers.isEmpty()) {
            try add(context, doc, event);
        }
    }

    fn add(context: ?*anyopaque, doc: *Document, _: Event) !void {
        const self = app(context);
        const title = trim((try doc.getAttribute(self.field, .value)) orelse "");
        if (title.len == 0) return;
        try doc.insert(self.active, try self.makeRow(doc, title, false), self.active_end);
        try doc.setAttribute(self.field, .value, "");
        try self.refresh(doc);
    }

    fn nextRow(doc: *const Document, first: ?Node) !?Node {
        var cursor = first;
        while (cursor) |node| : (cursor = try doc.getNextSibling(node)) {
            if (try doc.getNodeType(node) == .element) return node;
        }
        return null;
    }

    fn refreshSection(doc: *Document, list: Node) !usize {
        var count: usize = 0;
        var cursor = try nextRow(doc, try doc.getFirstChild(list));
        while (cursor) |row| {
            const parts = try Row.get(doc, row);
            cursor = try nextRow(doc, try doc.getNextSibling(row));
            try doc.setAttribute(parts.up, .disabled, count == 0);
            try doc.setAttribute(parts.down, .disabled, cursor == null);
            count += 1;
        }
        return count;
    }

    pub fn refresh(self: *App, doc: *Document) !void {
        const count = try refreshSection(doc, self.active);
        const completed = try refreshSection(doc, self.completed);
        var buffer: [64]u8 = undefined;
        try doc.setText(self.remaining, try std.fmt.bufPrint(&buffer, "{d} remaining", .{count}));
        try doc.setAttribute(self.undo_button, .disabled, self.pending == null);
        try doc.setAttribute(self.clear_button, .disabled, completed == 0);
    }

    fn up(_: ?*anyopaque, doc: *Document, event: Event) !void {
        const row = (try doc.getParent(event.target)).?;
        const list = (try doc.getParent(row)).?;
        var previous: ?Node = null;
        var cursor = try nextRow(doc, try doc.getFirstChild(list));
        while (cursor) |node| : (cursor = try nextRow(doc, try doc.getNextSibling(node))) {
            if (node == row) break;
            previous = node;
        }
        if (previous) |anchor| try doc.insert(list, row, anchor);
        _ = try refreshSection(doc, list);
    }

    fn down(_: ?*anyopaque, doc: *Document, event: Event) !void {
        const row = (try doc.getParent(event.target)).?;
        const list = (try doc.getParent(row)).?;
        if (try nextRow(doc, try doc.getNextSibling(row))) |next| {
            try doc.insert(list, row, try doc.getNextSibling(next));
            _ = try refreshSection(doc, list);
        }
    }

    fn toggle(context: ?*anyopaque, doc: *Document, event: Event) !void {
        const self = app(context);
        const row = (try doc.getParent(event.target)).?;
        const checked = event.data.toggle;
        const into, const end = if (checked)
            .{ self.completed, self.completed_end }
        else
            .{ self.active, self.active_end };
        if (try doc.getParent(row) != into) try doc.insert(into, row, end);
        try self.refresh(doc);
    }

    fn delete(context: ?*anyopaque, doc: *Document, event: Event) !void {
        const self = app(context);
        const row = (try doc.getParent(event.target)).?;
        const list = (try doc.getParent(row)).?;
        const successor = try doc.getNextSibling(row);
        if (self.pending) |old| try doc.destroyTree(old.row);
        try doc.remove(row);
        self.pending = .{ .row = row, .section = list, .successor = successor };
        try self.refresh(doc);
    }

    fn undo(context: ?*anyopaque, doc: *Document, _: Event) !void {
        const self = app(context);
        const pending = self.pending orelse return;
        var anchor = if (pending.section == self.active) self.active_end else self.completed_end;
        if (pending.successor) |candidate| {
            const parent = doc.getParent(candidate) catch null;
            if (parent == pending.section) anchor = candidate;
        }
        try doc.insert(pending.section, pending.row, anchor);
        self.pending = null;
        try self.refresh(doc);
    }

    fn clear(context: ?*anyopaque, doc: *Document, _: Event) !void {
        const self = app(context);
        while (try nextRow(doc, try doc.getFirstChild(self.completed))) |row| try doc.destroyTree(row);
        try self.refresh(doc);
    }
};
