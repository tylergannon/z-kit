const std = @import("std");
const ui = @import("z_kit").native;
const desktop = @import("desktop");
const gtk = @import("inspect.zig");
const Row = desktop.Row;
const expect = std.testing.expect;
const eql = std.mem.eql;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 2) return error.ExpectedMove;
    const mode = args[1];
    const cross = eql(u8, mode, "cross");
    const neighbor = eql(u8, mode, "neighbor");
    const undo = eql(u8, mode, "undo");
    if (!cross and !neighbor and !undo and !eql(u8, mode, "focused")) return error.ExpectedMove;
    var debug: std.heap.DebugAllocator(.{}) = .init;
    defer _ = debug.deinit();
    var session: desktop.Session = .{ .doc = .init(debug.allocator()) };
    defer session.doc.deinit();
    const host = try session.open();
    defer desktop.zv_gtk_free(host);
    desktop.zv_gtk_present(host);
    const doc = &session.doc;
    const active = session.app.active;
    const first = (try doc.getFirstChild(active)).?;
    const second = (try doc.getNextSibling(first)).?;
    const parts = try Row.get(doc, first);
    const field = parts.field;
    const other = (try Row.get(doc, second)).field;
    const editor = gtk.zv_gtk_widget(host, field.nativeRef()).?;
    const completed = (try doc.getFirstChild(session.app.completed)).?;
    const completed_field = (try Row.get(doc, completed)).field;
    const moving = gtk.zv_gtk_widget(host, (if (neighbor) second else first).nativeRef()).?;
    for (0..1000) |_| {
        gtk.zv_gtk_tick();
        if (gtk.zv_gtk_mapped(editor)) break;
    }
    try expect(gtk.zv_gtk_mapped(editor));
    try expect(eql(u8, std.mem.span(gtk.zv_gtk_text(editor)), "hello"));
    gtk.zv_gtk_select(editor, 1, 4);
    try expect(gtk.zv_gtk_focused(host, editor));
    var before_start: c_int = -1;
    var before_end: c_int = -1;
    try expect(gtk.zv_gtk_selection(editor, &before_start, &before_end));
    try expect(before_start == 1 and before_end == 4);

    if (undo) {
        const old = try doc.inputFor(field, .{ .edit = "stale before delete" });
        try doc.dispatch(try doc.inputFor(parts.delete, .click));
        try expect(!gtk.zv_gtk_mapped(editor));
        try doc.dispatch(try doc.inputFor(session.app.undo_button, .click));
        const after_undo = gtk.zv_gtk_stats(host).batches;
        try doc.dispatch(old);
        try expect(session.app.accepted_edits == 0 and after_undo == gtk.zv_gtk_stats(host).batches);
        try expect(eql(u8, (try doc.getAttribute(field, .value)).?, "hello"));
        const fresh = try doc.inputFor(field, .{ .edit = "" });
        try expect(old.attachment != fresh.attachment);
        std.debug.print("undo: same field, stale edit count=0, attachment {d} -> {d}\n", .{
            old.attachment, fresh.attachment,
        });
        gtk.zv_gtk_select(editor, 1, 4);
    } else if (cross) {
        try doc.insert(session.app.completed, first, session.app.completed_end);
    } else if (neighbor) {
        try doc.insert(active, second, first);
    } else {
        try doc.insert(active, first, try doc.getNextSibling(second));
    }
    if (!undo) try doc.commit();
    for (0..50) |_| gtk.zv_gtk_tick();
    const focus = gtk.zv_gtk_focused(host, editor);
    var after_start: c_int = -1;
    var after_end: c_int = -1;
    const selected = gtk.zv_gtk_selection(editor, &after_start, &after_end);
    try expect(gtk.zv_gtk_widget(host, field.nativeRef()) == editor);
    try expect((try doc.getParent(field)) == first);
    const active_widget = gtk.zv_gtk_widget(host, active.nativeRef()).?;
    const second_widget = gtk.zv_gtk_widget(host, second.nativeRef()).?;
    if (undo) {
        try expect((try doc.getFirstChild(active)) == first);
        try expect((try doc.getNextSibling(first)) == second);
        try expect(gtk.zv_gtk_first(active_widget) == moving);
        try expect(gtk.zv_gtk_next(moving) == second_widget);
        try expect(focus and selected and after_start == 1 and after_end == 4);
    } else {
        try expect((try doc.getFirstChild(active)) == second);
        try expect(gtk.zv_gtk_first(active_widget) == second_widget);
    }
    if (cross) {
        try expect((try doc.getParent(first)) == session.app.completed);
        try expect((try doc.getNextSibling(completed)) == first);
        const completed_first = gtk.zv_gtk_first(gtk.zv_gtk_widget(host, session.app.completed.nativeRef()).?).?;
        try expect(gtk.zv_gtk_next(completed_first) == moving);
    } else if (!undo) {
        try expect((try doc.getNextSibling(second)) == first);
        try expect((try doc.getNextSibling(first)) == session.app.active_end);
        try expect(gtk.zv_gtk_next(second_widget) == gtk.zv_gtk_widget(host, first.nativeRef()));
        try expect(focus and selected and after_start == 1 and after_end == 4);
    }
    const edits_before = session.app.accepted_edits;
    const stats_before = gtk.zv_gtk_stats(host);
    std.debug.print("ready {s}: moved row {d}, editor {d} unchanged, selection [{d},{d}) -> [{d},{d}), focus={any}\n", .{
        mode,         (if (neighbor) second else first).nativeRef().slot, field.nativeRef().slot,
        before_start, before_end,                                         after_start,
        after_end,    focus,
    });
    for (0..(if (cross) @as(usize, 500) else 4000)) |_| {
        gtk.zv_gtk_tick();
        if (session.failed or session.app.accepted_edits != edits_before) break;
    }
    for (0..50) |_| gtk.zv_gtk_tick();
    const stats_after = gtk.zv_gtk_stats(host);
    if (!cross) {
        try expect(!session.failed);
        try expect(session.app.accepted_edits == edits_before + 1);
        try expect(session.app.last_edit == field);
        try expect(stats_after.edits == stats_before.edits + 1);
        try expect(stats_after.batches == stats_before.batches + 1);
        try expect(eql(u8, std.mem.span(gtk.zv_gtk_text(editor)), "hXo"));
        try expect(eql(u8, (try doc.getAttribute(field, .value)).?, "hXo"));
        try expect(gtk.zv_gtk_caret(editor) == 2);
        try expect(eql(u8, (try doc.getAttribute(other, .value)).?, "Plan the week"));
        try expect(eql(u8, std.mem.span(gtk.zv_gtk_text(gtk.zv_gtk_widget(host, other.nativeRef()).?)), "Plan the week"));
        try expect((try doc.getAttribute(session.app.field, .value)) == null);
        try expect(eql(u8, std.mem.span(gtk.zv_gtk_text(gtk.zv_gtk_widget(host, session.app.field.nativeRef()).?)), ""));
        try expect(eql(u8, (try doc.getAttribute(completed_field, .value)).?, "Set up the list"));
        try expect(eql(u8, std.mem.span(gtk.zv_gtk_text(gtk.zv_gtk_widget(host, completed_field.nativeRef()).?)), "Set up the list"));
    }
    const destination = if (session.app.last_edit) |edited|
        edited.nativeRef().slot
    else
        null;
    std.debug.print("result {s}: key=X native={s} document={s} caret={d} accepted edits={d} last editor={?d} GTK changes={d} batches={d}\n", .{
        mode,
        std.mem.span(gtk.zv_gtk_text(editor)),
        (try doc.getAttribute(field, .value)).?,
        gtk.zv_gtk_caret(editor),
        session.app.accepted_edits - edits_before,
        destination,
        stats_after.edits - stats_before.edits,
        stats_after.batches - stats_before.batches,
    });
}
