// Linux-only GTK research fixture. No framework, renderer ABI or generic state codec.
const std = @import("std");
const c = @import("gtk");
const model = @import("state.zig");
const handlers = @import("handlers.zig");

var initial: model.State = undefined;
var window: *c.GtkWindow = undefined;
var draft: *c.GtkEditable = undefined;
var query: *c.GtkEditable = undefined;
var selection: *c.GtkSingleSelection = undefined;
var adjustment: *c.GtkAdjustment = undefined;
var filter: *c.GtkFilter = undefined;
var retried_scroll = false;
var stage: enum { first, restoring, idle, sample } = .first;

fn connect(object: anytype, name: [*:0]const u8, callback: anytype) void {
    _ = c.g_signal_connect_data(@ptrCast(object), name, @ptrCast(callback), null, null, 0);
}

fn write(comptime fmt: []const u8, args: anytype) void {
    var buf: [1024]u8 = undefined;
    const line = std.mem.print(&buf, fmt ++ "\n", args) catch unreachable;
    if (c.write(1, line.ptr, line.len) != line.len) @panic("lost supervisor");
}

fn text(field: *c.GtkEditable) []const u8 {
    return std.mem.span(c.gtk_editable_get_text(field));
}

fn value(object: c.gpointer) [*:0]const u8 {
    return c.gtk_string_object_get_string(@ptrCast(@alignCast(object)));
}

fn key(object: c.gpointer) u32 {
    if (object == null) return c.GTK_INVALID_LIST_POSITION;
    const row = std.mem.span(value(object));
    return std.fmt.parseInt(u32, row[5..], 10) catch unreachable;
}

fn matches(object: c.gpointer, _: c.gpointer) callconv(.c) c.gboolean {
    return @intFromBool(std.mem.indexOf(u8, std.mem.span(value(object)), text(query)) != null);
}

fn queryChanged(_: c.gpointer, _: c.gpointer) callconv(.c) void {
    c.gtk_filter_changed(filter, c.GTK_FILTER_CHANGE_DIFFERENT);
}

fn setup(_: c.gpointer, item: ?*c.GtkListItem, _: c.gpointer) callconv(.c) void {
    c.gtk_list_item_set_child(item, c.gtk_label_new(null));
}

fn bind(_: c.gpointer, item: ?*c.GtkListItem, _: c.gpointer) callconv(.c) void {
    const label = c.gtk_list_item_get_child(item);
    c.gtk_label_set_text(@ptrCast(label), value(c.gtk_list_item_get_item(item)));
}

fn report(tag: []const u8) void {
    const focus = c.gtk_window_get_focus(window);
    const focused = focus != null and c.gtk_widget_is_ancestor(focus, @ptrCast(@alignCast(draft))) != 0;
    // Tab-separated fields are only for the bounded, single-line test strings.
    write("{s}\t{d}\t{d}\t{d}\t{d}\t{d}\t{s}\t{d}\t{s}\t{d}\t{d}", .{
        tag,
        handlers.revision(),
        c.gtk_widget_get_width(@ptrCast(window)),
        c.gtk_widget_get_height(@ptrCast(window)),
        @intFromBool(focused),
        c.g_list_model_get_n_items(@ptrCast(selection)),
        text(query),
        key(c.gtk_single_selection_get_selected_item(selection)),
        text(draft),
        c.gtk_editable_get_position(draft),
        @as(u32, @intFromFloat(c.gtk_adjustment_get_value(adjustment))),
    });
}

fn afterPaint(_: c.gpointer, _: c.gpointer) callconv(.c) void {
    switch (stage) {
        .first => {
            report("first");
            // GTK only knows the scroll range once the list has been allocated.
            c.gtk_adjustment_set_value(adjustment, @floatFromInt(initial.scroll));
            stage = .restoring;
            c.gtk_widget_queue_draw(@ptrCast(window));
        },
        .restoring, .sample => {
            // A newly measured list shifted the requested 1000 px to 996
            // during allocation. Reapply once, then report whatever GTK did.
            if (stage == .restoring and !retried_scroll and
                c.gtk_adjustment_get_value(adjustment) != @as(f64, @floatFromInt(initial.scroll)))
            {
                retried_scroll = true;
                c.gtk_adjustment_set_value(adjustment, @floatFromInt(initial.scroll));
                c.gtk_widget_queue_draw(@ptrCast(window));
                return;
            }
            report(if (stage == .restoring) "ready" else "sample");
            stage = .idle;
        },
        .idle => {},
    }
}

// GLib dispatches these on the UI thread, outside signal context.
fn snapshot(_: c.gpointer) callconv(.c) c.gboolean {
    report("snapshot");
    return 1;
}

fn sample(_: c.gpointer) callconv(.c) c.gboolean {
    stage = .sample;
    c.gtk_widget_queue_draw(@ptrCast(window));
    return 1;
}

fn entry(root: *c.GtkBox, placeholder: [*:0]const u8, contents: [:0]const u8) *c.GtkEditable {
    const e = c.gtk_entry_new();
    c.gtk_entry_set_placeholder_text(@ptrCast(e), placeholder);
    c.gtk_editable_set_text(@ptrCast(e), contents.ptr);
    c.gtk_box_append(root, e);
    return @ptrCast(e);
}

fn activate(app: ?*c.GtkApplication, _: c.gpointer) callconv(.c) void {
    const w = c.gtk_application_window_new(app);
    window = @ptrCast(w);
    var buf: [64]u8 = undefined;
    const caption = std.mem.printSentinel(&buf, "Task editor  /  build {d}", .{handlers.revision()}, 0) catch unreachable;
    c.gtk_window_set_title(window, caption.ptr);
    c.gtk_window_set_default_size(window, 760, 560);
    const root: *c.GtkBox = @ptrCast(c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 8));
    c.gtk_box_append(root, c.gtk_label_new(caption.ptr));
    query = entry(root, "Filter", initial.query);
    draft = entry(root, "Unfinished edit", initial.draft);

    const rows = c.gtk_string_list_new(null);
    var row: [32]u8 = undefined;
    for (0..model.count) |i| c.gtk_string_list_append(rows, model.title(&row, @intCast(i)).ptr);
    filter = @ptrCast(@alignCast(c.gtk_custom_filter_new(&matches, null, null)));
    const shown = c.gtk_filter_list_model_new(@ptrCast(rows), filter);
    selection = c.gtk_single_selection_new(@ptrCast(shown)).?;
    connect(query, "changed", &queryChanged);
    const factory = c.gtk_signal_list_item_factory_new();
    connect(factory, "setup", &setup);
    connect(factory, "bind", &bind);
    const list = c.gtk_list_view_new(@ptrCast(selection), factory);
    const scroll = c.gtk_scrolled_window_new();
    c.gtk_scrolled_window_set_child(@ptrCast(scroll), list);
    c.gtk_widget_set_vexpand(scroll, 1);
    c.gtk_box_append(root, scroll);
    adjustment = c.gtk_scrolled_window_get_vadjustment(@ptrCast(scroll)).?;
    c.gtk_window_set_child(window, @ptrCast(root));

    // Resolve the stable key in the new filtered model, never a saved position.
    for (0..c.g_list_model_get_n_items(@ptrCast(shown))) |i| {
        const item = c.g_list_model_get_item(@ptrCast(shown), @intCast(i));
        defer c.g_object_unref(item);
        if (key(item) == initial.selected) {
            c.gtk_single_selection_set_selected(selection, @intCast(i));
            break;
        }
    }
    c.gtk_window_present(window);
    _ = c.gtk_widget_grab_focus(@ptrCast(@alignCast(draft)));
    c.gtk_editable_set_position(draft, initial.cursor);
    connect(c.gtk_widget_get_frame_clock(w), "after-paint", &afterPaint);
    _ = c.g_unix_signal_add(c.SIGUSR1, &snapshot, null);
    _ = c.g_unix_signal_add(c.SIGUSR2, &sample, null);
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len == 2 and std.mem.eql(u8, args[1], "--revision")) {
        write("{d}", .{handlers.revision()});
        return;
    }
    initial = try model.State.read(args[1..]);
    const app = c.gtk_application_new("dev.zkit.Restart", c.G_APPLICATION_NON_UNIQUE);
    defer c.g_object_unref(app);
    connect(app, "activate", &activate);
    if (c.g_application_run(@ptrCast(app), 0, null) != 0) return error.GtkFailed;
}
