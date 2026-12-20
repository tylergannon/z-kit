//! Handwritten component output. The same functions run with or without GTK.
const std = @import("std");
const ui = @import("renderer.zig");
const Renderer = ui.Renderer;
const Id = ui.Id;

fn element(r: *Renderer, parent: Id, tag: []const u8) !Id {
    const id = try r.createElement(tag);
    try r.insert(parent, id, null);
    return id;
}

fn text(r: *Renderer, parent: Id, value: []const u8) !Id {
    const id = try r.createText(value);
    try r.insert(parent, id, null);
    return id;
}

fn button(r: *Renderer, parent: Id, label: []const u8, handler: ui.Handler) !Id {
    const id = try element(r, parent, "button");
    _ = try text(r, id, label);
    try r.addEventListener(id, "click", handler, .{});
    return id;
}

// A child component. Only the parent knows where its props came from.
pub const Summary = struct {
    root: Id,
    value: Id,

    fn mount(r: *Renderer, parent: Id) !Summary {
        const box = try element(r, parent, "row");
        _ = try text(r, box, "Total clicks");
        return .{ .root = box, .value = try text(r, box, "0") };
    }

    fn update(s: Summary, r: *Renderer, count: u32) !void {
        var buf: [16]u8 = undefined;
        try r.setText(s.value, try std.mem.print(&buf, "{d}", .{count}));
    }
};

pub const Row = struct { key: u32, root: Id, field: Id, move: Id };
pub const State = struct {
    count: u32 = 0,
    open: bool = false,
    order: [3]u32 = .{ 10, 20, 30 },
};

pub const App = struct {
    r: *Renderer,
    state: State = .{},
    root: Id,
    increment: Id,
    count: Id,
    entry: Id,
    preview: Id,
    clear: Id,
    toggle: Id,
    anchor: Id,
    panel: Id,
    list: Id,
    rows: [3]Row,
    summary: Summary,

    /// App and renderer stay at stable addresses until callbacks are disconnected.
    pub fn mount(self: *App, r: *Renderer) !void {
        self.r = r;
        self.state = .{};
        const handler: ui.Handler = .{ .ctx = self, .call = handle };
        self.root = try r.createElement("column");
        try r.setAttribute(self.root, "spacing", .{ .integer = 14 });
        const fragment = try r.createFragment();

        const counter = try element(r, fragment, "row");
        self.increment = try button(r, counter, "Add one", handler);
        self.count = try text(r, counter, "Count 0");

        const editor = try element(r, fragment, "row");
        self.entry = try element(r, editor, "textfield");
        try r.setAttribute(self.entry, "placeholder", .{ .string = "Type a note" });
        try r.addEventListener(self.entry, "edit", handler, .{});
        self.clear = try button(r, editor, "Clear", handler);
        try r.setAttribute(self.clear, "sensitive", .{ .boolean = false });
        const line = try element(r, fragment, "row");
        _ = try text(r, line, "Preview");
        self.preview = try text(r, line, "");

        self.toggle = try button(r, fragment, "Toggle details", handler);
        self.anchor = try r.createComment("if open");
        try r.insert(fragment, self.anchor, null);
        self.panel = try r.createElement("column");
        _ = try text(r, self.panel, "Details");
        self.summary = try Summary.mount(r, self.panel);

        _ = try text(r, fragment, "Edit a task, then move it");
        self.list = try element(r, fragment, "column");
        const names = [_][]const u8{ "Pick pears", "Wash apples", "Slice peaches" };
        for (&self.rows, self.state.order, names) |*row, key, title| {
            const box = try element(r, self.list, "row");
            var buf: [16]u8 = undefined;
            _ = try text(r, box, try std.mem.print(&buf, "#{d}", .{key}));
            const field = try element(r, box, "textfield");
            try r.setAttribute(field, "value", .{ .string = title });
            try r.addEventListener(field, "edit", handler, .{});
            row.* = .{ .key = key, .root = box, .field = field, .move = try button(r, box, "Move up", handler) };
        }
        try r.insert(self.root, fragment, null);
        try r.commit();
    }

    fn byKey(self: *App, key: u32) Row {
        for (self.rows) |row| if (row.key == key) return row;
        unreachable;
    }

    // A tiny keyed each block. Move one existing row, wrapping the first to the end.
    fn moveUp(self: *App, key: u32) !void {
        const order = &self.state.order;
        const i = std.mem.indexOfScalar(u32, order, key).?;
        const anchor = if (i == 0) null else self.byKey(order[i - 1]).root;
        try self.r.insert(self.list, self.byKey(key).root, anchor);
        if (i == 0) {
            std.mem.rotate(u32, order, 1);
        } else std.mem.swap(u32, &order[i], &order[i - 1]);
    }

    fn note(self: *App, value: []const u8) !void {
        try self.r.setAttribute(self.entry, "value", .{ .string = value });
        try self.r.setAttribute(self.clear, "sensitive", .{ .boolean = value.len > 0 });
        try self.r.setText(self.preview, value);
    }

    fn handle(ctx: *anyopaque, e: ui.Event) !void {
        const self: *App = @ptrCast(@alignCast(ctx));
        const r = self.r;
        if (e.target == self.increment) {
            self.state.count += 1;
            var buf: [32]u8 = undefined;
            try r.setText(self.count, try std.mem.print(&buf, "Count {d}", .{self.state.count}));
            if (self.state.open) try self.summary.update(r, self.state.count);
        } else if (e.target == self.entry) {
            try self.note(e.value);
        } else if (e.target == self.clear) {
            try self.note("");
        } else if (e.target == self.toggle) {
            self.state.open = !self.state.open;
            if (self.state.open) {
                try self.summary.update(r, self.state.count);
                try r.insert(self.root, self.panel, self.anchor);
            } else try r.remove(self.panel);
        } else for (self.rows) |row| {
            if (row.move == e.target) return self.moveUp(row.key);
            if (row.field == e.target) return r.setAttribute(row.field, "value", .{ .string = e.value });
        }
    }

    pub fn send(self: *App, event: ui.Event) !void {
        try self.r.dispatch(event);
        try self.r.commit();
    }
};
