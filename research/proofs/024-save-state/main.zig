// One dev-mode application. Ordinary bindings and keyed list code live here.
// Only the snapshot and startup functions know how a restart works.
const std = @import("std");
const c = @import("gtk");
const app = @import("app.zig");
const wire = @import("state.zig");

var state: app.State = .{};
var reason: []const u8 = "cold";
var input: wire.Buffer = undefined;
var win: *c.GtkWidget = undefined;
var query: *c.GtkEditable = undefined;
var draft: *c.GtkEditable = undefined;
var heading: *c.GtkLabel = undefined;
var status: *c.GtkLabel = undefined;
var list: *c.GtkListBox = undefined;
const kinds = [_][]const u8{ "pear", "plum", "lime", "kiwi", "fig" };
const size = 4 * kinds.len;
var keys: [size]u32 = undefined;
var count: usize = 0;
var rebuilding = false;

fn connect(obj: anytype, name: [*:0]const u8, callback: anytype) void {
    _ = c.g_signal_connect_data(@ptrCast(obj), name, @ptrCast(callback), null, null, 0);
}

fn setStatus() void {
    var buf: [128]u8 = undefined;
    c.gtk_label_set_text(status, app.summary(&buf, state).ptr);
}

fn choose(_: c.gpointer, row: ?*c.GtkListBoxRow, _: c.gpointer) callconv(.c) void {
    if (!rebuilding) state.selected = if (row) |r| keys[@intCast(c.gtk_list_box_row_get_index(r))] else 0;
}

fn rebuild() void {
    rebuilding = true;
    defer rebuilding = false;
    c.gtk_list_box_remove_all(list);
    count = 0;
    var selected: usize = 0;
    for (0..size) |i| {
        const id = if (app.reverse) size - i else i + 1;
        const kind = kinds[(id - 1) % kinds.len];
        if (std.mem.indexOf(u8, kind, state.query) == null) continue;
        var buf: [64]u8 = undefined;
        const label = std.mem.printSentinel(&buf, "{s} {s} {d}", .{ app.board, kind, id }, 0) catch unreachable;
        c.gtk_list_box_append(list, c.gtk_label_new(label.ptr));
        keys[count] = @intCast(id);
        if (id == state.selected) selected = count;
        count += 1;
    }
    state.selected = if (count == 0) 0 else keys[selected];
    if (count != 0) c.gtk_list_box_select_row(list, c.gtk_list_box_get_row_at_index(list, @intCast(selected)));
}

fn filterChanged(_: c.gpointer, _: c.gpointer) callconv(.c) void {
    state.query = std.mem.span(c.gtk_editable_get_text(query));
    rebuild();
}

fn edited(_: c.gpointer, _: c.gpointer) callconv(.c) void {
    state.draft = std.mem.span(c.gtk_editable_get_text(draft));
}

fn nextTask(_: c.gpointer, _: c.gpointer) callconv(.c) void {
    if (count != 0) {
        const row = c.gtk_list_box_get_selected_row(list);
        const idx: usize = @intCast(c.gtk_list_box_row_get_index(row));
        c.gtk_list_box_select_row(list, c.gtk_list_box_get_row_at_index(list, @intCast((idx + 1) % count)));
    }
    _ = c.gtk_widget_grab_focus(@ptrCast(@alignCast(draft)));
}

fn enter(_: c.gpointer, _: c.gpointer) callconv(.c) void {
    app.enter(&state);
    setStatus();
}

fn send(bytes: []const u8) void {
    if (c.write(1, bytes.ptr, bytes.len) != bytes.len) @panic("lost supervisor");
}

fn line(comptime fmt: []const u8, args: anytype) void {
    var buf: [2048]u8 = undefined;
    send(std.mem.print(&buf, fmt ++ "\n", args) catch unreachable);
}

fn snapshot(_: c.gpointer) callconv(.c) c.gboolean {
    var buf: wire.Buffer = undefined;
    const bytes = wire.encode(&buf, app.version, state) catch @panic("invalid fixture");
    line("{d}", .{bytes.len});
    send(bytes);
    return 1;
}

// Observations come from GTK's controls, separately from the state transfer.
var pending = true;
fn painted(_: c.gpointer, _: c.gpointer) callconv(.c) void {
    if (!pending) return;
    pending = false;
    var rows: [1024]u8 = undefined;
    var used: usize = 0;
    var index: c_int = 0;
    while (c.gtk_list_box_get_row_at_index(list, index)) |r| : (index += 1) {
        const label: *c.GtkLabel = @ptrCast(c.gtk_list_box_row_get_child(r));
        used += (std.mem.print(rows[used..], "{s}{s}", .{ if (c.gtk_list_box_row_is_selected(r) != 0) "*" else "", c.gtk_label_get_text(label) }) catch unreachable).len;
        rows[used] = '|';
        used += 1;
    }
    line("{s}\t{s}\t{s}\t{s}\t{s}\t{s}", .{ reason, c.gtk_label_get_text(heading), c.gtk_editable_get_text(query), c.gtk_editable_get_text(draft), c.gtk_label_get_text(status), rows[0..used] });
}

fn observe(_: c.gpointer) callconv(.c) c.gboolean {
    pending = true;
    c.gtk_widget_queue_draw(win);
    return 1;
}

fn entry(root: *c.GtkBox, text: [:0]const u8) *c.GtkEditable {
    const widget = c.gtk_entry_new();
    c.gtk_editable_set_text(@ptrCast(widget), text.ptr);
    c.gtk_box_append(root, widget);
    return @ptrCast(widget);
}

fn activate(application: ?*c.GtkApplication, _: c.gpointer) callconv(.c) void {
    win = c.gtk_application_window_new(application).?;
    c.gtk_window_set_default_size(@ptrCast(win), 640, 680);
    const root: *c.GtkBox = @ptrCast(c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 4));
    heading = @ptrCast(c.gtk_label_new(app.heading));
    c.gtk_box_append(root, @ptrCast(@alignCast(heading)));
    query = entry(root, state.query);
    draft = entry(root, state.draft);
    status = @ptrCast(c.gtk_label_new(null));
    setStatus();
    c.gtk_box_append(root, @ptrCast(@alignCast(status)));
    list = @ptrCast(c.gtk_list_box_new());
    c.gtk_box_append(root, @ptrCast(@alignCast(list)));
    connect(list, "row-selected", &choose);
    connect(query, "changed", &filterChanged);
    connect(query, "activate", &nextTask);
    connect(draft, "changed", &edited);
    connect(draft, "activate", &enter);
    rebuild();
    c.gtk_window_set_child(@ptrCast(win), @ptrCast(root));
    c.gtk_window_present(@ptrCast(win));
    _ = c.gtk_widget_grab_focus(@ptrCast(@alignCast(if (state.query.len == 0) query else draft)));
    connect(c.gtk_widget_get_frame_clock(win), "after-paint", &painted);
    _ = c.g_unix_signal_add(c.SIGUSR1, &snapshot, null);
    _ = c.g_unix_signal_add(c.SIGUSR2, &observe, null);
}

pub fn main() !void {
    var n: usize = 0;
    while (n < input.len) {
        const got = c.read(0, input[n..].ptr, input.len - n);
        if (got < 0) return error.Read;
        if (got == 0) break;
        n += @intCast(got);
    }
    if (n > 0) {
        reason = "restored";
        state = wire.decode(app.State, app.version, input[0..n]) catch |err| fresh: {
            reason = @errorName(err);
            break :fresh .{};
        };
    }
    const application = c.gtk_application_new("dev.zkit.Save", c.G_APPLICATION_NON_UNIQUE);
    defer c.g_object_unref(application);
    connect(application, "activate", &activate);
    if (c.g_application_run(@ptrCast(application), 0, null) != 0) return error.GtkFailed;
}
