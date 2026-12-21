//! The 016 handle store driving a real GTK 4 window, and beside it a control
//! with no store. `PASS.md` says what the window must do.
//!
//! Store version: the state lives in `state_store.zig`. Input reaches it
//! through handles. Views are functions the store reruns; here they write to
//! GTK widgets. Each place where a rule of the store forced the glue to do
//! something is marked `RULE n`, numbered as in the README.
//!
//! Control (`--plain`): the state is plain data in `state_plain.zig`. After
//! every event `refreshPlain` compares it with what GTK was last told and
//! rewrites every row widget.
const std = @import("std");
const c = @import("gtk");
const h = @import("store");
const S = @import("state_store");
const P = @import("state_plain");
const logic = @import("logic");

const gpa = std.heap.c_allocator;

const Mode = enum { store, plain };

const Options = struct {
    mode: Mode = .store,
    rows: usize = 10_000,
    /// The note is stored in upper case, so the field must be rewritten.
    upper: bool = false,
    /// Ignore what GTK reports back while the program itself is writing.
    guard: bool = true,
    /// One view reads every title and refilters on any change to one.
    coarse: bool = false,
    /// On: reads made in GTK's callbacks are left to subscribe whichever
    /// view happens to be running (RULE 8 without its workaround).
    tracked_callbacks: bool = false,
    /// Off: the glue does not tell the filter about a row a command edited.
    announce: bool = true,
    /// GTK's own undo in the two fields. With it on, GTK warns every time
    /// the program rewrites a field while the user's edit is still open.
    undo: bool = false,
    timing: bool = false,
    dump: ?[:0]const u8 = null,
};
var opt: Options = .{};

var board: S.State = undefined;
var plain: P.State = undefined;

fn oom() noreturn {
    @panic("out of memory");
}

fn say(comptime fmt: []const u8, args: anytype) void {
    var buffer: [2048]u8 = undefined;
    const text = std.mem.print(&buffer, fmt ++ "\n", args) catch buffer[0..];
    _ = c.write(2, text.ptr, text.len);
}

fn now() u64 {
    var ts: c.struct_timespec = undefined;
    _ = c.clock_gettime(c.CLOCK_MONOTONIC, &ts);
    return @as(u64, @intCast(ts.tv_sec)) * std.time.ns_per_s + @as(u64, @intCast(ts.tv_nsec));
}

// ------------------------------------------------------- whose time it is

/// Splits the time of an event between GTK, the glue and the state code.
/// "State" is the commands and, in the store version, the store running its
/// views and the views reading through handles.
const clock = struct {
    const Bucket = enum(u8) { gtk, glue, state };
    var on = false;
    /// Off: only the end of the program's own reaction is noted.
    var split = true;
    var stack: [64]Bucket = undefined;
    var depth: usize = 0;
    var last: u64 = 0;
    var sums: [3]u64 = @splat(0);
    /// When the outermost piece of the program's own code last returned.
    var done_at: u64 = 0;
    var done_sums: [3]u64 = @splat(0);

    const Scope = struct {
        live: bool,
        fn end(s: Scope) void {
            if (!s.live) return;
            if (split) charge();
            depth -= 1;
            if (depth == 0) {
                if (!split) last = now();
                done_at = last;
                done_sums = sums;
            }
        }
    };

    fn charge() void {
        const t = now();
        const top: Bucket = if (depth == 0) .gtk else stack[depth - 1];
        sums[@backingInt(top)] += t - last;
        last = t;
    }

    fn scope(b: Bucket) Scope {
        if (!on) return .{ .live = false };
        if (split) charge();
        stack[depth] = b;
        depth += 1;
        return .{ .live = true };
    }

    const Reading = struct { at: u64, sums: [3]u64 };
    fn read() Reading {
        if (split) charge() else last = now();
        return .{ .at = last, .sums = sums };
    }
};

const Stats = struct {
    binds: u64 = 0,
    unbinds: u64 = 0,
    setups: u64 = 0,
    teardowns: u64 = 0,
    asks: u64 = 0,
    walks: u64 = 0,
    splices: u64 = 0,
    repairs: u64 = 0,
    rounds: u64 = 0,
    announces: u64 = 0,
    put_off: u64 = 0,
    frames: u64 = 0,
};
var stats: Stats = .{};

/// One key press, followed to the end of the frame that shows its result.
const Lat = struct {
    armed: bool = false,
    in_frame: bool = false,
    kind: ?[]const u8 = null,
    t0: u64 = 0,
    s0: [3]u64 = @splat(0),
    frame_at: u64 = 0,
    s1: [3]u64 = @splat(0),
    done_at: u64 = 0,
    done: [3]u64 = @splat(0),
    stats0: Stats = .{},
    ran0: usize = 0,
};
var lat: Lat = .{};

fn viewsRan() usize {
    return if (opt.mode == .store) board.core.ran else 0;
}

/// GTK is about to hand an event to the window. This runs before any of
/// GTK's own handling of it.
fn onSurfaceEvent(_: [*c]c.GSignalInvocationHint, n: c.guint, values: [*c]const c.GValue, _: c.gpointer) callconv(.c) c.gboolean {
    if (n < 2) return 1;
    const event: ?*c.GdkEvent = @ptrCast(c.g_value_peek_pointer(&values[1]));
    if (event == null or c.gdk_event_get_event_type(event) != c.GDK_KEY_PRESS) return 1;
    const r = clock.read();
    lat = .{ .armed = true, .t0 = r.at, .s0 = r.sums, .stats0 = stats, .ran0 = viewsRan() };
    return 1;
}

fn onBeforePaint(_: c.gpointer, _: c.gpointer) callconv(.c) void {
    if (!lat.armed or lat.kind == null or lat.in_frame) return;
    lat.done_at = clock.done_at;
    lat.done = clock.done_sums;
    const r = clock.read();
    lat.frame_at = r.at;
    lat.s1 = r.sums;
    lat.in_frame = true;
}

fn onAfterPaint(_: c.gpointer, _: c.gpointer) callconv(.c) void {
    stats.frames += 1;
    if (!lat.in_frame) return;
    const r = clock.read();
    const names = .{ "gtk", "glue", "state" };
    var ev: [3]u64 = undefined;
    var fr: [3]u64 = undefined;
    inline for (names, 0..) |_, k| {
        ev[k] = lat.done[k] - lat.s0[k];
        fr[k] = r.sums[k] - lat.s1[k];
    }
    say("lat kind={s} total={d} before_frame={d} wait={d} frame={d} ev_gtk={d} ev_glue={d} ev_state={d} fr_gtk={d} fr_glue={d} fr_state={d} views={d} binds={d} asks={d} walks={d} splices={d} rounds={d}", .{
        lat.kind.?,                         r.at - lat.t0,                    lat.done_at - lat.t0,           lat.frame_at - lat.done_at,   r.at - lat.frame_at,
        ev[0],                              ev[1],                            ev[2],                          fr[0],                        fr[1],
        fr[2],                              viewsRan() - lat.ran0,            stats.binds - lat.stats0.binds, stats.asks - lat.stats0.asks, stats.walks - lat.stats0.walks,
        stats.splices - lat.stats0.splices, stats.rounds - lat.stats0.rounds,
    });
    lat = .{};
}

// ------------------------------------------------------------- GTK objects

var window: *c.GtkWindow = undefined;
var note_entry: *c.GtkEditable = undefined;
var filter_entry: *c.GtkEditable = undefined;
var echo: *c.GtkLabel = undefined;
var status: *c.GtkLabel = undefined;
var list_store: *c.GListStore = undefined;
var filter: *c.GtkFilter = undefined;
var selection: *c.GtkSingleSelection = undefined;
var list: *c.GtkWidget = undefined;
var scroller: *c.GtkWidget = undefined;

/// GTK's lists hold reference-counted GTK objects, not Zig data. Each row of
/// state has one such object standing in for it. It carries the row's key.
const Row = extern struct {
    parent: c.GObject,
    key: u32,
    /// Set while the list is compared with the state, to find rows that left.
    epoch: u32,
    /// The filter's last answer for this row, as given to GTK.
    told: bool,
};
const RowClass = extern struct { parent: c.GObjectClass };

var row_type: c.GType = 0;
fn rowType() c.GType {
    if (row_type == 0) row_type = c.g_type_register_static_simple(c.G_TYPE_OBJECT, "ZkRow018", @sizeOf(RowClass), null, @sizeOf(Row), null, 0);
    return row_type;
}

/// One row widget, for as long as GTK keeps it.
const Bound = struct {
    list_item: *c.GtkListItem,
    id: *c.GtkLabel,
    title: *c.GtkLabel,
    /// The row it shows now, if any.
    key: ?u32 = null,
    /// Its view in the store, in the store version.
    cell: ?*h.Cell = null,
};

/// What GTK's list store holds, in order. Two owners: the order lives in the
/// state and again in GTK.
var mirror: std.ArrayList(*Row) = .empty;
var stand_ins: std.AutoHashMapUnmanaged(u32, *Row) = .empty;
var epoch: u32 = 0;
/// The filter text GTK was last told about.
var applied: std.ArrayList(u8) = .empty;
/// How many changes of the store's list the glue has passed on to GTK.
var seen_shape: usize = 0;
var bounds: std.ArrayList(*Bound) = .empty;
var put_off_unmounts: std.ArrayList(*h.Cell) = .empty;
var put_off_frees: std.ArrayList(*Bound) = .empty;
/// True while the program is bringing the screen up to date. Whatever GTK
/// reports during that time is an echo of the program's own writes.
var committing = false;
/// A row whose title a command just changed, for the filter.
var touched: ?u32 = null;
/// The keyboard was in the list when the program took rows out of it.
var refocus = false;

fn connect(instance: anytype, signal: [*:0]const u8, handler: anytype, data: usize) void {
    _ = c.g_signal_connect_data(@ptrCast(instance), signal, @ptrCast(handler), @ptrFromInt(data), null, 0);
}

// -------------------------------------------- reading the state, either kind

fn mCount() usize {
    return switch (opt.mode) {
        .store => S.count(&board),
        .plain => P.count(&plain),
    };
}

fn mKeyAt(i: usize) u32 {
    return switch (opt.mode) {
        .store => S.keyAt(&board, i),
        .plain => P.keyAt(&plain, i),
    };
}

fn mTitle(key: u32) ?[]const u8 {
    return switch (opt.mode) {
        .store => S.titleOf(&board, key),
        .plain => P.titleOf(&plain, key),
    };
}

fn mSelected() ?u32 {
    return switch (opt.mode) {
        .store => S.selected(&board),
        .plain => P.selected(&plain),
    };
}

/// RULE 8. A read through a handle while a view runs subscribes that view.
/// GTK calls the glue back in the middle of a view's own call, and a read
/// made there would be charged to a view that never asked for it. The store
/// has no way to read without subscribing, so the glue hides the running
/// view for the length of the read.
const Untracked = struct {
    live: bool,
    was: ?*h.Cell = null,
    fn end(u: Untracked) void {
        if (u.live) board.core.active = u.was;
    }
};
fn untracked() Untracked {
    if (opt.mode != .store or opt.tracked_callbacks) return .{ .live = false };
    const was = board.core.active;
    board.core.active = null;
    return .{ .live = true, .was = was };
}

// ------------------------------------------------------- writing to widgets

/// The store's text has no terminating zero and GTK wants one, so every
/// write to a label copies the text.
fn setLabel(label: *c.GtkLabel, text: []const u8) void {
    var buffer: [512]u8 = undefined;
    const z = std.mem.printSentinel(&buffer, "{s}", .{text[0..@min(text.len, buffer.len - 1)]}, 0) catch unreachable;
    const g = clock.scope(.gtk);
    defer g.end();
    c.gtk_label_set_text(label, z.ptr);
}

fn setEcho(note: []const u8) void {
    var buffer: [400]u8 = undefined;
    setLabel(echo, std.mem.print(&buffer, "Note: \"{s}\" ({d} characters)", .{ note[0..@min(note.len, 300)], logic.chars(note) }) catch "?");
}

fn setStatus(shown: usize, total: usize, selected: ?u32, title: ?[]const u8) void {
    var buffer: [400]u8 = undefined;
    const text = if (selected) |key|
        std.mem.print(&buffer, "{d} of {d} rows shown · selected: {d} \"{s}\"", .{ shown, total, key, title orelse "?" })
    else
        std.mem.print(&buffer, "{d} of {d} rows shown · selected: nothing", .{ shown, total });
    setLabel(status, text catch "?");
}

fn fieldText(entry: *c.GtkEditable) []const u8 {
    return std.mem.span(c.gtk_editable_get_text(entry));
}

const Caret = struct { cursor: c_int, bound: c_int };
fn caret(entry: *c.GtkEditable) Caret {
    var cursor: c_int = 0;
    var bound: c_int = 0;
    c.g_object_get(@ptrCast(entry), "cursor-position", &cursor, "selection-bound", &bound, @as(?*anyopaque, null));
    return .{ .cursor = cursor, .bound = bound };
}

/// Make a field show `text`. This is 017's fourth way of writing a field,
/// the only one of its four that kept real typing intact: change only the
/// part that differs, then put the cursor where that edit moved it.
fn writeField(entry: *c.GtkEditable, text: []const u8) void {
    if (std.mem.eql(u8, fieldText(entry), text)) return;
    const want = gpa.dupeSentinel(u8, text, 0) catch oom();
    defer gpa.free(want);
    const edit = logic.diff(fieldText(entry), want).?;
    const before = caret(entry);
    const g = clock.scope(.gtk);
    defer g.end();
    if (edit.removed > 0) c.gtk_editable_delete_text(entry, edit.start, edit.start + edit.removed);
    if (edit.inserted.len > 0) {
        var at: c_int = edit.start;
        c.gtk_editable_insert_text(entry, edit.inserted.ptr, @intCast(edit.inserted.len), &at);
    }
    const cursor = logic.follow(before.cursor, edit);
    const bound = logic.follow(before.bound, edit);
    const after = caret(entry);
    if (after.cursor != cursor or after.bound != bound) c.gtk_editable_select_region(entry, bound, cursor);
}

/// Tell GTK the filter text changed, so it asks about the rows again.
fn applyFilter(text: []const u8, force: bool) void {
    const old = applied.items;
    if (!force and std.mem.eql(u8, old, text)) return;
    var change: c.GtkFilterChange = c.GTK_FILTER_CHANGE_DIFFERENT;
    if (!std.mem.eql(u8, old, text)) {
        if (std.ascii.startsWithIgnoreCase(text, old)) change = c.GTK_FILTER_CHANGE_MORE_STRICT;
        if (std.ascii.startsWithIgnoreCase(old, text)) change = c.GTK_FILTER_CHANGE_LESS_STRICT;
    }
    const copy = gpa.dupe(u8, text) catch oom();
    defer gpa.free(copy);
    applied.clearRetainingCapacity();
    applied.appendSlice(gpa, copy) catch oom();
    const g = clock.scope(.gtk);
    defer g.end();
    c.gtk_filter_changed(filter, change);
}

/// GTK asks, once per row, whether the row passes the filter.
fn onFilterAsk(object: c.gpointer, _: c.gpointer) callconv(.c) c.gboolean {
    const t = clock.scope(.glue);
    defer t.end();
    stats.asks += 1;
    const row: *Row = @ptrCast(@alignCast(object orelse return 0));
    const u = untracked();
    defer u.end();
    const title = mTitle(row.key) orelse return 0;
    row.told = logic.matches(title, applied.items);
    return @intFromBool(row.told);
}

/// The filter has no call for "this one row's data changed". Saying the row
/// was replaced by itself makes it ask again.
fn announce(position: usize) void {
    stats.announces += 1;
    const g = clock.scope(.gtk);
    defer g.end();
    holdFocus();
    c.g_list_model_items_changed(@ptrCast(list_store), @intCast(position), 1, 1);
}

// --------------------------------------------- the list's order, into GTK

fn standIn(key: u32) *Row {
    if (stand_ins.get(key)) |row| return row;
    const row: *Row = @ptrCast(@alignCast(c.g_object_new(rowType(), null)));
    row.key = key;
    row.epoch = 0;
    row.told = false;
    stand_ins.put(gpa, key, row) catch oom();
    return row;
}

fn dropStandIn(row: *Row) void {
    _ = stand_ins.remove(row.key);
    c.g_object_unref(row);
}

/// When the row that has the keyboard leaves the list, GTK hands the
/// keyboard to the first field in the window and selects all of its text.
/// The next key typed would then replace the note. So the keyboard is taken
/// off the list before rows leave it and given back afterwards.
fn holdFocus() void {
    const focus = c.gtk_window_get_focus(window) orelse return;
    if (c.gtk_widget_get_parent(focus) != list) return;
    refocus = true;
    c.gtk_window_set_focus(window, null);
}

fn splice(position: usize, removed: usize, rows: []const *Row) void {
    stats.splices += 1;
    const g = clock.scope(.gtk);
    defer g.end();
    if (removed > 0) holdFocus();
    c.g_list_store_splice(list_store, @intCast(position), @intCast(removed), @ptrCast(@constCast(rows.ptr)), @intCast(rows.len));
}

/// Compare the state's order with what GTK holds and replace the stretch
/// between the first and the last difference in one call. Rows that are in
/// both keep their stand-in, which is what keeps GTK's selection on them
/// (017, surprise 12).
fn syncWalk() void {
    stats.walks += 1;
    const n = mCount();
    const old = mirror.items;
    const short = @min(n, old.len);
    var head: usize = 0;
    while (head < short and mKeyAt(head) == old[head].key) head += 1;
    var tail: usize = 0;
    while (tail < short - head and mKeyAt(n - 1 - tail) == old[old.len - 1 - tail].key) tail += 1;
    const out = old.len - tail - head;
    const in = n - tail - head;
    if (out == 0 and in == 0) return;

    epoch +%= 1;
    const rows = gpa.alloc(*Row, in) catch oom();
    defer gpa.free(rows);
    for (rows, 0..) |*slot, k| {
        slot.* = standIn(mKeyAt(head + k));
        slot.*.epoch = epoch;
    }
    var leaving: std.ArrayList(*Row) = .empty;
    defer leaving.deinit(gpa);
    for (old[head .. head + out]) |row| if (row.epoch != epoch) leaving.append(gpa, row) catch oom();

    splice(head, out, rows);
    mirror.replaceRange(gpa, head, out, rows) catch oom();
    for (leaving.items) |row| dropStandIn(row);
}

/// The store version's keyed list, into GTK. This follows 016's `Each`: one
/// insert, removal or swap since the last look is passed on as it is.
/// RULE 6: the store remembers only its latest change, so after two or more
/// the glue has to compare the whole list.
fn reconcile() void {
    const t = clock.scope(.glue);
    defer t.end();
    if (seen_shape == board.shaped) return;
    const one = seen_shape + 1 == board.shaped;
    seen_shape = board.shaped;
    if (one) switch (board.last) {
        .other => {},
        .insert => |i| {
            const row = standIn(mKeyAt(i));
            mirror.insert(gpa, i, row) catch oom();
            splice(i, 0, &.{row});
            return;
        },
        .remove => |i| {
            const row = mirror.orderedRemove(i);
            splice(i, 1, &.{});
            dropStandIn(row);
            return;
        },
        .swap => |at| {
            const low = @min(at[0], at[1]);
            const high = @max(at[0], at[1]);
            std.mem.swap(*Row, &mirror.items[low], &mirror.items[high]);
            splice(low, high - low + 1, mirror.items[low .. high + 1]);
            return;
        },
    };
    syncWalk();
}

// ------------------------------------------------------------ the selection

fn shownCount() u32 {
    const g = clock.scope(.gtk);
    defer g.end();
    return c.g_list_model_get_n_items(@ptrCast(selection));
}

fn gtkSelectedKey() ?u32 {
    const object = c.gtk_single_selection_get_selected_item(selection) orelse return null;
    const row: *Row = @ptrCast(@alignCast(object));
    return row.key;
}

/// GTK has no call for "where is this row among the shown ones". Walk.
fn shownPositionOf(key: u32) ?u32 {
    const g = clock.scope(.gtk);
    defer g.end();
    const n = c.g_list_model_get_n_items(@ptrCast(selection));
    var position: u32 = 0;
    while (position < n) : (position += 1) {
        const object = c.g_list_model_get_item(@ptrCast(selection), position);
        c.g_object_unref(object);
        const row: *Row = @ptrCast(@alignCast(object));
        if (row.key == key) return position;
    }
    return null;
}

/// Two owners: GTK keeps its own idea of which row is selected and drops it
/// by itself when the row leaves the shown list. No state changed when that
/// happens, so nothing would rerun a view. The glue checks after every
/// update of the screen.
fn settleSelection() void {
    const t = clock.scope(.glue);
    defer t.end();
    const want = mSelected();
    const have = gtkSelectedKey();
    if (want == have) return;
    var position: c.guint = c.GTK_INVALID_LIST_POSITION;
    if (want) |key| {
        const title = mTitle(key) orelse "";
        if (logic.matches(title, applied.items)) position = shownPositionOf(key) orelse position;
    }
    if (have == null and position == c.GTK_INVALID_LIST_POSITION) return;
    stats.repairs += 1;
    const g = clock.scope(.gtk);
    defer g.end();
    c.gtk_single_selection_set_selected(selection, position);
}

// ------------------------------------------------- the store version's views

fn viewNote(s: *S.State, _: u32) u16 {
    const text = S.note(s);
    const t = clock.scope(.glue);
    defer t.end();
    // RULE 2: this write makes GTK report "changed" before it returns.
    writeField(note_entry, text);
    return 0;
}

fn viewEcho(s: *S.State, _: u32) u16 {
    const text = S.note(s);
    const t = clock.scope(.glue);
    defer t.end();
    setEcho(text);
    return 0;
}

fn viewFilter(s: *S.State, _: u32) u16 {
    const text = S.query(s);
    // The coarse way: read every title, so that a change to any one of them
    // reruns this view and refilters the whole list.
    if (opt.coarse) for (0..S.count(s)) |i| {
        _ = S.titleOf(s, S.keyAt(s, i));
    };
    const t = clock.scope(.glue);
    defer t.end();
    writeField(filter_entry, text);
    // RULE 3 and RULE 8: inside this call GTK asks about every row, takes
    // row widgets off the screen and reports a new count.
    applyFilter(text, opt.coarse);
    return 0;
}

fn viewStatus(s: *S.State, _: u32) u16 {
    const shown = s.field("shown").get();
    const total = S.count(s);
    const selected = S.selected(s);
    const title = if (selected) |key| S.titleOf(s, key) else null;
    const t = clock.scope(.glue);
    defer t.end();
    setStatus(shown, total, selected, title);
    return 0;
}

/// RULE 4: the store's own `mount` gives a view the store and one number.
/// A row's view also needs its widget, so rows use the lower-level mount
/// that passes a pointer. The number returned means nothing here.
fn viewRow(ctx: *anyopaque, key: u32) u16 {
    const b: *Bound = @ptrCast(@alignCast(ctx));
    // The widget was taken off this row, and perhaps given to another, while
    // this view was waiting to be removed.
    if (b.key != key) return 0;
    const title = S.titleOf(&board, key) orelse return 0;
    const t = clock.scope(.glue);
    defer t.end();
    setLabel(b.title, title);
    return 0;
}

// ------------------------------------------------------------- row widgets

fn boundOf(object: c.gpointer) *Bound {
    return @ptrCast(@alignCast(c.g_object_get_data(@ptrCast(@alignCast(object)), "zk-bound").?));
}

fn onSetup(_: c.gpointer, object: c.gpointer, _: c.gpointer) callconv(.c) void {
    const t = clock.scope(.glue);
    defer t.end();
    stats.setups += 1;
    const box = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 12);
    const id = c.gtk_label_new(null);
    c.gtk_label_set_xalign(@ptrCast(id), 1);
    c.gtk_label_set_width_chars(@ptrCast(id), 6);
    c.gtk_widget_add_css_class(id, "dim-label");
    const title = c.gtk_label_new(null);
    c.gtk_label_set_xalign(@ptrCast(title), 0);
    c.gtk_box_append(@ptrCast(box), id);
    c.gtk_box_append(@ptrCast(box), title);
    c.gtk_list_item_set_child(@ptrCast(@alignCast(object)), box);
    const b = gpa.create(Bound) catch oom();
    b.* = .{ .list_item = @ptrCast(@alignCast(object.?)), .id = @ptrCast(id), .title = @ptrCast(title) };
    c.g_object_set_data(@ptrCast(@alignCast(object)), "zk-bound", b);
    c.g_object_set_data(@ptrCast(box), "zk-bound", b);
    bounds.append(gpa, b) catch oom();
}

/// GTK wants a row widget to show a particular row.
fn onBind(_: c.gpointer, object: c.gpointer, _: c.gpointer) callconv(.c) void {
    const t = clock.scope(.glue);
    defer t.end();
    stats.binds += 1;
    const b = boundOf(object);
    const row: *Row = @ptrCast(@alignCast(c.gtk_list_item_get_item(b.list_item).?));
    b.key = row.key;
    var buffer: [16]u8 = undefined;
    setLabel(b.id, std.mem.print(&buffer, "{d}", .{row.key}) catch unreachable);
    {
        // RULE 5: a newly mounted view only waits in the store's queue. It
        // would run at the next flush, and a flush here would run every
        // other waiting view in the middle of GTK's own list update. So the
        // glue fills the label itself, and the view runs later.
        const u = untracked();
        defer u.end();
        if (mTitle(row.key)) |title| setLabel(b.title, title);
    }
    if (opt.mode == .store) {
        const st = clock.scope(.state);
        defer st.end();
        b.cell = board.core.mount(&viewRow, b, row.key) catch oom();
    }
}

fn onUnbind(_: c.gpointer, object: c.gpointer, _: c.gpointer) callconv(.c) void {
    const t = clock.scope(.glue);
    defer t.end();
    stats.unbinds += 1;
    const b = boundOf(object);
    b.key = null;
    const cell = b.cell orelse return;
    b.cell = null;
    // RULE 3: the store forbids removing a view while a view runs, and GTK
    // unbinds rows from inside a view's own call.
    if (board.core.active != null) {
        stats.put_off += 1;
        put_off_unmounts.append(gpa, cell) catch oom();
    } else board.unmount(cell);
}

fn onTeardown(_: c.gpointer, object: c.gpointer, _: c.gpointer) callconv(.c) void {
    const t = clock.scope(.glue);
    defer t.end();
    stats.teardowns += 1;
    const b = boundOf(object);
    const at = std.mem.indexOfScalar(*Bound, bounds.items, b).?;
    _ = bounds.swapRemove(at);
    // A view put off for removal may still hold this pointer.
    if (put_off_unmounts.items.len != 0) put_off_frees.append(gpa, b) catch oom() else gpa.destroy(b);
}

fn drain() void {
    for (put_off_unmounts.items) |cell| board.unmount(cell);
    put_off_unmounts.clearRetainingCapacity();
    for (put_off_frees.items) |b| gpa.destroy(b);
    put_off_frees.clearRetainingCapacity();
}

// ------------------------------------------- bringing the screen up to date

/// Store version. This is 016's `show`: pass list changes on, then let the
/// store rerun the views that read something that was written.
fn showStore() void {
    while (true) {
        reconcile();
        {
            const st = clock.scope(.state);
            defer st.end();
            board.flush() catch oom();
        }
        const t = clock.scope(.glue);
        defer t.end();
        drain();
        // RULE 7: a row with no widget has no view, so nobody is told when
        // its title changes. The filter would keep its old answer. The
        // glue is told by the command which row it touched, and asks.
        if (touched) |key| {
            touched = null;
            if (!opt.coarse and opt.announce) if (stand_ins.get(key)) |row| if (mTitle(key)) |title| {
                if (logic.matches(title, applied.items) != row.told) announce(std.mem.indexOfScalar(*Row, mirror.items, row).?);
            };
        }
        settleSelection();
        // RULE 9: the count of shown rows comes from GTK, and it changes
        // inside the filter view's call, when a write is forbidden. It is
        // written afterwards and the views run a second time.
        const shown = shownCount();
        const handle = board.field("shown");
        if (handle.get() == shown) break;
        handle.set(shown);
        stats.rounds += 1;
    }
}

/// The control. Nothing was noticed as it changed, so compare everything
/// with what GTK was last told and rewrite every row widget.
fn refreshPlain() void {
    const t = clock.scope(.glue);
    defer t.end();
    touched = null;
    syncWalk();
    const text = P.query(&plain);
    writeField(filter_entry, text);
    applyFilter(text, false);
    // Any row whose title no longer gives the answer the filter was told.
    for (mirror.items, plain.items.items, 0..) |row, item, i| {
        if (logic.matches(item.title, text) != row.told) announce(i);
    }
    for (bounds.items) |b| {
        const key = b.key orelse continue;
        setLabel(b.title, P.titleOf(&plain, key) orelse continue);
    }
    writeField(note_entry, P.note(&plain));
    setEcho(P.note(&plain));
    settleSelection();
    const selected = P.selected(&plain);
    setStatus(shownCount(), P.count(&plain), selected, if (selected) |key| P.titleOf(&plain, key) else null);
}

fn commit() void {
    const was = committing;
    committing = true;
    defer committing = was;
    switch (opt.mode) {
        .store => showStore(),
        .plain => refreshPlain(),
    }
    if (refocus) {
        refocus = false;
        const g = clock.scope(.gtk);
        defer g.end();
        _ = c.gtk_widget_grab_focus(list);
    }
}

// ------------------------------------------------------------------- input

const Command = enum(usize) { select_next, edit, append, remove, move, several, both_ends };

fn run(command: Command) void {
    const st = clock.scope(.state);
    defer st.end();
    if (command == .edit or command == .several) touched = mSelected();
    switch (opt.mode) {
        .store => switch (command) {
            .select_next => S.selectNext(&board),
            .edit => S.edit(&board) catch oom(),
            .append => S.append(&board) catch oom(),
            .remove => S.remove(&board),
            .move => S.move(&board),
            .several => S.several(&board) catch oom(),
            .both_ends => S.bothEnds(&board) catch oom(),
        },
        .plain => switch (command) {
            .select_next => P.selectNext(&plain),
            .edit => P.edit(&plain) catch oom(),
            .append => P.append(&plain) catch oom(),
            .remove => P.remove(&plain),
            .move => P.move(&plain),
            .several => P.several(&plain) catch oom(),
            .both_ends => P.bothEnds(&plain) catch oom(),
        },
    }
}

fn onButton(_: c.gpointer, data: c.gpointer) callconv(.c) void {
    const t = clock.scope(.glue);
    defer t.end();
    const command: Command = @fromBackingInt(@intCast(@intFromPtr(data)));
    lat.kind = @tagName(command);
    run(command);
    commit();
}

/// A keyboard press of a GTK button is held for 250 ms before GTK reports
/// the click, and presses made in that time are dropped. These shortcuts
/// run the same commands at once.
fn onShortcut(_: ?*c.GtkWidget, _: ?*c.GVariant, data: c.gpointer) callconv(.c) c.gboolean {
    onButton(null, data);
    return 1;
}

/// GTK says the note field's text changed. It says so for typing, and also
/// from inside the program's own write to the field.
fn onNoteChanged(_: ?*c.GtkEditable, _: c.gpointer) callconv(.c) void {
    const t = clock.scope(.glue);
    defer t.end();
    // RULE 2: without this the handler below writes to the store while a
    // view is running.
    if (opt.guard and committing) return;
    lat.kind = "type_note";
    {
        const st = clock.scope(.state);
        defer st.end();
        switch (opt.mode) {
            .store => S.setNote(&board, fieldText(note_entry), opt.upper) catch oom(),
            .plain => P.setNote(&plain, fieldText(note_entry), opt.upper) catch oom(),
        }
    }
    commit();
}

fn onFilterChanged(_: ?*c.GtkEditable, _: c.gpointer) callconv(.c) void {
    const t = clock.scope(.glue);
    defer t.end();
    if (opt.guard and committing) return;
    lat.kind = "type_filter";
    {
        const st = clock.scope(.state);
        defer st.end();
        switch (opt.mode) {
            .store => S.setQuery(&board, fieldText(filter_entry)) catch oom(),
            .plain => P.setQuery(&plain, fieldText(filter_entry)) catch oom(),
        }
    }
    commit();
}

/// GTK's selection moved. From the arrow keys this is input. During the
/// program's own update it is an echo.
fn onSelectedNotify(_: c.gpointer, _: c.gpointer, _: c.gpointer) callconv(.c) void {
    const t = clock.scope(.glue);
    defer t.end();
    if (committing) return;
    const key = gtkSelectedKey();
    if (key == mSelected()) return;
    lat.kind = "select";
    {
        const st = clock.scope(.state);
        defer st.end();
        switch (opt.mode) {
            .store => S.select(&board, key),
            .plain => P.select(&plain, key),
        }
    }
    commit();
}

// ----------------------------------------------- what GTK holds, written out

const Out = struct {
    text: std.ArrayList(u8) = .empty,

    fn add(o: *Out, comptime fmt: []const u8, args: anytype) void {
        const piece = gpa.print(fmt, args) catch oom();
        defer gpa.free(piece);
        o.text.appendSlice(gpa, piece) catch oom();
    }

    fn string(o: *Out, text: []const u8) void {
        o.text.append(gpa, '"') catch oom();
        for (text) |byte| {
            if (byte == '"' or byte == '\\') o.text.append(gpa, '\\') catch oom();
            o.text.append(gpa, byte) catch oom();
        }
        o.text.append(gpa, '"') catch oom();
    }

    fn keys(o: *Out, model: *c.GListModel) void {
        o.text.append(gpa, '[') catch oom();
        const n = c.g_list_model_get_n_items(model);
        var i: u32 = 0;
        while (i < n) : (i += 1) {
            const object = c.g_list_model_get_item(model, i);
            c.g_object_unref(object);
            const row: *Row = @ptrCast(@alignCast(object));
            o.add("{s}{d}", .{ if (i == 0) "" else ",", row.key });
        }
        o.text.append(gpa, ']') catch oom();
    }
};

fn focusName() []const u8 {
    const focus = c.gtk_window_get_focus(window) orelse return "nothing";
    if (c.gtk_widget_is_ancestor(focus, @ptrCast(@alignCast(note_entry))) != 0) return "note";
    if (c.gtk_widget_is_ancestor(focus, @ptrCast(@alignCast(filter_entry))) != 0) return "filter";
    if (c.gtk_widget_get_parent(focus) == list) return "list";
    return std.mem.span(c.g_type_name_from_instance(@ptrCast(focus)));
}

var dumps: usize = 0;

/// Everything here is read from GTK's widgets and list objects, not from
/// the state. The script compares it with a separate model.
fn onDumpSignal(_: c.gpointer) callconv(.c) c.gboolean {
    var o: Out = .{};
    defer o.text.deinit(gpa);
    o.add("{{\"mode\":\"{s}\",\"note\":", .{@tagName(opt.mode)});
    o.string(fieldText(note_entry));
    o.add(",\"note_cursor\":{d},\"note_bound\":{d},\"echo\":", .{ caret(note_entry).cursor, caret(note_entry).bound });
    o.string(std.mem.span(c.gtk_label_get_text(echo)));
    o.add(",\"filter\":", .{});
    o.string(fieldText(filter_entry));
    o.add(",\"status\":", .{});
    o.string(std.mem.span(c.gtk_label_get_text(status)));
    o.add(",\"focus\":\"{s}\",\"base\":", .{focusName()});
    o.keys(@ptrCast(list_store));
    o.add(",\"shown\":", .{});
    o.keys(@ptrCast(selection));
    const at = c.gtk_single_selection_get_selected(selection);
    o.add(",\"selected_position\":{d},\"viewport\":{d},\"rows\":[", .{
        if (at == c.GTK_INVALID_LIST_POSITION) @as(i64, -1) else @as(i64, at), c.gtk_widget_get_height(scroller),
    });
    var first = true;
    var child = c.gtk_widget_get_first_child(list);
    while (child != null) : (child = c.gtk_widget_get_next_sibling(child)) {
        const box = c.gtk_widget_get_first_child(child) orelse continue;
        const b: *Bound = @ptrCast(@alignCast(c.g_object_get_data(@ptrCast(box), "zk-bound") orelse continue));
        const object = c.gtk_list_item_get_item(b.list_item) orelse continue;
        const row: *Row = @ptrCast(@alignCast(object));
        var rect: c.graphene_rect_t = undefined;
        if (c.gtk_widget_compute_bounds(child, scroller, &rect) == 0) continue;
        o.add("{s}{{\"position\":{d},\"key\":{d},\"selected\":{d},\"highlighted\":{d},\"mapped\":{d},\"y\":{d:.1},\"height\":{d:.1},\"id\":", .{
            if (first) "" else ",",                                                             c.gtk_list_item_get_position(b.list_item), row.key,       c.gtk_list_item_get_selected(b.list_item),
            @intFromBool(c.gtk_widget_get_state_flags(child) & c.GTK_STATE_FLAG_SELECTED != 0), c.gtk_widget_get_mapped(child),            rect.origin.y, rect.size.height,
        });
        first = false;
        o.string(std.mem.span(c.gtk_label_get_text(b.id)));
        o.add(",\"title\":", .{});
        o.string(std.mem.span(c.gtk_label_get_text(b.title)));
        o.add("}}", .{});
    }
    var tied: usize = 0;
    for (bounds.items) |b| tied += @intFromBool(b.key != null);
    o.add("],\"row_widgets\":{d},\"tied\":{d},\"live_views\":{d},\"refused_stale\":{d}", .{
        bounds.items.len, tied, if (opt.mode == .store) board.core.living else 0, if (opt.mode == .store) board.core.stats.stale else 0,
    });
    o.add(",\"stats\":{{\"binds\":{d},\"unbinds\":{d},\"setups\":{d},\"teardowns\":{d},\"asks\":{d},\"walks\":{d},\"splices\":{d},\"repairs\":{d},\"rounds\":{d},\"announces\":{d},\"put_off\":{d},\"frames\":{d},\"views_ran\":{d}}}}}\n", .{
        stats.binds,   stats.unbinds, stats.setups,    stats.teardowns, stats.asks,   stats.walks, stats.splices,
        stats.repairs, stats.rounds,  stats.announces, stats.put_off,   stats.frames, viewsRan(),
    });
    dumps += 1;
    if (opt.dump) |path| {
        _ = c.g_file_set_contents(path.ptr, o.text.items.ptr, @intCast(o.text.items.len), null);
    }
    say("dumped {d}", .{dumps});
    return 1;
}

// --------------------------------------------------------------- the window

fn button(parent: [*c]c.GtkWidget, label: [*:0]const u8, command: Command) void {
    // The underlined letter with Alt presses the button from anywhere.
    const made = c.gtk_button_new_with_mnemonic(label);
    c.gtk_widget_set_focus_on_click(made, 0);
    connect(made, "clicked", &onButton, @backingInt(command));
    c.gtk_box_append(@ptrCast(parent), made);
}

fn field(parent: [*c]c.GtkWidget, label: [*:0]const u8, handler: anytype) *c.GtkEditable {
    const entry = c.gtk_entry_new();
    if (!opt.undo) c.gtk_editable_set_enable_undo(@ptrCast(entry), 0);
    connect(entry, "changed", handler, 0);
    const name = c.gtk_label_new_with_mnemonic(label);
    c.gtk_label_set_mnemonic_widget(@ptrCast(name), entry);
    c.gtk_widget_set_hexpand(entry, 1);
    const row = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 8);
    c.gtk_box_append(@ptrCast(row), name);
    c.gtk_box_append(@ptrCast(row), entry);
    c.gtk_box_append(@ptrCast(parent), row);
    return @ptrCast(entry);
}

fn onActivate(gtk_app: ?*c.GtkApplication, _: c.gpointer) callconv(.c) void {
    const made = c.gtk_application_window_new(gtk_app);
    window = @ptrCast(made);
    c.gtk_window_set_title(window, if (opt.mode == .store) "018 · the handle store drives this window" else "018 · control: no store");
    c.gtk_window_set_default_size(window, 860, 640);

    const root = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 8);
    inline for (.{ c.gtk_widget_set_margin_top, c.gtk_widget_set_margin_bottom, c.gtk_widget_set_margin_start, c.gtk_widget_set_margin_end }) |set| set(root, 12);

    note_entry = field(root, "_Note", &onNoteChanged);
    const echo_label = c.gtk_label_new(null);
    echo = @ptrCast(echo_label);
    c.gtk_label_set_xalign(echo, 0);
    c.gtk_label_set_ellipsize(echo, c.PANGO_ELLIPSIZE_END);
    c.gtk_box_append(@ptrCast(root), echo_label);
    filter_entry = field(root, "_Filter", &onFilterChanged);

    const buttons = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 8);
    button(buttons, "Select ne_xt (F2)", .select_next);
    button(buttons, "_Edit (F3)", .edit);
    button(buttons, "_Append (F4)", .append);
    button(buttons, "_Remove (F5)", .remove);
    button(buttons, "_Move down 3 (F6)", .move);
    button(buttons, "_Several (F7)", .several);
    button(buttons, "_Both ends (F8)", .both_ends);
    c.gtk_box_append(@ptrCast(root), buttons);
    const shortcuts = c.gtk_shortcut_controller_new();
    c.gtk_shortcut_controller_set_scope(@ptrCast(shortcuts), c.GTK_SHORTCUT_SCOPE_GLOBAL);
    inline for (@typeInfo(Command).@"enum".field_names, 0..) |_, k| {
        c.gtk_shortcut_controller_add_shortcut(@ptrCast(shortcuts), c.gtk_shortcut_new(
            c.gtk_keyval_trigger_new(c.GDK_KEY_F2 + k, 0),
            c.gtk_callback_action_new(&onShortcut, @ptrFromInt(k), null),
        ));
    }
    c.gtk_widget_add_controller(made, shortcuts);

    // The list: store -> filter -> selection -> view. GTK never picks a row
    // by itself here: the state says which row is selected.
    list_store = c.g_list_store_new(rowType()).?;
    filter = @ptrCast(@alignCast(c.gtk_custom_filter_new(&onFilterAsk, null, null)));
    const filtered = c.gtk_filter_list_model_new(@ptrCast(list_store), filter);
    selection = c.gtk_single_selection_new(@ptrCast(filtered)).?;
    c.gtk_single_selection_set_autoselect(selection, 0);
    c.gtk_single_selection_set_can_unselect(selection, 1);
    connect(selection, "notify::selected-item", &onSelectedNotify, 0);
    const factory = c.gtk_signal_list_item_factory_new();
    connect(factory, "setup", &onSetup, 0);
    connect(factory, "bind", &onBind, 0);
    connect(factory, "unbind", &onUnbind, 0);
    connect(factory, "teardown", &onTeardown, 0);
    list = c.gtk_list_view_new(@ptrCast(selection), factory);
    const list_name = c.gtk_label_new_with_mnemonic("_List");
    c.gtk_label_set_xalign(@ptrCast(list_name), 0);
    c.gtk_label_set_mnemonic_widget(@ptrCast(list_name), list);
    c.gtk_box_append(@ptrCast(root), list_name);
    scroller = c.gtk_scrolled_window_new();
    c.gtk_scrolled_window_set_child(@ptrCast(scroller), list);
    c.gtk_widget_set_vexpand(scroller, 1);
    c.gtk_box_append(@ptrCast(root), scroller);

    const status_label = c.gtk_label_new(null);
    status = @ptrCast(status_label);
    c.gtk_label_set_xalign(status, 0);
    c.gtk_label_set_ellipsize(status, c.PANGO_ELLIPSIZE_END);
    c.gtk_box_append(@ptrCast(root), status_label);
    c.gtk_window_set_child(window, root);

    // The state, and its first trip to the screen.
    const started = now();
    switch (opt.mode) {
        .store => S.init(&board, gpa, opt.rows) catch oom(),
        .plain => P.init(&plain, gpa, opt.rows) catch oom(),
    }
    const filled = now();
    if (opt.mode == .store) {
        _ = board.mount(viewNote, 0) catch oom();
        _ = board.mount(viewEcho, 0) catch oom();
        _ = board.mount(viewFilter, 0) catch oom();
        _ = board.mount(viewStatus, 0) catch oom();
    }
    commit();
    say("startup fill_state_ns={d} first_update_ns={d}", .{ filled - started, now() - filled });

    c.gtk_window_present(window);
    _ = c.gtk_widget_grab_focus(@ptrCast(@alignCast(note_entry)));
    const frames = c.gtk_widget_get_frame_clock(made);
    connect(frames, "before-paint", &onBeforePaint, 0);
    connect(frames, "after-paint", &onAfterPaint, 0);
    if (opt.timing) {
        clock.last = now();
        clock.on = true;
        _ = c.g_signal_add_emission_hook(c.g_signal_lookup("event", c.gdk_surface_get_type()), 0, &onSurfaceEvent, null, null);
    }
    _ = c.g_unix_signal_add(c.SIGUSR1, &onDumpSignal, null);
    say("ready", .{});
}

fn option(arg: []const u8, comptime key: []const u8) ?[]const u8 {
    return if (std.mem.startsWith(u8, arg, key ++ "=")) arg[key.len + 1 ..] else null;
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--plain")) {
            opt.mode = .plain;
        } else if (std.mem.eql(u8, arg, "--upper")) {
            opt.upper = true;
        } else if (std.mem.eql(u8, arg, "--no-guard")) {
            opt.guard = false;
        } else if (std.mem.eql(u8, arg, "--coarse")) {
            opt.coarse = true;
        } else if (std.mem.eql(u8, arg, "--undo")) {
            opt.undo = true;
        } else if (std.mem.eql(u8, arg, "--tracked-callbacks")) {
            opt.tracked_callbacks = true;
        } else if (std.mem.eql(u8, arg, "--no-announce")) {
            opt.announce = false;
        } else if (std.mem.eql(u8, arg, "--timing")) {
            opt.timing = true;
        } else if (std.mem.eql(u8, arg, "--no-split")) {
            clock.split = false;
        } else if (option(arg, "--rows")) |value| {
            opt.rows = try std.fmt.parseInt(usize, value, 10);
        } else if (option(arg, "--dump")) |value| {
            opt.dump = try arena.dupeSentinel(u8, value, 0);
        } else return error.UnknownArgument;
    }
    // Non-unique: every run is its own process with its own window.
    const gtk_app = c.gtk_application_new("dev.zkit.research.gtk018", c.G_APPLICATION_NON_UNIQUE);
    defer c.g_object_unref(gtk_app);
    connect(gtk_app, "activate", &onActivate, 0);
    if (c.g_application_run(@ptrCast(gtk_app), 0, null) != 0) return error.GtkExitedWithAnError;
}
