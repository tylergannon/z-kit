//! One event -> one flush -> one patch batch. No renderer retains model addresses.
const std = @import("std");
const ui = @import("ui");
const list = @import("list");
const view = @import("frame");
pub const Frame = view.Frame;
const capacity = view.capacity;

const Pending = struct { id: list.Id, lifetime: u64, ticket: u32 };
const Counts = struct { runs: u32 = 0, calls: u32 = 0 };

pub const App = struct {
    model: list.Model,
    sinks: [view.cells]list.Sink = @splat(.{}),
    previous: [view.cells]Counts = @splat(.{}),
    tickets: [capacity]u32 = @splat(0),
    next: u32 = 1,
    pin_ticket: u32 = 0,
    lifetime: u64 = 0,
    pending: ?Pending = null,
    number: usize = 0,
    order_rev: ?u64 = null,
    pos_rev: ?u64 = null,
    pin_rev: ?u64 = null,
    was_visible: ?bool = null,

    // Heap placement is intentional. Views point into the sink array.
    pub fn create(allocator: std.mem.Allocator, policy: list.Policy) !*App {
        const app = try allocator.create(App);
        app.* = .{ .model = .init(allocator) };
        errdefer app.destroy();
        app.model.policy = policy;
        try app.seed();
        inline for (0..capacity) |i| {
            try app.attach(2 * i, ui.check(i));
            try app.attach(2 * i + 1, ui.score(i));
        }
        try app.attach(view.cursor_cell, ui.cursor);
        try app.show();
        return app;
    }

    pub fn destroy(self: *App) void {
        const allocator = self.model.gpa;
        self.model.deinit();
        allocator.destroy(self);
    }

    fn seed(self: *App) !void {
        self.next = 1;
        for (0..4) |i| try self.append(i == 2);
        self.model.selectPos(1);
        self.pinCurrent();
    }

    fn append(self: *App, done: bool) !void {
        const id = try self.model.insert(self.model.len(), .{ .done = done });
        self.tickets[id.slot] = self.next;
        self.next += 1;
    }

    fn pinCurrent(self: *App) void {
        const id = self.model.idAt(self.model.sel_pos) orelse return;
        if (!std.meta.eql(self.model.sel_id, @as(?list.Id, id))) self.lifetime += 1;
        self.model.selectId(id);
        self.pin_ticket = self.tickets[id.slot];
    }

    fn attach(self: *App, cell: usize, binding: list.Binding) !void {
        self.sinks[cell] = .{};
        self.previous[cell] = .{};
        const id = try self.model.mount(binding, &self.sinks[cell]);
        std.debug.assert(cell == id);
    }

    fn visible(self: *const App) bool {
        return self.model.views.items.len == view.cells;
    }

    fn show(self: *App) !void {
        std.debug.assert(!self.visible());
        try self.attach(view.pin_cell, ui.pin);
        self.lifetime += 1;
    }

    fn hide(self: *App) void {
        // This conditional is always the last view. No ViewId escapes this owner.
        std.debug.assert(self.visible());
        self.model.dispose(view.pin_cell);
        _ = self.model.views.pop();
        self.sinks[view.pin_cell] = .{};
        self.lifetime += 1;
    }

    fn reset(self: *App) !void {
        if (self.visible()) self.hide();
        while (self.model.idAt(0)) |id| try self.model.remove(id);
        self.pending = null;
        try self.seed();
        try self.show();
    }

    pub fn capture(self: *const App) ?Pending {
        if (!self.visible()) return null;
        const id = self.model.sel_id orelse return null;
        _ = self.model.get(id) orelse return null;
        return .{ .id = id, .lifetime = self.lifetime, .ticket = self.pin_ticket };
    }

    pub fn deliver(self: *App, event: Pending) !bool {
        if (!self.visible() or event.lifetime != self.lifetime or
            !std.meta.eql(self.model.sel_id, @as(?list.Id, event.id)) or self.model.get(event.id) == null) return false;
        try ui.togglePin(&self.model);
        return true;
    }

    fn act(self: *App, key: u8) ![]const u8 {
        const m = &self.model;
        const n = m.len();
        const pos = m.sel_pos;
        switch (key) {
            128...135 => {
                const clicked = key - 128;
                if (clicked >= m.len()) return "No task here";
                m.selectPos(clicked);
                try ui.toggleCursor(m);
                return "Selected and toggled task";
            },
            'r' => {
                try self.reset();
                return "Board restored";
            },
            'i' => {
                if (self.visible()) {
                    self.hide();
                    return "Pin detached";
                }
                try self.show();
                return "Pin attached";
            },
            'a' => {
                if (n == capacity) return "Board full";
                const old = m.relocations;
                try self.append(false);
                return if (m.relocations != old) "Added task and moved storage" else "Added task";
            },
            'b' => {
                self.pending = self.capture() orelse return "No live pin";
                return "Toggle queued for pinned task";
            },
            'v' => {
                const e = self.pending orelse return "Queue empty";
                self.pending = null;
                return if (try self.deliver(e)) "Queued toggle applied" else "Stale toggle rejected";
            },
            'f' => {
                if (self.capture() == null) return "No live pin";
                try ui.togglePin(m);
                return "Toggled pinned task";
            },
            else => {},
        }
        const id = m.idAt(pos) orelse return "Board empty";
        switch (key) {
            't' => {
                try ui.toggleCursor(m);
                return "Toggled current task";
            },
            '+' => {
                try ui.increment(m);
                return "Scored current task";
            },
            'p' => {
                self.pinCurrent();
                return "Pinned current task";
            },
            'x' => {
                try m.remove(id);
                m.selectPos(@min(pos, m.len() -| 1));
                return "Deleted current task";
            },
            'u', 'd' => {
                const dest = if (key == 'u') pos -| 1 else @min(n - 1, pos + 1);
                try m.move(pos, dest);
                return if (pos == dest) "Already at edge" else "Moved task, kept cursor in place";
            },
            '1'...'8' => if (key - '1' < n) m.selectPos(key - '1'),
            'j' => m.selectPos(@min(pos + 1, n - 1)),
            'k' => m.selectPos(pos -| 1),
            else => return error.UnknownCommand,
        }
        return "Selected row";
    }

    // Call once on mount, then once for each command. A failed flush publishes
    // no frame. The host terminates on OOM instead of replaying a partial edit.
    pub fn commit(self: *App, action: ?u8) !view.Batch {
        const message = if (action) |key| try self.act(key) else "Ready";
        try self.model.flush();
        self.number += 1;
        const m = &self.model;
        var result: view.Batch = .{
            .number = self.number,
            .message = message,
            .held = if (self.pending) |e| e.ticket else null,
            .attached = m.views.items.len,
        };
        if (self.order_rev != m.structure_rev) {
            var order: view.Order = .{ .len = m.len() };
            for (order.tickets[0..order.len], 0..) |*ticket, i| ticket.* = self.tickets[m.idAt(i).?.slot];
            result.order = order;
            self.order_rev = m.structure_rev;
        }
        if (self.pos_rev != m.sel_pos_rev) result.pos = m.sel_pos;
        if (self.pin_rev != m.sel_id_rev) result.pin_ticket = self.pin_ticket;
        if (self.was_visible != self.visible()) result.pin_visible = self.visible();
        self.pos_rev = m.sel_pos_rev;
        self.pin_rev = m.sel_id_rev;
        self.was_visible = self.visible();
        if (self.visible()) result.pin_reads = m.deps(view.pin_cell).len;
        for (0..result.attached) |i| {
            const bit = @as(u32, 1) << @intCast(i);
            const c: Counts = .{ .runs = self.model.evals(@intCast(i)), .calls = self.sinks[i].calls };
            if (self.previous[i].runs != c.runs) result.evaluated |= bit;
            if (self.previous[i].calls != c.calls) result.text[i] = self.sinks[i].last;
            self.previous[i] = c;
        }
        return result;
    }
};
