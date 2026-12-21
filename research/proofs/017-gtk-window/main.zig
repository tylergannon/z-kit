//! One plain GTK 4 window, driven from Zig through GTK's C API.
//! No framework, no template compiler and no reactive store.
//!
//! The state lives in Zig: a text string, a list of items in order, and
//! which item is selected. The widgets are told about it. Every place where
//! a widget keeps its own copy of some of that state is marked "two owners".
const std = @import("std");
const c = @import("gtk");
const logic = @import("logic.zig");
const probe = @import("probe.zig");
pub const trace = @import("trace.zig");

pub const gpa = std.heap.c_allocator;

// ---------------------------------------------------------------- the state

/// One row of data. Zig owns it.
pub const Item = struct {
    id: u32,
    title: [:0]u8,
    /// GTK's lists hold reference-counted GTK objects, not Zig data. Each
    /// item therefore has one such object standing in for it. Zig keeps one
    /// reference and GTK's store keeps another.
    stand_in: *Row,
    /// The label of the row widget showing this item, while one exists.
    label: ?*c.GtkLabel = null,
};

/// The stand-in: a GTK object type registered from Zig, with one field.
pub const Row = extern struct { parent: c.GObject, item: ?*Item };
const RowClass = extern struct { parent: c.GObjectClass };

/// How the program writes the Zig string into the text field.
pub const Strategy = enum {
    /// Replace the whole text.
    naive,
    /// Replace the whole text, then put the cursor and selection back.
    restore,
    /// Remove and insert only the part that differs.
    diff,
    /// The same, and then put the cursor and selection where the edit moved
    /// the text they were in.
    follow,
};

pub const App = struct {
    // State held in Zig.
    query: std.ArrayList(u8) = .empty,
    items: std.ArrayList(*Item) = .empty,
    selected: ?*Item = null,
    next_id: u32 = 0,
    edits: u32 = 0,

    // Choices the probes switch between.
    strategy: Strategy = .follow,
    /// Ignore the field's "changed" signal while the program is the writer.
    guard: bool = true,
    /// Put the selection back on the item Zig says is selected.
    repair: bool = true,
    /// The Zig side rewrites every new text to upper case.
    force_upper: bool = false,
    /// Tell the filter whether a new query is narrower or wider than the old.
    hints: bool = true,
    /// Off while a probe looks at the text field alone.
    filtering: bool = true,
    rows: usize = 10_000,
    run_probe: bool = false,
    code_set_ms: u32 = 0,

    // True while the program itself is writing to a widget.
    writing_text: bool = false,
    writing_list: bool = false,

    // GTK objects.
    window: *c.GtkWindow = undefined,
    entry: *c.GtkEditable = undefined,
    status: *c.GtkLabel = undefined,
    store: *c.GListStore = undefined,
    filter: *c.GtkFilter = undefined,
    selection: *c.GtkSingleSelection = undefined,
    list: *c.GtkWidget = undefined,
    scroller: *c.GtkScrolledWindow = undefined,
    upper_check: *c.GtkCheckButton = undefined,
    buttons: [7]*c.GtkWidget = undefined,
};
pub var app: App = .{};

pub const Stats = struct {
    setups: u64 = 0,
    setup_ns: u64 = 0,
    binds: u64 = 0,
    bind_ns: u64 = 0,
    unbinds: u64 = 0,
    teardowns: u64 = 0,
    filter_asks: u64 = 0,
    repairs: u64 = 0,
    field_disagreed: u64 = 0,
    frames: u64 = 0,
    frame_started: u64 = 0,
    longest_frame_ns: u64 = 0,
    make_objects_ns: u64 = 0,
    first_splice_ns: u64 = 0,
    build_window_ns: u64 = 0,
};
pub var stats: Stats = .{};

// ------------------------------------------------------------ small helpers

fn oom() noreturn {
    @panic("out of memory");
}

pub fn write(text: []const u8) void {
    _ = c.write(1, text.ptr, text.len);
}

pub fn say(comptime fmt: []const u8, args: anytype) void {
    var buffer: [4096]u8 = undefined;
    write(std.mem.print(&buffer, fmt ++ "\n", args) catch buffer[0..]);
}

/// Nanoseconds on a clock that never goes backwards.
pub fn now() u64 {
    var ts: c.struct_timespec = undefined;
    _ = c.clock_gettime(c.CLOCK_MONOTONIC, &ts);
    return @as(u64, @intCast(ts.tv_sec)) * std.time.ns_per_s + @as(u64, @intCast(ts.tv_nsec));
}

/// Ask GTK to call `handler` when `instance` emits `signal`. Nothing checks
/// that the handler's parameters match what the signal passes.
pub fn connect(instance: anytype, signal: [*:0]const u8, handler: anytype) void {
    _ = c.g_signal_connect_data(@ptrCast(instance), signal, @ptrCast(handler), null, null, 0);
}

var row_type: c.GType = 0;
fn rowType() c.GType {
    if (row_type == 0) {
        row_type = c.g_type_register_static_simple(c.G_TYPE_OBJECT, "ZkRow", @sizeOf(RowClass), null, @sizeOf(Row), null, 0);
    }
    return row_type;
}

fn itemOf(object: c.gpointer) ?*Item {
    const row: *Row = @ptrCast(@alignCast(object orelse return null));
    return row.item;
}

pub fn newItem() *Item {
    const item = gpa.create(Item) catch oom();
    const stand_in: *Row = @ptrCast(@alignCast(c.g_object_new(rowType(), null)));
    item.* = .{ .id = app.next_id, .title = logic.makeTitle(gpa, app.next_id) catch oom(), .stand_in = stand_in };
    stand_in.item = item;
    app.next_id += 1;
    return item;
}

// ------------------------------------------------- 1. the two-way text field

pub const Caret = struct { cursor: c_int, bound: c_int };

/// Where the cursor is and where the selection started, in characters.
pub fn caret() Caret {
    var cursor: c_int = 0;
    var bound: c_int = 0;
    c.g_object_get(@ptrCast(app.entry), "cursor-position", &cursor, "selection-bound", &bound, @as(?*anyopaque, null));
    return .{ .cursor = cursor, .bound = bound };
}

pub fn fieldText() []const u8 {
    return std.mem.span(c.gtk_editable_get_text(app.entry));
}

/// GTK says the field's text changed. This fires for typing, and it also
/// fires before the program's own write to the field has returned.
fn onEntryChanged(_: ?*c.GtkEditable, _: c.gpointer) callconv(.c) void {
    const scope = trace.callback("field: \"changed\"", if (fieldText().len == 0) "(empty)" else fieldText());
    defer scope.end();
    if (app.guard and app.writing_text) return;
    if (std.mem.eql(u8, fieldText(), app.query.items)) return;
    setQuery(fieldText());
}

fn onCaretMoved(_: c.gpointer, _: c.gpointer, _: c.gpointer) callconv(.c) void {
    trace.saw("field: cursor or selection moved", "");
    if (trace.verbose and !app.writing_text) printState();
}

/// The one place the Zig string changes, whoever asked.
pub fn setQuery(text: []const u8) void {
    // Copy first. `text` may be the field's own buffer, or the old string.
    const old = gpa.dupe(u8, app.query.items) catch oom();
    defer gpa.free(old);
    const new = gpa.dupe(u8, text) catch oom();
    defer gpa.free(new);
    if (app.force_upper) logic.upper(new);
    app.query.clearRetainingCapacity();
    app.query.appendSlice(gpa, new) catch oom();
    pushQueryToField();
    refilter(old);
    updateStatus();
}

/// Make the field show the Zig string.
fn pushQueryToField() void {
    const want = gpa.dupeSentinel(u8, app.query.items, 0) catch oom();
    defer gpa.free(want);
    // After typing, the field already shows it. Writing it again would move
    // the cursor for nothing.
    if (std.mem.eql(u8, fieldText(), want)) return;

    const was_writing = app.writing_text;
    app.writing_text = true;
    defer app.writing_text = was_writing;
    switch (app.strategy) {
        .naive => {
            const scope = trace.call("gtk_editable_set_text");
            defer scope.end();
            c.gtk_editable_set_text(app.entry, want.ptr);
        },
        .restore => {
            const before = caret();
            {
                const scope = trace.call("gtk_editable_set_text");
                defer scope.end();
                c.gtk_editable_set_text(app.entry, want.ptr);
            }
            const scope = trace.call("gtk_editable_select_region");
            defer scope.end();
            c.gtk_editable_select_region(app.entry, before.bound, before.cursor);
        },
        .diff, .follow => {
            // `edit.inserted` is a slice of `want`, so it survives the calls.
            const edit = logic.diff(fieldText(), want).?;
            const before = caret();
            defer if (app.strategy == .follow) {
                const cursor = logic.follow(before.cursor, edit);
                const bound = logic.follow(before.bound, edit);
                const after = caret();
                if (after.cursor != cursor or after.bound != bound) {
                    const scope = trace.call("gtk_editable_select_region");
                    defer scope.end();
                    c.gtk_editable_select_region(app.entry, bound, cursor);
                }
            };
            if (edit.removed > 0) {
                const scope = trace.call("gtk_editable_delete_text");
                defer scope.end();
                c.gtk_editable_delete_text(app.entry, edit.start, edit.start + edit.removed);
            }
            if (edit.inserted.len > 0) {
                const scope = trace.call("gtk_editable_insert_text");
                defer scope.end();
                var at: c_int = edit.start;
                c.gtk_editable_insert_text(app.entry, edit.inserted.ptr, @intCast(edit.inserted.len), &at);
            }
        },
    }
    // Two owners: GTK may refuse or alter what it was given.
    if (!std.mem.eql(u8, fieldText(), want)) stats.field_disagreed += 1;
}

// ---------------------------------------------------- 2. the filtered list

/// GTK asks, once per row, whether the row passes the filter.
fn onFilterAsk(object: c.gpointer, _: c.gpointer) callconv(.c) c.gboolean {
    stats.filter_asks += 1;
    trace.saw("filter: asked whether one row matches", "");
    const item = itemOf(object) orelse return 0;
    return @intFromBool(logic.matches(item.title, app.query.items));
}

fn refilter(old: []const u8) void {
    const new = app.query.items;
    if (std.mem.eql(u8, old, new) or !app.filtering) return;
    var change: c.GtkFilterChange = c.GTK_FILTER_CHANGE_DIFFERENT;
    if (app.hints and std.ascii.startsWithIgnoreCase(new, old)) change = c.GTK_FILTER_CHANGE_MORE_STRICT;
    if (app.hints and std.ascii.startsWithIgnoreCase(old, new)) change = c.GTK_FILTER_CHANGE_LESS_STRICT;
    listWrite(struct {
        fn run(how: c.GtkFilterChange) void {
            const scope = trace.call("gtk_filter_changed");
            defer scope.end();
            c.gtk_filter_changed(app.filter, how);
        }
    }.run, change);
}

/// Run one change to the list with the selection guarded, then put the
/// selection back where Zig says it is.
fn listWrite(comptime change: anytype, argument: anytype) void {
    const was_writing = app.writing_list;
    app.writing_list = true;
    change(argument);
    app.writing_list = was_writing;
    if (!was_writing) settleSelection();
}

pub fn selectedByGtk() ?*Item {
    return itemOf(c.gtk_single_selection_get_selected_item(app.selection));
}

pub fn shownCount() u32 {
    return c.g_list_model_get_n_items(@ptrCast(app.selection));
}

/// The position of an item among the rows that pass the filter.
pub fn shownPositionOf(item: *Item) ?u32 {
    var position: u32 = 0;
    const n = shownCount();
    while (position < n) : (position += 1) {
        const object = c.g_list_model_get_item(@ptrCast(app.selection), position);
        c.g_object_unref(object);
        if (itemOf(object) == item) return position;
    }
    return null;
}

/// Two owners: GTK keeps its own idea of which row is selected and changes
/// it by itself when rows come and go.
fn settleSelection() void {
    const by_gtk = selectedByGtk();
    const want = app.selected orelse {
        app.selected = by_gtk;
        return;
    };
    if (by_gtk == want or !app.repair) return;
    const position = shownPositionOf(want) orelse return; // hidden by the filter
    stats.repairs += 1;
    app.writing_list = true;
    defer app.writing_list = false;
    const scope = trace.call("gtk_single_selection_set_selected");
    defer scope.end();
    c.gtk_single_selection_set_selected(app.selection, position);
}

fn onSelectionChanged(_: c.gpointer, _: c.guint, _: c.guint, _: c.gpointer) callconv(.c) void {
    var buffer: [48]u8 = undefined;
    const by_gtk = selectedByGtk();
    const detail = if (by_gtk) |item| std.mem.print(&buffer, "now item {d}", .{item.id}) catch "" else "now nothing";
    const scope = trace.callback("selection: \"selection-changed\"", detail);
    defer scope.end();
    // GTK reacting to the program's own list change. The Zig value stands.
    if (app.writing_list) return;
    app.selected = by_gtk;
    updateStatus();
}

fn onSelectedItemNotify(_: c.gpointer, _: c.gpointer, _: c.gpointer) callconv(.c) void {
    var buffer: [48]u8 = undefined;
    trace.saw("selection: the \"selected-item\" property changed", if (selectedByGtk()) |item| std.mem.print(&buffer, "now item {d}", .{item.id}) catch "" else "now nothing");
}

fn onItemsChanged(_: c.gpointer, position: c.guint, removed: c.guint, added: c.guint, _: c.gpointer) callconv(.c) void {
    var buffer: [64]u8 = undefined;
    const scope = trace.callback("list as shown: \"items-changed\"", std.mem.print(&buffer, "at {d}, {d} out, {d} in", .{ position, removed, added }) catch "");
    scope.end();
}

/// GTK wants one more row widget. It makes them only for rows near the
/// visible area and reuses them as the list scrolls.
fn onSetup(_: c.gpointer, object: c.gpointer, _: c.gpointer) callconv(.c) void {
    const started = now();
    const box = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 12);
    const id = c.gtk_label_new(null);
    c.gtk_label_set_xalign(@ptrCast(id), 1);
    c.gtk_label_set_width_chars(@ptrCast(id), 6);
    c.gtk_widget_add_css_class(id, "dim-label");
    const title = c.gtk_label_new(null);
    c.gtk_label_set_xalign(@ptrCast(title), 0);
    c.gtk_box_append(@ptrCast(box), id);
    c.gtk_box_append(@ptrCast(box), title);
    c.gtk_list_item_set_child(@ptrCast(object), box);
    stats.setup_ns += now() - started;
    stats.setups += 1;
    trace.saw("list: make a row widget (\"setup\")", "");
}

/// GTK wants a row widget to show a particular item.
fn onBind(_: c.gpointer, object: c.gpointer, _: c.gpointer) callconv(.c) void {
    const started = now();
    const item = itemOf(c.gtk_list_item_get_item(@ptrCast(object))) orelse return;
    const box = c.gtk_list_item_get_child(@ptrCast(object));
    var buffer: [16]u8 = undefined;
    const id = std.mem.printSentinel(&buffer, "{d}", .{item.id}, 0) catch unreachable;
    c.gtk_label_set_text(@ptrCast(c.gtk_widget_get_first_child(box)), id.ptr);
    const title: *c.GtkLabel = @ptrCast(c.gtk_widget_get_last_child(box));
    c.gtk_label_set_text(title, item.title.ptr);
    if (item.label != null) trace.saw("list: an item was given a second row widget before losing its first", "");
    item.label = title;
    stats.bind_ns += now() - started;
    stats.binds += 1;
    trace.saw("list: point a row widget at an item (\"bind\")", "");
}

fn onUnbind(_: c.gpointer, object: c.gpointer, _: c.gpointer) callconv(.c) void {
    stats.unbinds += 1;
    trace.saw("list: take a row widget off its item (\"unbind\")", "");
    const item = itemOf(c.gtk_list_item_get_item(@ptrCast(object))) orelse return;
    const title: *c.GtkLabel = @ptrCast(c.gtk_widget_get_last_child(c.gtk_list_item_get_child(@ptrCast(object))));
    if (item.label == title) item.label = null;
}

fn onTeardown(_: c.gpointer, _: c.gpointer, _: c.gpointer) callconv(.c) void {
    stats.teardowns += 1;
    trace.saw("list: discard a row widget (\"teardown\")", "");
}

pub fn indexOf(item: *Item) usize {
    return std.mem.indexOfScalar(*Item, app.items.items, item).?;
}

pub const MoveStyle = enum { one_splice, remove_then_insert };
const Move = struct { from: usize, to: usize, style: MoveStyle };

/// Move one item. Two owners: the order lives in the Zig array and again in
/// GTK's store, and both must be changed the same way.
pub fn moveItem(from: usize, to: usize, style: MoveStyle) void {
    const item = app.items.orderedRemove(from);
    app.items.insert(gpa, to, item) catch oom();
    listWrite(struct {
        fn run(move: Move) void {
            switch (move.style) {
                .one_splice => {
                    const low = @min(move.from, move.to);
                    const high = @max(move.from, move.to);
                    const objects = gpa.alloc(c.gpointer, high - low + 1) catch oom();
                    defer gpa.free(objects);
                    for (objects, app.items.items[low .. high + 1]) |*object, moved| object.* = moved.stand_in;
                    const scope = trace.call("g_list_store_splice");
                    defer scope.end();
                    c.g_list_store_splice(app.store, @intCast(low), @intCast(objects.len), objects.ptr, @intCast(objects.len));
                },
                .remove_then_insert => {
                    {
                        const scope = trace.call("g_list_store_remove");
                        defer scope.end();
                        c.g_list_store_remove(app.store, @intCast(move.from));
                    }
                    const scope = trace.call("g_list_store_insert");
                    defer scope.end();
                    c.g_list_store_insert(app.store, @intCast(move.to), app.items.items[move.to].stand_in);
                },
            }
        }
    }.run, Move{ .from = from, .to = to, .style = style });
    updateStatus();
}

pub fn reverseAll() void {
    std.mem.reverse(*Item, app.items.items);
    listWrite(struct {
        fn run(_: void) void {
            const objects = gpa.alloc(c.gpointer, app.items.items.len) catch oom();
            defer gpa.free(objects);
            for (objects, app.items.items) |*object, item| object.* = item.stand_in;
            const scope = trace.call("g_list_store_splice");
            defer scope.end();
            c.g_list_store_splice(app.store, 0, @intCast(objects.len), objects.ptr, @intCast(objects.len));
        }
    }.run, {});
    updateStatus();
}

// --------------------------------------------------- 3. edit and append

pub const EditStyle = enum {
    /// Write to the row's label if a row widget is showing the item.
    label_only,
    /// The same, and tell GTK's list the row changed if its filter answer did.
    label_and_filter,
    /// Only tell GTK's list that the row was replaced by itself.
    announce,
};

/// Change one item's title.
pub fn editItem(item: *Item, style: EditStyle) void {
    const matched = logic.matches(item.title, app.query.items);
    app.edits += 1;
    const plain = std.mem.trimEnd(u8, std.mem.sliceTo(item.title, '('), " ");
    const title = gpa.printSentinel("{s} (edit {d})", .{ plain, app.edits }, 0) catch oom();
    gpa.free(item.title);
    item.title = title;
    if (style != .announce) {
        if (item.label) |label| {
            const scope = trace.call("gtk_label_set_text");
            defer scope.end();
            c.gtk_label_set_text(label, item.title.ptr);
        }
    }
    const changed_filter = matched != logic.matches(item.title, app.query.items);
    if (style == .announce or (style == .label_and_filter and changed_filter)) {
        // Two owners: the filter remembers its answer for each row and has no
        // call for "this one row's data changed". Saying the row was replaced
        // by itself makes it ask again.
        listWrite(struct {
            fn run(position: usize) void {
                const scope = trace.call("g_list_model_items_changed");
                defer scope.end();
                c.g_list_model_items_changed(@ptrCast(app.store), @intCast(position), 1, 1);
            }
        }.run, indexOf(item));
    }
    updateStatus();
}

pub const AppendStyle = enum { one_splice, two_appends };
const Append = struct { first: *Item, second: *Item, style: AppendStyle };

/// Add two rows in one event.
pub fn appendTwo(style: AppendStyle) void {
    const first = newItem();
    const second = newItem();
    app.items.appendSlice(gpa, &.{ first, second }) catch oom();
    listWrite(struct {
        fn run(add: Append) void {
            switch (add.style) {
                .one_splice => {
                    var objects = [_]c.gpointer{ add.first.stand_in, add.second.stand_in };
                    const scope = trace.call("g_list_store_splice");
                    defer scope.end();
                    c.g_list_store_splice(app.store, c.g_list_model_get_n_items(@ptrCast(app.store)), 0, &objects, 2);
                },
                .two_appends => {
                    const scope = trace.call("g_list_store_append");
                    defer scope.end();
                    c.g_list_store_append(app.store, add.first.stand_in);
                    c.g_list_store_append(app.store, add.second.stand_in);
                },
            }
        }
    }.run, Append{ .first = first, .second = second, .style = style });
    updateStatus();
}

// --------------------------------------------------------------- the window

pub fn scrollOffset() f64 {
    return c.gtk_adjustment_get_value(c.gtk_scrolled_window_get_vadjustment(app.scroller));
}

fn name(buffer: []u8, item: ?*Item) []const u8 {
    const it = item orelse return "nothing";
    return std.mem.print(buffer, "{d} \"{s}\"", .{ it.id, it.title }) catch "?";
}

/// Which widget has the keyboard: the field, a list row and its item, or
/// GTK's name for whatever else.
fn focusName(buffer: []u8) []const u8 {
    const focus = c.gtk_window_get_focus(app.window) orelse return "nothing";
    if (c.gtk_widget_is_ancestor(focus, @ptrCast(@alignCast(app.entry))) != 0) return "field";
    if (c.gtk_widget_get_parent(focus) == app.list) {
        const label: ?*c.GtkLabel = @ptrCast(c.gtk_widget_get_last_child(c.gtk_widget_get_first_child(focus)));
        for (app.items.items) |item| {
            if (item.label != null and item.label == label) return std.mem.print(buffer, "row-of-item-{d}", .{item.id}) catch "?";
        }
        return "row-of-no-item";
    }
    return std.mem.span(c.g_type_name_from_instance(@ptrCast(focus)));
}

pub fn stateLine(buffer: []u8) []const u8 {
    var a: [80]u8 = undefined;
    var b: [80]u8 = undefined;
    var f: [40]u8 = undefined;
    const at = caret();
    const position = c.gtk_single_selection_get_selected(app.selection);
    return std.mem.print(buffer, "zig=\"{s}\" field=\"{s}\" cursor={d} bound={d} shown={d} of {d} zig-selected={s} gtk-selected={s} at={d} scroll={d:.0} keyboard={s}", .{
        app.query.items,                                                                   fieldText(),    at.cursor,     at.bound, shownCount(), app.items.items.len, name(&a, app.selected), name(&b, selectedByGtk()),
        if (position == c.GTK_INVALID_LIST_POSITION) @as(i64, -1) else @as(i64, position), scrollOffset(), focusName(&f),
    }) catch "?";
}

fn printState() void {
    var buffer: [700]u8 = undefined;
    std.debug.print("state {s}\n", .{stateLine(&buffer)});
}

/// For the script that sends real keys: the state once frames have been drawn.
fn onStateTick(_: c.gpointer) callconv(.c) c.gboolean {
    printState();
    return 1;
}

fn updateStatus() void {
    var buffer: [400]u8 = undefined;
    var a: [80]u8 = undefined;
    const text = std.mem.printSentinel(&buffer, "{d} of {d} rows shown  ·  selected: {s}  ·  Zig string: \"{s}\"", .{
        shownCount(), app.items.items.len, name(&a, app.selected), app.query.items,
    }, 0) catch return;
    c.gtk_label_set_text(app.status, text.ptr);
    if (trace.verbose) printState();
}

fn onSetFromCode(_: c.gpointer, _: c.gpointer) callconv(.c) void {
    const scope = trace.callback("button: set the text from code", "");
    defer scope.end();
    setQuery(if (std.mem.eql(u8, app.query.items, "red pear")) "dark red plum" else "red pear");
}

fn onUpperFromCode(_: c.gpointer, _: c.gpointer) callconv(.c) void {
    const scope = trace.callback("button: upper-case the text from code", "");
    defer scope.end();
    upperFromCode();
}

pub fn upperFromCode() void {
    const text = gpa.dupe(u8, app.query.items) catch oom();
    defer gpa.free(text);
    logic.upper(text);
    setQuery(text);
}

fn onCodeTick(_: c.gpointer) callconv(.c) c.gboolean {
    const scope = trace.callback("timer: upper-case the text from code", "");
    defer scope.end();
    upperFromCode();
    return 1;
}

fn onUpperToggled(check: ?*c.GtkCheckButton, _: c.gpointer) callconv(.c) void {
    const scope = trace.callback("checkbox: \"toggled\"", "");
    defer scope.end();
    app.force_upper = c.gtk_check_button_get_active(check) != 0;
    if (app.force_upper) setQuery(app.query.items);
}

fn target() ?*Item {
    return app.selected orelse if (app.items.items.len > 0) app.items.items[0] else null;
}

fn onEdit(_: c.gpointer, _: c.gpointer) callconv(.c) void {
    const scope = trace.callback("button: edit one row", "");
    defer scope.end();
    if (target()) |item| editItem(item, .label_and_filter);
}

fn onAppend(_: c.gpointer, _: c.gpointer) callconv(.c) void {
    const scope = trace.callback("button: append two rows", "");
    defer scope.end();
    appendTwo(.one_splice);
}

fn moveSelected(style: MoveStyle) void {
    const item = target() orelse return;
    const from = indexOf(item);
    moveItem(from, @min(from + 3, app.items.items.len - 1), style);
}

fn onMoveSplice(_: c.gpointer, _: c.gpointer) callconv(.c) void {
    const scope = trace.callback("button: move down 3, one splice", "");
    defer scope.end();
    moveSelected(.one_splice);
}

fn onMoveRemoveInsert(_: c.gpointer, _: c.gpointer) callconv(.c) void {
    const scope = trace.callback("button: move down 3, remove then insert", "");
    defer scope.end();
    moveSelected(.remove_then_insert);
}

fn onReverse(_: c.gpointer, _: c.gpointer) callconv(.c) void {
    const scope = trace.callback("button: reverse all rows", "");
    defer scope.end();
    reverseAll();
}

fn onBeforePaint(_: c.gpointer, _: c.gpointer) callconv(.c) void {
    stats.frame_started = now();
}

fn onAfterPaint(_: c.gpointer, _: c.gpointer) callconv(.c) void {
    stats.frames += 1;
    stats.longest_frame_ns = @max(stats.longest_frame_ns, now() - stats.frame_started);
}

fn button(parent: [*c]c.GtkWidget, index: usize, label: [*:0]const u8, handler: *const fn (c.gpointer, c.gpointer) callconv(.c) void) void {
    // The underlined letter with Alt presses the button from anywhere.
    const made = c.gtk_button_new_with_mnemonic(label);
    // Keep the keyboard focus, and so the visible cursor, in the text field.
    c.gtk_widget_set_focus_on_click(made, 0);
    connect(made, "clicked", handler);
    c.gtk_box_append(@ptrCast(parent), made);
    app.buttons[index] = made;
}

fn fill() void {
    const started = now();
    const objects = gpa.alloc(c.gpointer, app.rows) catch oom();
    defer gpa.free(objects);
    for (objects) |*object| {
        const item = newItem();
        app.items.append(gpa, item) catch oom();
        object.* = item.stand_in;
    }
    const made = now();
    c.g_list_store_splice(app.store, 0, 0, objects.ptr, @intCast(objects.len));
    stats.make_objects_ns = made - started;
    stats.first_splice_ns = now() - made;
}

fn onActivate(gtk_app: ?*c.GtkApplication, _: c.gpointer) callconv(.c) void {
    const started = now();
    const window = c.gtk_application_window_new(gtk_app);
    app.window = @ptrCast(window);
    c.gtk_window_set_title(app.window, "017 · a GTK window driven from Zig");
    c.gtk_window_set_default_size(app.window, 860, 640);

    const root = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 8);
    inline for (.{ c.gtk_widget_set_margin_top, c.gtk_widget_set_margin_bottom, c.gtk_widget_set_margin_start, c.gtk_widget_set_margin_end }) |set| set(root, 12);

    const entry = c.gtk_entry_new();
    app.entry = @ptrCast(entry);
    c.gtk_entry_set_placeholder_text(@ptrCast(entry), "Type to filter the rows");
    connect(entry, "changed", &onEntryChanged);
    connect(entry, "notify::cursor-position", &onCaretMoved);
    connect(entry, "notify::selection-bound", &onCaretMoved);
    const field_row = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 8);
    const field_label = c.gtk_label_new_with_mnemonic("_Filter");
    c.gtk_label_set_mnemonic_widget(@ptrCast(field_label), entry);
    c.gtk_widget_set_hexpand(entry, 1);
    c.gtk_box_append(@ptrCast(field_row), field_label);
    c.gtk_box_append(@ptrCast(field_row), entry);
    c.gtk_box_append(@ptrCast(root), field_row);

    const text_row = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 8);
    button(text_row, 0, "Set the _text from code", &onSetFromCode);
    button(text_row, 1, "_Upper-case it from code", &onUpperFromCode);
    const check = c.gtk_check_button_new_with_label("Zig upper-cases every change");
    app.upper_check = @ptrCast(check);
    c.gtk_widget_set_focus_on_click(check, 0);
    c.gtk_check_button_set_active(app.upper_check, @intFromBool(app.force_upper));
    connect(check, "toggled", &onUpperToggled);
    c.gtk_box_append(@ptrCast(text_row), check);
    c.gtk_box_append(@ptrCast(root), text_row);

    const list_row = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 8);
    button(list_row, 2, "_Edit selected row", &onEdit);
    button(list_row, 3, "_Append two rows", &onAppend);
    button(list_row, 4, "Move down 3 (one _splice)", &onMoveSplice);
    button(list_row, 5, "Move down 3 (_remove + insert)", &onMoveRemoveInsert);
    button(list_row, 6, "Re_verse all", &onReverse);
    c.gtk_box_append(@ptrCast(root), list_row);

    // The list: store -> filter -> selection -> view. GTK takes over the
    // references passed to each constructor.
    app.store = c.g_list_store_new(rowType()).?;
    fill();
    const filter = c.gtk_custom_filter_new(&onFilterAsk, null, null);
    app.filter = @ptrCast(@alignCast(filter));
    const filtered = c.gtk_filter_list_model_new(@ptrCast(app.store), app.filter);
    app.selection = c.gtk_single_selection_new(@ptrCast(filtered)).?;
    connect(app.selection, "selection-changed", &onSelectionChanged);
    connect(app.selection, "items-changed", &onItemsChanged);
    connect(app.selection, "notify::selected-item", &onSelectedItemNotify);
    const factory = c.gtk_signal_list_item_factory_new();
    connect(factory, "setup", &onSetup);
    connect(factory, "bind", &onBind);
    connect(factory, "unbind", &onUnbind);
    connect(factory, "teardown", &onTeardown);
    app.list = c.gtk_list_view_new(@ptrCast(app.selection), factory);
    const scroller = c.gtk_scrolled_window_new();
    app.scroller = @ptrCast(scroller);
    c.gtk_scrolled_window_set_child(app.scroller, app.list);
    c.gtk_widget_set_vexpand(scroller, 1);
    c.gtk_box_append(@ptrCast(root), scroller);

    const status = c.gtk_label_new(null);
    app.status = @ptrCast(status);
    c.gtk_label_set_xalign(app.status, 0);
    c.gtk_label_set_ellipsize(app.status, c.PANGO_ELLIPSIZE_END);
    c.gtk_box_append(@ptrCast(root), status);

    c.gtk_window_set_child(app.window, root);
    app.selected = selectedByGtk();
    updateStatus();
    stats.build_window_ns = now() - started;

    c.gtk_window_present(app.window);
    _ = c.gtk_widget_grab_focus(entry);
    const clock = c.gtk_widget_get_frame_clock(window);
    connect(clock, "before-paint", &onBeforePaint);
    connect(clock, "after-paint", &onAfterPaint);
    if (app.code_set_ms > 0) _ = c.g_timeout_add(app.code_set_ms, &onCodeTick, null);
    if (app.run_probe) probe.start();
    if (trace.verbose) _ = c.g_timeout_add(400, &probe.printBounds, null);
    if (trace.verbose) _ = c.g_timeout_add(150, &onStateTick, null);
}

fn option(arg: []const u8, comptime key: []const u8) ?[]const u8 {
    return if (std.mem.startsWith(u8, arg, key ++ "=")) arg[key.len + 1 ..] else null;
}

pub fn main(init: std.process.Init) !void {
    trace.sink = &write;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--probe")) {
            app.run_probe = true;
        } else if (std.mem.eql(u8, arg, "--trace")) {
            trace.verbose = true;
        } else if (std.mem.eql(u8, arg, "--upper")) {
            app.force_upper = true;
        } else if (std.mem.eql(u8, arg, "--no-repair")) {
            app.repair = false;
        } else if (std.mem.eql(u8, arg, "--no-guard")) {
            app.guard = false;
        } else if (option(arg, "--strategy")) |value| {
            app.strategy = std.meta.stringToEnum(Strategy, value) orelse return error.UnknownStrategy;
        } else if (option(arg, "--code-set-ms")) |value| {
            app.code_set_ms = try std.fmt.parseInt(u32, value, 10);
        } else if (option(arg, "--rows")) |value| {
            app.rows = try std.fmt.parseInt(usize, value, 10);
        } else return error.UnknownArgument;
    }
    // Non-unique: every run is its own process with its own window.
    const gtk_app = c.gtk_application_new("dev.zkit.research.gtk017", c.G_APPLICATION_NON_UNIQUE);
    defer c.g_object_unref(gtk_app);
    connect(gtk_app, "activate", &onActivate);
    if (c.g_application_run(@ptrCast(gtk_app), 0, null) != 0) return error.GtkExitedWithAnError;
}
