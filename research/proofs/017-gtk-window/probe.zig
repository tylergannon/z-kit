//! Drives the window from code, one step at a time with frames in between,
//! and prints what GTK did. Run with `zig build probe` on a display.
const std = @import("std");
const c = @import("gtk");
const main = @import("main.zig");
const logic = @import("logic.zig");
const trace = main.trace;
const say = main.say;
const now = main.now;
const app = &main.app;
const stats = &main.stats;

const Step = struct { name: []const u8, run: *const fn () void };

const steps = [_]Step{
    .{ .name = "The window as it opens", .run = &opened },
    .{ .name = "Text: the program changes the string, four ways of writing it to the field", .run = &textWays },
    .{ .name = "Text: no guard, so the field's \"changed\" signal is believed during the program's own write", .run = &textUnguarded },
    .{ .name = "Text: the program writes the string the field already shows", .run = &textEcho },
    .{ .name = "Text: a change arrives while Zig upper-cases every change, so the handler writes back", .run = &textRewrite },
    .{ .name = "Text: which end of a selection the cursor is put at", .run = &textSelectRegion },
    .{ .name = "Text: the field has a length limit the Zig string does not know about", .run = &textLimit },
    .{ .name = "List: filter to \"pear\", then \"pear 1\", then nothing", .run = &filterSteps },
    .{ .name = "List: the same three filters without telling GTK narrower or wider", .run = &filterNoHints },
    .{ .name = "List: the selected item is filtered out and comes back", .run = &filterSelection },
    .{ .name = "List: move the selected item down 3 as one splice", .run = &moveSplice },
    .{ .name = "List: move the selected item down 3 as a remove, then an insert", .run = &moveRemoveInsert },
    .{ .name = "List: the same remove and insert, with the program putting the selection back", .run = &moveRepaired },
    .{ .name = "List: scroll down 1,000 rows", .run = &scrollMiddle },
    .{ .name = "List: reverse all 10,000 rows in one splice", .run = &reverse },
    .{ .name = "List: what the reverse looks like once frames have been drawn", .run = &reverseSeen },
    .{ .name = "List: reverse back and ask to scroll to the top in the same event", .run = &reverseBackAndScroll },
    .{ .name = "List: ask to scroll to the top again", .run = &scrollTop },
    .{ .name = "Edit: change one visible row by writing to its label", .run = &editLabel },
    .{ .name = "Edit: change one visible row by telling GTK the row was replaced", .run = &editAnnounce },
    .{ .name = "Edit: a row that is not on screen", .run = &editOffscreen },
    .{ .name = "Edit: a change that should bring a row into the filter", .run = &editIntoFilter },
    .{ .name = "Append: two rows as one splice", .run = &appendSplice },
    .{ .name = "Append: two rows as two appends", .run = &appendTwice },
    .{ .name = "Append: two rows while scrolled to the bottom", .run = &appendAtBottom },
    .{ .name = "Append: where the list is once frames have been drawn", .run = &appendSeen },
    .{ .name = "Timings: calls into GTK from Zig", .run = &timings },
    .{ .name = "Timings: whole frames", .run = &frameTimings },
};

var next: usize = 0;
var busy = false;

pub fn start() void {
    _ = c.g_timeout_add(700, &tick, null);
}

fn tick(_: c.gpointer) callconv(.c) c.gboolean {
    if (busy) return 1;
    var buffer: [700]u8 = undefined;
    if (next > 0) {
        say("  afterwards, before the next step:", .{});
        trace.report("      ");
        say("      frames drawn: {d}, longest {d:.2} ms", .{ stats.frames, ms(stats.longest_frame_ns) });
        say("  state: {s}", .{main.stateLine(&buffer)});
    }
    if (next == steps.len) {
        say("\n== Totals\n  row widgets made {d}, discarded {d}, pointed at an item {d} times\n  deepest nesting of calls and callbacks {d}\n  times the field showed something other than what was written {d}\n  times the program put the selection back {d}", .{
            stats.setups, stats.teardowns, stats.binds, trace.deepest, stats.field_disagreed, stats.repairs,
        });
        c.gtk_window_destroy(app.window);
        return 0;
    }
    say("\n== {d}. {s}", .{ next + 1, steps[next].name });
    stats.frames = 0;
    stats.longest_frame_ns = 0;
    steps[next].run();
    next += 1;
    return 1;
}

fn ms(ns: u64) f64 {
    return @as(f64, @floatFromInt(ns)) / std.time.ns_per_ms;
}

fn us(ns: u64) f64 {
    return @as(f64, @floatFromInt(ns)) / std.time.ns_per_us;
}

/// Print what GTK called while the program's own call was still running.
fn during() void {
    say("  GTK called back before the program's call returned:", .{});
    trace.report("      ");
}

fn find(id: u32) *main.Item {
    for (app.items.items) |item| {
        if (item.id == id) return item;
    }
    unreachable;
}

/// Select a row the way a click does: through GTK, with Zig hearing of it.
fn pick(id: u32) void {
    c.gtk_single_selection_set_selected(app.selection, main.shownPositionOf(find(id)).?);
    trace.discard();
}

/// Every row is the same height, so the scrollable height says what it is.
fn rowHeight() f64 {
    return c.gtk_adjustment_get_upper(c.gtk_scrolled_window_get_vadjustment(app.scroller)) / @as(f64, @floatFromInt(main.shownCount()));
}

/// The position of the row at the top of the visible area.
fn topRow() usize {
    return @intFromFloat(main.scrollOffset() / rowHeight());
}

fn scrollTo(offset: f64) void {
    c.gtk_adjustment_set_value(c.gtk_scrolled_window_get_vadjustment(app.scroller), offset);
}

fn anyVisible() *main.Item {
    for (app.items.items) |item| {
        if (item.label != null) return item;
    }
    unreachable;
}

fn selectedId() i64 {
    return if (main.selectedByGtk()) |item| item.id else -1;
}

// ------------------------------------------------------------------- steps

fn opened() void {
    say("  {d} items: {d:.2} ms to make their GTK stand-in objects, {d:.2} ms to hand them to the store in one splice", .{ app.items.items.len, ms(stats.make_objects_ns), ms(stats.first_splice_ns) });
    say("  building the window's widgets, the 10,000 items included: {d:.2} ms", .{ms(stats.build_window_ns)});
    say("  row widgets made: {d}, each {d:.0} pixels tall, in a list area that shows about {d:.0}", .{
        stats.setups, rowHeight(), @as(f64, @floatFromInt(c.gtk_widget_get_height(app.list))) / rowHeight(),
    });
    say("  making one row widget took {d:.1} us on average, pointing one at an item {d:.1} us", .{
        us(stats.setup_ns) / @as(f64, @floatFromInt(stats.setups)), us(stats.bind_ns) / @as(f64, @floatFromInt(stats.binds)),
    });
    say("  the filter was asked about {d} rows", .{stats.filter_asks});
}

const TextCase = struct { what: []const u8, to: []const u8 };

fn textWays() void {
    app.filtering = false;
    const from = "red pear";
    say("  Each case starts from \"{s}\" with the letters \"pe\" selected by gtk_editable_select_region(4, 6).", .{from});
    for ([_]TextCase{
        .{ .what = "text added before the cursor", .to = "dark red pear" },
        .{ .what = "text added after the cursor", .to = "red pear tree" },
        .{ .what = "text replaced across the selection", .to = "red plum" },
    }) |case| {
        const edit = logic.diff(from, case.to).?;
        say("  {s}: \"{s}\". Following the edit would put the cursor at {d} and the other end of the selection at {d}.", .{
            case.what, case.to, logic.follow(4, edit), logic.follow(6, edit),
        });
        for (std.enums.values(main.Strategy)) |strategy| {
            app.strategy = .naive;
            main.setQuery(from);
            c.gtk_editable_select_region(app.entry, 4, 6);
            trace.discard();
            const before = main.caret();
            if (before.cursor != 4 or before.bound != 6) say("    unexpected start: cursor {d}, other end {d}", .{ before.cursor, before.bound });
            app.strategy = strategy;
            const started = now();
            main.setQuery(case.to);
            const took = now() - started;
            const at = main.caret();
            say("    {s}: cursor {d}, other end {d}, {d:.1} us", .{ @tagName(strategy), at.cursor, at.bound, us(took) });
            trace.report("        ");
        }
    }
    app.strategy = .follow;
}

fn textUnguarded() void {
    app.filtering = true;
    main.setQuery("");
    main.setQuery("red pear");
    trace.discard();
    app.guard = false;
    app.strategy = .naive;
    const asks = stats.filter_asks;
    main.setQuery("green");
    say("  the filter was asked about {d} rows", .{stats.filter_asks - asks});
    during();
    app.guard = true;
    app.strategy = .follow;
}

fn textEcho() void {
    main.setQuery("green");
    during();
    main.setQuery("");
    app.filtering = false;
    trace.discard();
}

fn textRewrite() void {
    say("  The field holds \"RED\" with the cursor at the end. The program inserts \"a\" there, as code and not as a key.", .{});
    main.setQuery("RED");
    c.gtk_editable_set_position(app.entry, 3);
    trace.discard();
    app.force_upper = true;
    var at: c_int = 3;
    {
        const scope = trace.call("gtk_editable_insert_text");
        defer scope.end();
        c.gtk_editable_insert_text(app.entry, "a", 1, &at);
    }
    say("  field \"{s}\", Zig string \"{s}\", cursor {d}", .{ main.fieldText(), app.query.items, main.caret().cursor });
    during();
    app.force_upper = false;
}

fn textSelectRegion() void {
    main.setQuery("red pear");
    for ([_][2]c_int{ .{ 4, 6 }, .{ 6, 4 } }) |ends| {
        c.gtk_editable_select_region(app.entry, ends[0], ends[1]);
        say("  gtk_editable_select_region({d}, {d}) leaves the cursor at {d} and the other end at {d}", .{ ends[0], ends[1], main.caret().cursor, main.caret().bound });
    }
    main.setQuery("");
    trace.discard();
}

fn textLimit() void {
    main.setQuery("");
    trace.discard();
    c.gtk_entry_set_max_length(@ptrCast(@alignCast(app.entry)), 8);
    main.setQuery("dark red plum");
    say("  guard on: field \"{s}\", Zig string \"{s}\"", .{ main.fieldText(), app.query.items });
    during();
    main.setQuery("");
    trace.discard();
    app.guard = false;
    main.setQuery("dark red plum");
    say("  guard off: field \"{s}\", Zig string \"{s}\"", .{ main.fieldText(), app.query.items });
    during();
    app.guard = true;
    c.gtk_entry_set_max_length(@ptrCast(@alignCast(app.entry)), 0);
    main.setQuery("");
    app.filtering = true;
    trace.discard();
}

fn filterTo(text: []const u8) void {
    const asks = stats.filter_asks;
    const started = now();
    main.setQuery(text);
    const took = now() - started;
    say("  \"{s}\": {d} rows shown, the filter was asked about {d} rows, {d:.2} ms until the call returned, scrolled to {d:.0}", .{ text, main.shownCount(), stats.filter_asks - asks, ms(took), main.scrollOffset() });
    trace.report("      ");
}

fn filterSteps() void {
    filterTo("pear");
    filterTo("pear 1");
    filterTo("");
}

fn filterNoHints() void {
    app.hints = false;
    filterSteps();
    app.hints = true;
}

fn filterSelection() void {
    pick(5);
    for ([_]bool{ false, true }) |repair| {
        app.repair = repair;
        say("  the program {s} the selection back", .{if (repair) "puts" else "does not put"});
        main.setQuery("pear");
        say("    filtered to \"pear\": Zig says item {d} is selected, GTK highlights item {d}", .{ app.selected.?.id, selectedId() });
        main.setQuery("");
        say("    filter cleared: Zig says item {d} is selected, GTK highlights item {d}", .{ app.selected.?.id, selectedId() });
        trace.discard();
        pick(5);
    }
}

fn moveCase(style: main.MoveStyle, repair: bool) void {
    pick(5);
    app.repair = repair;
    const from = main.indexOf(app.selected.?);
    say("  before: item {d} is selected at position {d}, scrolled to {d:.0}", .{ selectedId(), from, main.scrollOffset() });
    const started = now();
    main.moveItem(from, from + 3, style);
    const took = now() - started;
    say("  after: Zig says item {d} is selected at position {d}, GTK highlights item {d}, {d:.1} us", .{
        app.selected.?.id, main.indexOf(app.selected.?), selectedId(), us(took),
    });
    during();
    app.repair = true;
}

fn moveSplice() void {
    moveCase(.one_splice, false);
}

fn moveRemoveInsert() void {
    moveCase(.remove_then_insert, false);
}

fn moveRepaired() void {
    moveCase(.remove_then_insert, true);
}

fn scrollMiddle() void {
    pick(5);
    scrollTo(1000 * rowHeight());
}

fn reverse() void {
    say("  before: scrolled to {d:.0}; the top visible row is position {d}, which is item {d}; item {d} is selected", .{ main.scrollOffset(), topRow(), app.items.items[topRow()].id, selectedId() });
    const started = now();
    main.reverseAll();
    const took = now() - started;
    say("  when the call returned, {d:.2} ms later: scrolled to {d:.0}; the top visible row is position {d}, which is item {d}; item {d} is selected", .{
        ms(took), main.scrollOffset(), topRow(), app.items.items[topRow()].id, selectedId(),
    });
    during();
}

fn reverseSeen() void {
    say("  scrolled to {d:.0}; the top visible row is position {d}, which is item {d}", .{ main.scrollOffset(), topRow(), app.items.items[topRow()].id });
}

fn reverseBackAndScroll() void {
    main.reverseAll();
    scrollTo(0);
    say("  when the calls returned: scrolled to {d:.0}", .{main.scrollOffset()});
    trace.discard();
}

fn scrollTop() void {
    say("  found scrolled to {d:.0}", .{main.scrollOffset()});
    scrollTo(0);
    trace.discard();
}

fn editCase(id: u32, style: main.EditStyle) void {
    const item = find(id);
    const started = now();
    main.editItem(item, style);
    const took = now() - started;
    say("  item {d} is now \"{s}\" in Zig; {d} rows shown; GTK highlights item {d}; {d:.1} us", .{ id, item.title, main.shownCount(), selectedId(), us(took) });
    if (item.label) |label| {
        say("  its row widget reads \"{s}\"", .{std.mem.span(c.gtk_label_get_text(label))});
    } else say("  no row widget is showing it", .{});
    during();
}

fn editLabel() void {
    pick(5);
    say("  scrolled to {d:.0}", .{main.scrollOffset()});
    editCase(5, .label_only);
}

fn editAnnounce() void {
    editCase(5, .announce);
    // Leave the row right for the steps that follow.
    c.gtk_label_set_text(find(5).label.?, find(5).title.ptr);
}

fn editOffscreen() void {
    editCase(7000, .label_and_filter);
}

fn editIntoFilter() void {
    main.setQuery("edit");
    say("  filtered to \"edit\": {d} rows shown", .{main.shownCount()});
    trace.discard();
    say("  writing only to the label:", .{});
    editCase(3, .label_only);
    say("  also telling GTK the row was replaced by itself:", .{});
    editCase(4, .label_and_filter);
    main.setQuery("");
    trace.discard();
}

fn appendCase(style: main.AppendStyle) void {
    const started = now();
    main.appendTwo(style);
    const took = now() - started;
    say("  {d} items, {d} shown, {d:.1} us", .{ app.items.items.len, main.shownCount(), us(took) });
    during();
}

fn appendSplice() void {
    appendCase(.one_splice);
}

fn appendTwice() void {
    appendCase(.two_appends);
}

fn appendAtBottom() void {
    const adjustment = c.gtk_scrolled_window_get_vadjustment(app.scroller);
    c.gtk_adjustment_set_value(adjustment, c.gtk_adjustment_get_upper(adjustment));
    trace.discard();
    busy = true;
    _ = c.g_timeout_add(300, &appendAtBottomNow, null);
}

fn appendAtBottomNow(_: c.gpointer) callconv(.c) c.gboolean {
    trace.discard();
    say("  before: {d:.0} pixels from the bottom", .{bottomGap()});
    appendCase(.one_splice);
    say("  when the call returned: {d:.0} pixels from the bottom", .{bottomGap()});
    busy = false;
    return 0;
}

fn bottomGap() f64 {
    const adjustment = c.gtk_scrolled_window_get_vadjustment(app.scroller);
    return c.gtk_adjustment_get_upper(adjustment) - c.gtk_adjustment_get_page_size(adjustment) - main.scrollOffset();
}

fn appendSeen() void {
    say("  {d:.0} pixels from the bottom", .{bottomGap()});
    scrollTo(0);
}

// ----------------------------------------------------------------- timings

fn median(times: []u64) u64 {
    std.mem.sort(u64, times, {}, std.sort.asc(u64));
    return times[times.len / 2];
}

/// Nanoseconds per call, the median of seven rounds.
fn clock(comptime what: []const u8, comptime iterations: usize, context: anytype, comptime body: anytype) void {
    var rounds: [7]u64 = undefined;
    for (&rounds) |*round| {
        const started = now();
        for (0..iterations) |i| body(context, i);
        round.* = (now() - started) / iterations;
    }
    say("  {d: >8} ns  {s}", .{ median(&rounds), what });
}

fn timings() void {
    main.setQuery("");
    trace.discard();
    say("  Median of seven rounds. No frame is drawn inside a round.", .{});
    clock("ask GTK whether a widget is visible: the cost of any call", 1_000_000, app.list, struct {
        fn body(widget: *c.GtkWidget, _: usize) void {
            std.mem.doNotOptimizeAway(c.gtk_widget_get_visible(widget));
        }
    }.body);
    clock("make and free one stand-in object for an item", 10_000, {}, struct {
        fn body(_: void, _: usize) void {
            c.g_object_unref(c.g_object_new(c.g_type_from_name("ZkRow"), null));
        }
    }.body);
    clock("make and free one label", 10_000, {}, struct {
        fn body(_: void, _: usize) void {
            c.g_object_unref(c.g_object_ref_sink(c.gtk_label_new("row")));
        }
    }.body);
    clock("make and free one row as this window builds it: a box and two labels", 10_000, {}, struct {
        fn body(_: void, _: usize) void {
            const box = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 12);
            c.gtk_box_append(@ptrCast(box), c.gtk_label_new("12"));
            c.gtk_box_append(@ptrCast(box), c.gtk_label_new("blue plum 12"));
            c.g_object_unref(c.g_object_ref_sink(box));
        }
    }.body);
    const loose_box = c.g_object_ref_sink(c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0));
    clock("make one label and add it to a box that is not on screen", 10_000, loose_box, struct {
        fn body(box: c.gpointer, _: usize) void {
            c.gtk_box_append(@ptrCast(@alignCast(box)), c.gtk_label_new("row"));
        }
    }.body);
    const freeing = now();
    c.g_object_unref(loose_box);
    say("  {d: >8} ns  free each of those 70,000 labels with their box", .{(now() - freeing) / 70_000});

    clock("decide in Zig whether one row matches \"pear\"", 10_000, {}, struct {
        fn body(_: void, i: usize) void {
            std.mem.doNotOptimizeAway(logic.matches(app.items.items[i].title, "pear"));
        }
    }.body);
    const loose: *c.GtkLabel = @ptrCast(c.g_object_ref_sink(c.gtk_label_new("x")));
    clock("set a new text on a label that is not on screen", 100_000, loose, &setNumber);
    clock("set the text a label already has", 100_000, loose, struct {
        fn body(label: *c.GtkLabel, _: usize) void {
            c.gtk_label_set_text(label, "the same");
        }
    }.body);
    c.g_object_unref(loose);
    clock("set a new text on the status line, which is on screen", 100_000, app.status, &setNumber);
    const shown = anyVisible();
    clock("set a new text on a visible list row's label", 100_000, shown.label.?, &setNumber);
    c.gtk_label_set_text(shown.label.?, shown.title.ptr);
    trace.discard();
}

fn setNumber(label: *c.GtkLabel, i: usize) void {
    var buffer: [24]u8 = undefined;
    const text = std.mem.printSentinel(&buffer, "v{d}", .{i}, 0) catch unreachable;
    c.gtk_label_set_text(label, text.ptr);
}

const FrameKind = enum { redraw_only, row_label, status_label, filter_keystroke };
var frame_kind: FrameKind = .redraw_only;
var frame_count: usize = 0;
var frame_times: [60]u64 = undefined;
var counted_before: u64 = 0;

/// Runs at the start of each frame. Makes one change, and records how long
/// the previous frame took from its start to the end of its drawing.
fn frameTick(_: ?*c.GtkWidget, _: ?*c.GdkFrameClock, _: c.gpointer) callconv(.c) c.gboolean {
    if (frame_count > 0) frame_times[frame_count - 1] = stats.longest_frame_ns;
    if (frame_count == frame_times.len) {
        say("  {d: >8.2} ms  {s}", .{ ms(median(&frame_times)), switch (frame_kind) {
            .redraw_only => "a frame where nothing changed but a redraw was asked for",
            .row_label => "a frame after one visible row's label changed",
            .status_label => "a frame after the status line changed",
            .filter_keystroke => "a frame that changes the filter between \"pear\" and \"plum\" and draws the result",
        } });
        frame_count = 0;
        if (frame_kind == .filter_keystroke) {
            main.setQuery("");
            trace.discard();
            busy = false;
            return 0;
        }
        frame_kind = @fromBackingInt(@intCast(@backingInt(frame_kind) + 1));
    }
    stats.longest_frame_ns = 0;
    switch (frame_kind) {
        .redraw_only => c.gtk_widget_queue_draw(@ptrCast(app.window)),
        .row_label => setNumber(anyVisible().label.?, frame_count),
        .status_label => setNumber(app.status, frame_count),
        .filter_keystroke => main.setQuery(if (frame_count % 2 == 0) "pear" else "plum"),
    }
    frame_count += 1;
    return 1;
}

fn frameTimings() void {
    say("  Median of 60 frames, from the start of the frame to the end of its drawing.", .{});
    busy = true;
    frame_kind = .redraw_only;
    frame_count = 0;
    _ = c.gtk_widget_add_tick_callback(@ptrCast(app.window), &frameTick, null, null);
}

// ------------------------------------------------- for the real-input driver

fn bounds(what: []const u8, widget: ?*c.GtkWidget) void {
    var rect: c.graphene_rect_t = undefined;
    if (c.gtk_widget_compute_bounds(widget, @ptrCast(app.window), &rect) == 0) return;
    std.debug.print("bounds {s} {d:.0} {d:.0} {d:.0} {d:.0}\n", .{ what, rect.origin.x, rect.origin.y, rect.size.width, rect.size.height });
}

/// Where things are in the window, so a script can click on them.
pub fn printBounds(_: c.gpointer) callconv(.c) c.gboolean {
    bounds("field", @ptrCast(@alignCast(app.entry)));
    bounds("list", app.list);
    std.debug.print("rowheight {d:.0}\n", .{rowHeight()});
    bounds("check", @ptrCast(app.upper_check));
    for (app.buttons, 0..) |button, i| {
        var buffer: [16]u8 = undefined;
        bounds(std.mem.print(&buffer, "button{d}", .{i}) catch unreachable, button);
    }
    std.debug.print("ready\n", .{});
    return 0;
}
