const std = @import("std");
const ui = @import("z_kit").native;
const desktop = @import("desktop");
const gtk = @import("inspect.zig");
const expect = std.testing.expect;
const equal = std.testing.expectEqual;
const strings = std.testing.expectEqualStrings;

fn widget(host: *desktop.Host, node: ui.Node) *gtk.Widget {
    return gtk.zv_gtk_widget(host, node.nativeRef()).?;
}

fn user(doc: *ui.Document, node: ui.Node, data: ui.events.Data) !void {
    try doc.dispatch(try doc.inputFor(node, data));
}

fn show(host: *desktop.Host, field: *gtk.Widget) !void {
    desktop.zv_gtk_present(host);
    for (0..1000) |_| {
        gtk.zv_gtk_tick();
        if (gtk.zv_gtk_mapped(field)) return;
    }
    return error.UnmappedField;
}

test "GTK widget order, native attributes and batch counts through the todo handlers" {
    var session: desktop.Session = .{ .doc = .init(std.testing.allocator) };
    defer session.doc.deinit();
    const host = try session.open();
    defer desktop.zv_gtk_free(host);
    const doc = &session.doc;
    const app = &session.app;
    const first = (try doc.getFirstChild(app.active)).?;
    const second = (try doc.getNextSibling(first)).?;
    const sample = (try doc.getFirstChild(app.completed)).?;
    const first_parts = try desktop.Row.get(doc, first);
    const second_parts = try desktop.Row.get(doc, second);
    const sample_parts = try desktop.Row.get(doc, sample);
    const editor = widget(host, first_parts.field);
    try show(host, editor);
    try expect(widget(host, app.active) != widget(host, app.completed));
    try equal(widget(host, first), gtk.zv_gtk_first(widget(host, app.active)).?);
    try equal(widget(host, second), gtk.zv_gtk_next(widget(host, first)).?);
    try equal(@as(?*gtk.Widget, null), gtk.zv_gtk_next(widget(host, second)));
    try equal(@as(?*gtk.Widget, null), gtk.zv_gtk_widget(host, app.active_end.nativeRef()));
    try strings("2 remaining", std.mem.span(gtk.zv_gtk_text(widget(host, app.remaining))));
    try expect(!gtk.zv_gtk_sensitive(widget(host, first_parts.up)));
    try expect(!gtk.zv_gtk_sensitive(widget(host, second_parts.down)));
    try expect(gtk.zv_gtk_sensitive(widget(host, app.clear_button)));
    try expect(!gtk.zv_gtk_sensitive(widget(host, app.undo_button)));
    try expect(gtk.zv_gtk_checked(widget(host, sample_parts.checkbox)));
    try expect(!gtk.zv_gtk_checked(widget(host, first_parts.checkbox)));

    const initial = gtk.zv_gtk_stats(host);
    try equal(1, initial.batches);
    try equal(0, app.accepted_edits);
    try doc.setAttribute(first_parts.field, .value, "programmatic");
    try doc.setAttribute(first_parts.checkbox, .checked, true);
    try doc.commit();
    const programmatic = gtk.zv_gtk_stats(host);
    try equal(2, programmatic.batches);
    try expect(programmatic.edits > initial.edits);
    try expect(programmatic.toggles > initial.toggles);
    try equal(programmatic.edits - initial.edits + programmatic.toggles - initial.toggles, programmatic.suppressed - initial.suppressed);
    try equal(0, app.accepted_edits);
    try strings("programmatic", std.mem.span(gtk.zv_gtk_text(editor)));
    try expect(gtk.zv_gtk_checked(widget(host, first_parts.checkbox)));

    try user(doc, first_parts.down, .click);
    try equal(3, gtk.zv_gtk_stats(host).batches);
    try equal(widget(host, second), gtk.zv_gtk_first(widget(host, app.active)).?);
    try equal(widget(host, first), gtk.zv_gtk_next(widget(host, second)).?);
    try equal(editor, widget(host, first_parts.field));
    try user(doc, first_parts.checkbox, .{ .toggle = true });
    try equal(4, gtk.zv_gtk_stats(host).batches);
    try equal(widget(host, first), gtk.zv_gtk_next(widget(host, sample)).?);
    try strings("1 remaining", std.mem.span(gtk.zv_gtk_text(widget(host, app.remaining))));
    try user(doc, first_parts.checkbox, .{ .toggle = false });
    try equal(5, gtk.zv_gtk_stats(host).batches);
    try expect(!gtk.zv_gtk_checked(widget(host, first_parts.checkbox)));
    try strings("2 remaining", std.mem.span(gtk.zv_gtk_text(widget(host, app.remaining))));

    const stale = try doc.inputFor(first_parts.field, .{ .edit = "after delete, before undo" });
    try user(doc, first_parts.delete, .click);
    try equal(6, gtk.zv_gtk_stats(host).batches);
    try expect(!gtk.zv_gtk_mapped(editor));
    try expect(gtk.zv_gtk_sensitive(widget(host, app.undo_button)));
    try user(doc, app.undo_button, .click);
    try equal(7, gtk.zv_gtk_stats(host).batches);
    try equal(editor, widget(host, first_parts.field));
    try expect(gtk.zv_gtk_mapped(editor));
    try doc.dispatch(stale);
    try equal(7, gtk.zv_gtk_stats(host).batches);
    try strings("programmatic", std.mem.span(gtk.zv_gtk_text(editor)));
    try equal(0, app.accepted_edits);

    var released: ?*gtk.Widget = widget(host, sample_parts.field);
    gtk.zv_gtk_watch(&released);
    defer gtk.zv_gtk_unwatch(&released);
    try user(doc, app.clear_button, .click);
    try equal(8, gtk.zv_gtk_stats(host).batches);
    try equal(@as(?*gtk.Widget, null), gtk.zv_gtk_widget(host, sample_parts.field.nativeRef()));
    try equal(@as(?*gtk.Widget, null), released);
    try expect(!gtk.zv_gtk_sensitive(widget(host, app.clear_button)));
    try strings("2 remaining", std.mem.span(gtk.zv_gtk_text(widget(host, app.remaining))));
    try equal(0, app.accepted_edits);
}

test "GTK mappings and document slots stay bounded through 10,000 fixed-population cycles" {
    var session: desktop.Session = .{ .doc = .init(std.testing.allocator) };
    defer session.doc.deinit();
    const host = try session.open();
    defer desktop.zv_gtk_free(host);
    const doc = &session.doc;
    const app = &session.app;
    const first = (try doc.getFirstChild(app.active)).?;
    const last = (try doc.getNextSibling(first)).?;
    var middle = try app.makeRow(doc, "middle", false);
    try doc.insert(app.active, middle, last);
    try app.refresh(doc);
    try doc.commit();
    const original = (try desktop.Row.get(doc, middle)).field;
    try show(host, widget(host, original));
    const delayed = try doc.inputFor(original, .{ .edit = "retired" });
    var warm_host = gtk.zv_gtk_stats(host);
    var warm_doc = doc.storage();
    for (0..10_000) |cycle| {
        if (cycle % 100 == 0) gtk.zv_gtk_tick();
        try doc.destroyTree(middle);
        try doc.commit();
        middle = try app.makeRow(doc, "middle", false);
        try doc.insert(app.active, middle, last);
        try app.refresh(doc);
        try doc.commit();
        const replacement = (try desktop.Row.get(doc, middle)).field;
        try equal(original.nativeRef().slot, replacement.nativeRef().slot);
        try expect(original.nativeRef().generation != replacement.nativeRef().generation);
        try doc.dispatch(delayed);
        try equal(0, app.accepted_edits);
        try strings("middle", std.mem.span(gtk.zv_gtk_text(widget(host, replacement))));
        try strings("middle", (try doc.getAttribute(replacement, .value)).?);
        try equal(widget(host, middle), gtk.zv_gtk_next(widget(host, first)).?);
        try equal(widget(host, last), gtk.zv_gtk_next(widget(host, middle)).?);
        const stats = gtk.zv_gtk_stats(host);
        const storage = doc.storage();
        try equal(4 + 2 * cycle, stats.batches);
        if (cycle == 0) {
            warm_host = stats;
            warm_doc = storage;
        } else {
            try equal(warm_host.slots, stats.slots);
            try equal(warm_host.capacity, stats.capacity);
            try equal(warm_host.live, stats.live);
            try equal(warm_doc, storage);
        }
    }
}

test {
    _ = @import("host.zig");
}
