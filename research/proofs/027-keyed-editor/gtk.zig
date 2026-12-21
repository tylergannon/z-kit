//! Native driver and demo shell. Editor code is identical in both builds.
const std = @import("std");
const sdk = @import("sdk");
const ui = @import("ui");
const editor = @import("editor.zig");
const sig = @import("signals.zig");
const Id = ui.Id;
const Native = opaque {};
extern fn zgtk_new(ctx: *anyopaque, dispatch: sdk.ZvDispatch) ?*Native;
extern fn zgtk_free(h: *Native) void;
extern fn zgtk_apply(ctx: ?*anyopaque, ops: [*c]const sdk.ZvOp, count: usize) callconv(.c) c_int;
extern fn zgtk_show(h: *Native, root: Id) void;
extern fn zgtk_step(h: *Native) c_int;
extern fn zgtk_frame(*Native) void;
extern fn zgtk_events(*Native) c_uint;
extern fn zgtk_batches(*Native) c_uint;
extern fn zgtk_widget(*Native, Id) ?*anyopaque;
extern fn zgtk_text(*Native, Id) [*:0]const u8;
extern fn zgtk_first(*Native, Id) Id;
extern fn zgtk_next(*Native, Id) Id;
extern fn zgtk_click(*Native, Id) void;
extern fn zgtk_type(*Native, Id, [*:0]const u8, c_int) void;
extern fn zgtk_select(*Native, Id, c_int, c_int) void;
extern fn zgtk_focused(*Native, Id) c_int;
extern fn zgtk_selected(*Native, Id, c_int, c_int) c_int;

const Window = struct {
    h: *Native,
    r: ui.Renderer,
    store: sig.SignalStore,
    state: editor.State,
    list: editor.List,
    buttons: [3]Id,
    failure: ?anyerror = null,

    fn init(w: *Window, a: std.mem.Allocator) !void {
        w.h = zgtk_new(w, dispatch) orelse return error.NoGtkDisplay;
        errdefer zgtk_free(w.h);
        w.failure = null;
        w.r = .init(a, .{ .ctx = w.h, .apply_ops = zgtk_apply });
        errdefer w.r.deinit();
        w.store = .{ .a = a };
        errdefer w.store.deinit();
        w.state = try editor.init(&w.store);
        const root = try w.r.createElement("column");
        try w.r.insert(root, try w.r.createText("Edit a task to update its title"), null);
        w.list = try editor.mount(w.state, &w.store, &w.r, root);
        errdefer w.list.deinit();
        const labels = [_][]const u8{ "Swap first two", "Replace task 20", "Remove or restore task 20" };
        for (&w.buttons, labels) |*button, label| {
            button.* = try w.r.createElement("button");
            try w.r.insert(button.*, try w.r.createText(label), null);
            try w.r.insert(root, button.*, null);
            try w.r.addEventListener(button.*, "click", .{ .ctx = w, .call = action }, .{});
        }
        try w.list.flush();
        zgtk_show(w.h, root);
    }

    fn deinit(w: *Window) void {
        zgtk_free(w.h);
        w.list.deinit();
        w.store.deinit();
        w.r.deinit();
    }

    fn action(ctx: *anyopaque, event: ui.Event) !void {
        const w: *Window = @ptrCast(@alignCast(ctx));
        const tasks = editor.get(w.state, &w.store);
        if (event.target == w.buttons[0]) {
            if (tasks.len == 3) try editor.swap(w.state, &w.store) else try editor.select(w.state, &w.store, &.{ tasks[1].id, tasks[0].id });
        } else if (event.target == w.buttons[1]) {
            for (tasks, 0..) |task, i| if (task.id == 20) return editor.replaceAt(w.state, &w.store, i);
        } else if (tasks.len == 3) {
            try editor.select(w.state, &w.store, &.{ 10, 30 });
        } else {
            try editor.select(w.state, &w.store, &.{ tasks[0].id, 20, tasks[1].id });
        }
    }

    fn dispatch(ctx: ?*anyopaque, target: u32, name: [*c]const u8, value: [*c]const u8) callconv(.c) void {
        const w: *Window = @ptrCast(@alignCast(ctx.?));
        if (w.failure != null) return;
        w.r.dispatch(.{ .target = target, .name = std.mem.span(name), .value = std.mem.span(value) }) catch |err| {
            w.failure = err;
            return;
        };
        w.list.flush() catch |err| {
            w.failure = err;
        };
    }

    fn frame(w: *Window) !void {
        zgtk_frame(w.h);
        if (w.failure) |err| return err;
    }

    fn verify(w: *Window, expected: []const u32, title: []const u8) !void {
        const tasks = editor.get(w.state, &w.store);
        if (tasks.len != expected.len) return error.WrongCount;
        var child = zgtk_first(w.h, w.list.column);
        for (tasks, expected) |task, key| {
            const row = w.list.items.get(key).?.view;
            if (key != task.id or child != row.root) return error.WrongTask;
            const value = switch (key) {
                10 => "Pick pears",
                20 => title,
                30 => "Slice peaches",
                else => return error.WrongTask,
            };
            if (!std.mem.eql(u8, value, w.store.get(task.title, null).title)) return error.WrongModel;
            for ([_]Id{ row.field, row.text }) |node| {
                if (!std.mem.eql(u8, value, std.mem.span(zgtk_text(w.h, node)))) return error.WrongWidget;
            }
            child = zgtk_next(w.h, child);
        }
        if (child != 0) return error.ExtraRow;
    }
};

pub fn main(init: std.process.Init) !void {
    var w: Window = undefined;
    try w.init(std.heap.c_allocator);
    defer w.deinit();
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len == 2 and std.mem.eql(u8, args[1], "--keyboard")) return keyboard(&w);
    while (zgtk_step(w.h) != 0) if (w.failure) |err| return err;
}

fn keyboard(w: *Window) !void {
    try w.frame();
    const field = w.list.items.get(20).?.view.field;
    const widget = zgtk_widget(w.h, field).?;
    const titles = [_][]const u8{ "Wx apples", "Wy apples", "z apples" };
    for ("xyz", titles, 0..) |key, expected, i| {
        // No pointer click or refocus between the mutation and the keystroke.
        if (i == 2) {
            try editor.replace(w.state, &w.store);
            try w.list.flush();
            try w.frame();
            try w.verify(&.{ 10, 20, 30 }, "New apples");
            zgtk_select(w.h, field, 0, 3);
        } else {
            const end: c_int = if (i == 0) 4 else 2;
            zgtk_select(w.h, field, 1, end);
            try w.frame();
            try editor.swap(w.state, &w.store);
            try w.list.flush();
            try w.frame();
            if (zgtk_selected(w.h, field, 1, end) == 0) return error.LostSelection;
        }
        if (zgtk_widget(w.h, field) != widget or zgtk_focused(w.h, field) == 0) return error.LostEditor;
        const count = zgtk_events(w.h);
        std.debug.print("ready {c}\n", .{key});
        while (zgtk_events(w.h) == count) {
            if (zgtk_step(w.h) == 0) return error.Closed;
        }
        try w.frame();
        try w.verify(if (i == 0) &.{ 20, 10, 30 } else &.{ 10, 20, 30 }, expected);
        std.debug.print("key 20 model, entry and label agree on {s}\n", .{expected});
    }
    std.debug.print("GTK keyboard passed\n", .{});
}

test "retained editor follows replacement, native resources leave on deletion" {
    const t = std.testing;
    var w: Window = undefined;
    try w.init(t.allocator);
    defer w.deinit();
    try w.frame();
    const old = w.list.items.get(20).?.view;
    const widget = zgtk_widget(w.h, old.field).?;
    const batches = zgtk_batches(w.h);
    zgtk_click(w.h, w.buttons[0]);
    try w.frame();
    try w.verify(&.{ 20, 10, 30 }, "Wash apples");
    zgtk_click(w.h, w.buttons[1]);
    try w.frame();
    try w.verify(&.{ 20, 10, 30 }, "New apples");
    try t.expectEqual(widget, zgtk_widget(w.h, old.field).?);
    zgtk_type(w.h, old.field, "!", 3);
    try w.frame();
    try w.verify(&.{ 20, 10, 30 }, "New! apples");
    try t.expectEqual(batches + 3, zgtk_batches(w.h));
    zgtk_click(w.h, w.buttons[2]);
    try w.frame();
    try w.verify(&.{ 10, 30 }, "");
    for ([_]Id{ old.root, old.field, old.text }) |id| try t.expect(zgtk_widget(w.h, id) == null);
    zgtk_click(w.h, w.buttons[2]);
    try w.frame();
    try w.verify(&.{ 10, 20, 30 }, "20");
    try t.expectError(error.UnknownTarget, w.r.dispatch(.{ .target = old.field, .name = "edit", .value = "late" }));
    try w.verify(&.{ 10, 20, 30 }, "20");
}
