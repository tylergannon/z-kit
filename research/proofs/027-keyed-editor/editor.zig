//! Hand translation of reference/editable-component.mjs. The model and
//! renderer belong to the host and must outlive the mounted component.
const std = @import("std");
const ui = @import("ui");
const rt = @import("runtime.zig");
const sig = @import("signals.zig");
const Store = sig.SignalStore;
const Task = sig.Task;

const root: rt.Tree = .{ .tag = "row", .children = &.{
    .{ .tag = "textfield" },
    .{ .tag = "label", .children = &.{.{ .text = " " }} },
} };
const root_1: rt.Tree = .{ .tag = "column" };

pub const State = struct { tasks: sig.Id };
pub const List = rt.Each(Row);

pub fn init(store: *Store) !State {
    const tasks = try store.a.alloc(Task, 3);
    errdefer store.a.free(tasks);
    tasks[0] = try store.task(10, "Pick pears");
    tasks[1] = try store.task(20, "Wash apples");
    tasks[2] = try store.task(30, "Slice peaches");
    return .{ .tasks = try store.source(.{ .tasks = tasks }) };
}

pub fn get(s: State, store: *Store) []const Task {
    return store.get(s.tasks, null).tasks;
}

pub fn swap(s: State, store: *Store) !void {
    const tasks = get(s, store);
    if (tasks.len != 3) return error.ExpectedThree;
    store.setTasks(s.tasks, try store.a.dupe(Task, &.{ tasks[1], tasks[0], tasks[2] }));
}

pub fn replace(s: State, store: *Store) !void {
    return replaceAt(s, store, 1);
}

pub fn replaceAt(s: State, store: *Store, index: usize) !void {
    const tasks = get(s, store);
    if (index >= tasks.len or tasks[index].id != 20) return error.ExpectedTask;
    const copy = try store.a.dupe(Task, tasks);
    errdefer store.a.free(copy);
    copy[index] = try store.task(20, "New apples");
    store.release(tasks[index].title);
    store.setTasks(s.tasks, copy);
}

// Additional export used by reference/check.mjs for insertions and removals.
// Only these records own title sources. Keep a source while its task survives.
pub fn select(s: State, store: *Store, ids: []const u32) !void {
    const old = get(s, store);
    const tasks = try store.a.alloc(Task, ids.len);
    errdefer store.a.free(tasks);
    var initialized: usize = 0;
    errdefer for (tasks[0..initialized]) |task| {
        for (old) |t| {
            if (t.id == task.id) break;
        } else store.release(task.title);
    };
    for (ids, tasks, 0..) |id, *task, i| {
        if (std.mem.indexOfScalar(u32, ids[0..i], id) != null) return error.DuplicateKey;
        task.* = for (old) |t| {
            if (t.id == id) break t;
        } else blk: {
            var buf: [10]u8 = undefined;
            break :blk try store.task(id, try std.mem.print(&buf, "{d}", .{id}));
        };
        initialized += 1;
    }
    for (old) |t| {
        if (std.mem.indexOfScalar(u32, ids, t.id) == null) store.release(t.title);
    }
    store.setTasks(s.tasks, tasks);
}

pub fn mount(s: State, store: *Store, r: *ui.Renderer, parent: ui.Id) !List {
    const column = try rt.fromTree(r, root_1);
    const list = try List.init(r, store, s.tasks, column);
    try r.insert(parent, column, null);
    return list;
}

pub const Row = struct {
    r: *ui.Renderer,
    store: *Store,
    item: sig.Id,
    root: ui.Id,
    field: ui.Id,
    text: ui.Id,

    pub fn mount(self: *Row, r: *ui.Renderer, store: *Store, item: sig.Id) !void {
        const row = try rt.fromTree(r, root);
        const field = r.getFirstChild(row).?;
        const label = r.getNextSibling(field).?;
        self.* = .{ .r = r, .store = store, .item = item, .root = row, .field = field, .text = r.getFirstChild(label).? };
        try r.addEventListener(field, "edit", .{ .ctx = self, .call = edit }, .{});
    }

    pub fn disconnect(self: *Row) void {
        if (self.r.isLive(self.field)) {
            self.r.removeEventListener(self.field, "edit", .{ .ctx = self, .call = edit }, .{}) catch unreachable;
        }
    }

    pub fn effect(self: *Row, reader: *sig.Effect) !void {
        const task = self.store.get(self.item, reader).item;
        const value = self.store.get(task.title, reader).title;
        try rt.setValue(self.r, self.field, value);
        try self.r.setText(self.text, value);
    }

    fn edit(ctx: *anyopaque, event: ui.Event) !void {
        const self: *Row = @ptrCast(@alignCast(ctx));
        const task = self.store.get(self.item, null).item;
        try self.store.setTitle(task.title, event.value);
    }
};
