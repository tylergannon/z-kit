//! Typed projections of the guide store for the cards and sidebar.
//! The sidebar also hosts the guide icons and file dialogs.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const state = @import("../state.zig");
const ui = @import("../ui.zig");
const guides = @import("guides.zig");
const guide_file = @import("guide_file.zig");
const App = state.App;

const native = @import("z_kit").native;
const embed = @import("../zui_embed.zig");
const SpotsView = @import("guides/Spots.zui");
const Picker = @import("guides/Keeper.zui");
const Row = @import("guides/GuideRow.zui");
const palette: Row.Palette = .{ .symbols = guides.symbols };

fn copy(dest: []u8, src: []const u8) void {
    std.debug.assert(src.len < dest.len);
    @memcpy(dest[0..src.len], src);
}

pub const Spots = struct {
    pub fn props(owner: g.Owner, app: *App) !SpotsView.Props {
        return .{
            .home = try .new(owner, Source{ .app = app, .spot = .home }, Source.read),
            .work = try .new(owner, Source{ .app = app, .spot = .work }, Source.read),
            .action = try .init(owner, app, act),
        };
    }

    const Source = struct {
        app: *App,
        spot: guides.Spot,

        fn read(self: Source) !SpotsView.Info {
            const all = &self.app.guides;
            var info: SpotsView.Info = .{};
            if (try all.at(self.spot)) |ref| {
                info.set = true;
                if (try all.shown(ref)) |place| copy(&info.name, place.name.text());
            }
            const subject = try all.openSubject();
            info.offer = subject != .none and !try all.is(self.spot, subject);
            if (info.offer) copy(&info.subject, (try all.nameOf(subject)).text());
            return info;
        }
    };

    fn act(app: *App, action: SpotsView.Action) !void {
        const spot: guides.Spot = if (action.spot == .home) .home else .work;
        const all = &app.guides;
        switch (action.request) {
            .go => try all.go(try all.at(spot) orelse return),
            .use_open => _ = try all.set(spot, try all.openSubject()),
            .middle => {
                const at = try app.middle() orelse return;
                _ = try all.set(spot, .{ .place = .fromCoordinates(at.lat, at.lon) });
            },
            .clear => try all.clear(spot),
        }
    }

    fn icon(_: ?*anyopaque, _: native.sdk.Ref, kind: [*:0]const u8, _: *?*anyopaque) callconv(.c) ?*c.GtkWidget {
        const area = ui.widget(c.gtk_drawing_area_new());
        const home = std.mem.eql(u8, std.mem.span(kind), "home");
        c.gtk_drawing_area_set_draw_func(@ptrCast(area), if (home) draw(.home) else draw(.work), null, null);
        return area;
    }

    fn draw(comptime spot: guides.Spot) c.GtkDrawingAreaDrawFunc {
        return struct {
            fn paint(area: [*c]c.GtkDrawingArea, cr: ?*c.cairo_t, w: c_int, h: c_int, _: ?*anyopaque) callconv(.c) void {
                var ink: c.GdkRGBA = undefined;
                c.gtk_widget_get_color(ui.widget(area), &ink);
                c.cairo_set_source_rgba(cr, ink.red, ink.green, ink.blue, ink.alpha);
                drawSpot(cr.?, spot, @as(f64, @floatFromInt(w)) / 2, @as(f64, @floatFromInt(h)) / 2, @as(f64, @floatFromInt(@min(w, h))) / 16);
            }
        }.paint;
    }
};

/// The guides' colours, as the map paints them: the same six the sidebar shows.
pub const tints = blk: {
    var out: [guides.colours.len]c.GdkRGBA = undefined;
    for (guides.colours, &out) |hex, *slot| {
        const n = std.fmt.parseInt(u24, hex[1..], 16) catch unreachable;
        slot.* = .{
            .red = @as(f32, @floatFromInt(n >> 16)) / 255.0,
            .green = @as(f32, @floatFromInt((n >> 8) & 0xff)) / 255.0,
            .blue = @as(f32, @floatFromInt(n & 0xff)) / 255.0,
            .alpha = 1,
        };
    }
    break :blk out;
};

/// Draws Home's house or Work's case around a middle, `k` pixels to the unit, in the colour set.
pub fn drawSpot(cr: *c.cairo_t, spot: guides.Spot, x: f64, y: f64, k: f64) void {
    switch (spot) {
        .home => {
            // Roof and walls in one outline, with a door cut out by the even-odd rule.
            c.cairo_move_to(cr, x, y - 7 * k);
            c.cairo_line_to(cr, x + 7.5 * k, y - 0.5 * k);
            c.cairo_line_to(cr, x + 5.5 * k, y - 0.5 * k);
            c.cairo_line_to(cr, x + 5.5 * k, y + 6.5 * k);
            c.cairo_line_to(cr, x - 5.5 * k, y + 6.5 * k);
            c.cairo_line_to(cr, x - 5.5 * k, y - 0.5 * k);
            c.cairo_line_to(cr, x - 7.5 * k, y - 0.5 * k);
            c.cairo_close_path(cr);
            c.cairo_rectangle(cr, x - 1.5 * k, y + 2 * k, 3 * k, 4.5 * k);
        },
        .work => {
            c.cairo_rectangle(cr, x - 7 * k, y - 3 * k, 14 * k, 9.5 * k);
            // The handle: a frame above the case.
            c.cairo_rectangle(cr, x - 3.5 * k, y - 6.5 * k, 7 * k, 3.5 * k);
            c.cairo_rectangle(cr, x - 2 * k, y - 5 * k, 4 * k, 2 * k);
            // The clasp line.
            c.cairo_rectangle(cr, x - 7 * k, y + 0.5 * k, 14 * k, 1.2 * k);
        },
    }
    c.cairo_set_fill_rule(cr, c.CAIRO_FILL_RULE_EVEN_ODD);
    c.cairo_fill(cr);
}

fn summary(guide: *const guides.Guide) Row.Guide {
    var result = Row.Guide{
        .id = guide.id,
        .symbol = @intCast(guide.symbol % guides.symbols.len),
        .colour = guide.colour,
        .count = guide.entries.len,
    };
    copy(&result.name, guide.name.text());
    return result;
}

fn currentNotice(all: *guides.Guides) ![]const u8 {
    return switch (try all.notice.get()) {
        .none => "",
        .guides_full => "There is no room for another guide. Delete one you no longer need first.",
        .guide_full => "This guide is full. Take a place out of it first.",
        .places_full => "There is no room to keep another place. Take one out of a guide or out of Saved first.",
    };
}

/// For a card that composes <Keeper model={keeper} /> directly. The subject
/// is resolved at dispatch too, so an old card selection is never retained.
pub fn keeperModel(owner: g.Owner, app: *App, context: anytype, comptime subject: fn (@TypeOf(context)) anyerror!guides.Subject) !Picker.Model {
    const Source = struct {
        all: *guides.Guides,
        card: @TypeOf(context),

        fn read(self: @This()) !Picker.Membership {
            const current = try subject(self.card);
            if (current == .none) return .{};
            const ref = try self.all.refOf(current);
            var held = try self.all.store.read();
            defer held.deinit();
            const lib = held.value;
            const uses: guides.Uses = if (ref) |known| lib.uses(known) else .{};
            var result: Picker.Membership = .{ .available = true, .home = uses.home, .work = uses.work };
            for (lib.list.slice()) |*guide| {
                var item = summary(guide);
                item.member = if (ref) |known| guide.has(known) != null else false;
                try result.guides.append(item);
            }
            return result;
        }

        fn act(self: @This(), action: Picker.Action) !void {
            const current = try subject(self.card);
            if (current == .none) return;
            switch (action) {
                .home, .work => {
                    const spot: guides.Spot = if (action == .home) .home else .work;
                    if (try self.all.is(spot, current)) try self.all.clear(spot) else _ = try self.all.set(spot, current);
                },
                .guide => |id| try self.all.toggle(id, current),
                .create => try self.all.createWith(current),
            }
        }
    };
    const source = Source{ .all = &app.guides, .card = context };
    return .{
        .membership = try .new(owner, source, Source.read),
        .notice = try .new(owner, &app.guides, currentNotice),
        .palette = palette,
        .action = try .init(owner, source, Source.act),
    };
}

const View = @import("guides/GuidesPanel.zui");

pub const Panel = struct {
    app: *App,
    root: *c.GtkWidget,
    doc: *native.Document,
    confirm: g.RwSignal(?View.Fate) = undefined,
    focus: g.RwSignal(?Focus) = undefined,
    choosing: ?*c.GCancellable = null,
    exporting: u32 = 0,

    const Focus = struct { id: u32, role: []const u8 };

    pub fn props(self: *Panel, owner: g.Owner) !View.Props {
        const all = &self.app.guides;
        self.confirm = try .new(owner, null);
        self.focus = try .new(owner, null);
        return .{
            .index = try .new(owner, all, index),
            .head = try .new(owner, all, head),
            .entries = try .new(owner, all, entries),
            .open = all.open,
            .palette = palette,
            .notice = try .new(owner, all, currentNotice),
            .said = try .new(owner, all, message),
            .question = try .new(owner, all, question),
            .undo = try .new(owner, all, undo),
            .offline = self.app.prefs.offline_only.split()[0],
            .confirmation = self.confirm.split()[0],
            .drop = try .init(owner, self, reorder),
            .action = try .init(owner, self, act),
        };
    }

    pub fn surfaces(_: *Panel) [3]embed.SurfaceBinding {
        return .{
            .{ .kind = "home", .surface = .{ .create = Spots.icon } },
            .{ .kind = "work", .surface = .{ .create = Spots.icon } },
            // The embedded sidebar still reserves three slots until the shell owns these icons.
            .{ .kind = "guide-zone", .surface = .{ .create = unusedSlot } },
        };
    }

    pub fn watch(self: *Panel, owner: g.Owner) !void {
        _ = try g.RenderEffect.new(owner, self, disarmOnChange);
        _ = try g.Effect.new(owner, self, focusEditor);
    }

    pub fn deinit(self: *Panel) void {
        if (self.choosing) |cancel| {
            // The completion may already be queued, including a successful one.
            c.g_object_set_data(@ptrCast(cancel), "guide-panel", null);
            c.g_cancellable_cancel(cancel);
        }
        self.choosing = null;
    }

    fn disarmOnChange(self: *Panel) !void {
        const id = try self.app.guides.open.get();
        if (try self.confirm.getUntracked()) |armed| {
            if (armed.id != id) try self.confirm.set(null);
        }
    }

    fn focusEditor(self: *Panel) !void {
        // Structural effects mount or move the keyed row before these commands.
        const all = &self.app.guides;
        const doc = self.doc;
        if (try all.naming.get()) |id| {
            if (try all.open.getUntracked() == id) {
                if (doc.getElementById("guide-name")) |node| {
                    try doc.perform(node, .focus);
                    try doc.perform(node, .select_all);
                }
            }
            try all.naming.set(null);
        }
        if (try self.focus.get()) |request| {
            var buf: [32]u8 = undefined;
            if (doc.getElementById(View.nodeId(&buf, request.role, request.id))) |node| try doc.perform(node, .focus);
            try self.focus.set(null);
        }
    }

    fn index(all: *guides.Guides) !Row.Index {
        var result: Row.Index = .{ .buffer = @splat(.{}) };
        var held = try all.store.field(.list).read();
        defer held.deinit();
        for (held.value.slice()) |*guide| try result.append(summary(guide));
        return result;
    }

    fn head(all: *guides.Guides) !Row.Guide {
        const id = try all.open.get() orelse return .{};
        const list = all.store.field(.list);
        try list.trackMembership();
        const one = list.atKey(id);
        const name = try one.field(.name).tryGet() orelse return .{};
        const places = one.field(.entries);
        try places.trackMembership();
        var held = try places.readUntracked();
        defer held.deinit();
        var result = Row.Guide{
            .id = id,
            .symbol = try one.field(.symbol).get(),
            .colour = try one.field(.colour).get(),
            .count = held.value.len,
        };
        copy(&result.name, name.text());
        return result;
    }

    fn entries(all: *guides.Guides) !View.Entries {
        var result: View.Entries = .{ .buffer = @splat(.{}) };
        const id = try all.open.get() orelse return result;
        const list = all.store.field(.list);
        try list.trackMembership();
        const one = list.atKey(id);
        if (try one.field(.id).tryGet() == null) return result;
        var held = try one.field(.entries).read();
        defer held.deinit();
        for (held.value.slice()) |*entry| {
            var item = View.Entry{ .id = entry.id, .guide = id };
            if (try all.shown(entry.ref)) |shown| {
                copy(&item.name, shown.name.text());
                copy(&item.about, shown.about.text());
            } else copy(&item.name, "No longer kept");
            copy(&item.note, entry.note.text());
            try result.append(item);
        }
        return result;
    }

    fn message(all: *guides.Guides) ![210]u8 {
        var buf: [200]u8 = undefined;
        var result: [210]u8 = @splat(0);
        copy(&result, (try all.said.get()).words(&buf));
        return result;
    }

    fn undo(all: *guides.Guides) !View.Undo {
        return switch (try all.undoWhat() orelse return .none) {
            .entry => .entry,
            .guide => .guide,
        };
    }

    fn question(all: *guides.Guides) !View.Question {
        var incoming = try all.incoming.read();
        defer incoming.deinit();
        if (incoming.value.*) |*file| {
            var result: View.Question = .{ .file = .{ .known = file.known, .places = file.staged.len } };
            if (file.name_taken) copy(&result.file.name, file.staged.name.text());
            return result;
        }
        if (try all.trip_ask.get()) |ask| return .{ .trip = .{
            .replaces = ask.replaces,
            .places = ask.places,
            .fits = ask.fits,
        } };
        return .none;
    }

    fn act(self: *Panel, action: View.Action) !void {
        const all = &self.app.guides;
        const pending = try self.confirm.getUntracked();
        if (pending != null) try self.confirm.set(null);
        switch (action) {
            .fresh => return all.createWith(.none),
            .back => return all.open.set(null),
            .undo => {
                _ = try all.undo();
                return;
            },
            .import => return self.importGuide(),
            .yes => return if (try question(all) == .file) all.confirmImport() else all.confirmTrip(),
            .no => {
                try all.cancelImport();
                return all.cancelTrip();
            },
            else => {},
        }
        const id = try all.open.getUntracked() orelse return;
        const one = all.store.field(.list).atKey(id);
        switch (action) {
            .delete => {
                if (pending != null and pending.?.id == id) return all.delete(id);
                const fate = try all.fate(id);
                try self.confirm.set(.{ .id = id, .leave = fate.leave, .stay = fate.stay });
            },
            .export_file => self.exportGuide(id),
            .trip => try all.startTrip(id),
            .show => try all.frame(id),
            .name => |text| try all.rename(id, text),
            .colour => |colour| try all.setLook(id, try one.field(.symbol).getUntracked(), colour),
            .symbol => |symbol| try all.setLook(id, symbol, try one.field(.colour).getUntracked()),
            .go => |entry| try all.go((try one.field(.entries).atKey(entry).getUntracked()).ref),
            .out => |entry| try all.remove(id, entry),
            .note => |edit| try all.setNote(id, edit.id, edit.text),
            .move => |move| {
                try all.nudge(id, move.id, move.down);
                try self.focus.set(.{ .id = move.id, .role = "go" });
            },
            .focus => |request| try self.focus.set(.{ .id = request.id, .role = if (request.edit) "note" else "read" }),
            else => unreachable,
        }
    }

    fn of(data: ?*anyopaque) *Panel {
        return @ptrCast(@alignCast(data.?));
    }

    fn unusedSlot(_: ?*anyopaque, _: native.sdk.Ref, _: [*:0]const u8, _: *?*anyopaque) callconv(.c) ?*c.GtkWidget {
        return null;
    }

    fn reorder(self: *Panel, drop: View.Drop) !void {
        if (try self.app.browse.list_mode.getUntracked() != .guides) return;
        const all = &self.app.guides;
        const guide = try all.open.getUntracked() orelse return;
        const id, const destination = blk: {
            var held = try all.store.field(.list).atKey(guide).field(.entries).readUntracked();
            defer held.deinit();
            const items = held.value.slice();
            var from: ?usize = null;
            var target: ?usize = if (drop.before == null) items.len else null;
            // A drop may come from another app. Accept only the exact payload
            // of a current row in this guide, including both numeric IDs.
            var buffer: [32]u8 = undefined;
            for (items, 0..) |*item, i| {
                if (std.mem.eql(u8, drop.payload, View.dragPayload(&buffer, guide, item.id))) from = i;
                if (drop.before == item.id) target = i;
            }
            const start = from orelse return;
            const end = target orelse return;
            const to = if (start < end) end - 1 else end;
            if (to == start) return;
            break :blk .{ items[start].id, to };
        };
        try self.confirm.set(null);
        try all.move(guide, id, destination);
    }

    fn chooser(self: *Panel, title: [*:0]const u8) ?*c.GtkFileDialog {
        if (self.choosing != null) return null;
        const dialog = c.gtk_file_dialog_new();
        c.gtk_file_dialog_set_title(dialog, title);
        c.gtk_file_dialog_set_modal(dialog, 1);
        const filters = c.g_list_store_new(c.gtk_file_filter_get_type());
        defer c.g_object_unref(filters);
        const kinds = [_]struct { [*:0]const u8, [*:0]const u8 }{ .{ "Guides (.zkguide)", "*.zkguide" }, .{ "All files", "*" } };
        for (kinds) |kind| {
            const filter = c.gtk_file_filter_new();
            defer c.g_object_unref(filter);
            c.gtk_file_filter_set_name(filter, kind[0]);
            c.gtk_file_filter_add_pattern(filter, kind[1]);
            c.g_list_store_append(filters, filter);
        }
        c.gtk_file_dialog_set_filters(dialog, @ptrCast(filters));
        // Completion owns this reference. Deinit only detaches the panel.
        self.choosing = c.g_cancellable_new();
        c.g_object_set_data(@ptrCast(self.choosing.?), "guide-panel", self);
        return dialog;
    }

    fn exportGuide(self: *Panel, id: u32) void {
        const name = self.app.guides.store.field(.list).atKey(id).field(.name).getUntracked() catch return;
        const dialog = self.chooser("Export This Guide") orelse return;
        defer c.g_object_unref(dialog);
        // The guide's own name for the file, without what a file name cannot hold.
        var file: [140]u8 = undefined;
        var n: usize = 0;
        for (name.text()) |ch| {
            if (n == 100) break;
            file[n] = if (ch == '/' or ch < 0x20) '-' else ch;
            n += 1;
        }
        // Never half a character at the cut.
        while (n != 0 and n < name.len and (name.text()[n] & 0xC0) == 0x80) n -= 1;
        @memcpy(file[n..][0..guide_file.extension.len], guide_file.extension);
        file[n + guide_file.extension.len] = 0;
        c.gtk_file_dialog_set_initial_name(dialog, @ptrCast(&file));
        self.exporting = id;
        c.gtk_file_dialog_save(dialog, @ptrCast(@alignCast(c.gtk_widget_get_root(self.root))), self.choosing, onExportChosen, self.choosing);
    }

    fn chosen(data: ?*anyopaque) ?*Panel {
        defer c.g_object_unref(data);
        const self = of(c.g_object_get_data(@ptrCast(@alignCast(data.?)), "guide-panel") orelse return null);
        self.choosing = null;
        return self;
    }

    fn onChosen(source: [*c]c.GObject, result: ?*c.GAsyncResult, data: ?*anyopaque, comptime saving: bool) void {
        var err: [*c]c.GError = null;
        const finish = if (saving) c.gtk_file_dialog_save_finish else c.gtk_file_dialog_open_finish;
        const file = finish(@ptrCast(source), result, &err);
        defer if (file) |f| c.g_object_unref(f);
        defer if (err != null) c.g_error_free(err);
        const self = chosen(data) orelse return;
        const all = &self.app.guides;
        const path = c.g_file_get_path(file orelse return) orelse return ui.report(all.said.set(if (saving) .not_written else .{ .problem = .unreadable }));
        defer c.g_free(path);
        ui.report(if (saving) all.exportTo(self.exporting, path) else all.importFrom(path));
    }

    fn onExportChosen(source: [*c]c.GObject, result: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
        onChosen(source, result, data, true);
    }

    fn importGuide(self: *Panel) void {
        const dialog = self.chooser("Import a Guide") orelse return;
        defer c.g_object_unref(dialog);
        c.gtk_file_dialog_open(dialog, @ptrCast(@alignCast(c.gtk_widget_get_root(self.root))), self.choosing, onImportChosen, self.choosing);
    }

    fn onImportChosen(source: [*c]c.GObject, result: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
        onChosen(source, result, data, false);
    }
};

test "the mounted guide editor follows its entry and drops late input after removal" {
    const t = std.testing;
    var rig: @import("../places/world.zig").TestRig = undefined;
    try rig.start();
    defer rig.stop() catch unreachable;
    const all = &rig.app.guides;
    const id = (try all.create("Walk")).?;
    try t.expect(try all.add(id, .{ .place = .fromCoordinates(10, 20) }));
    try t.expect(try all.add(id, .{ .place = .fromCoordinates(11, 20) }));
    try rig.app.browse.list_mode.set(.guides);
    try all.open.set(id);
    const places = all.store.field(.list).atKey(id).field(.entries);
    const second = (try places.getUntracked()).slice()[1].id;

    var document = native.Document.init(t.allocator);
    const doc = &document;
    var panel: Panel = .{ .app = &rig.app, .root = undefined, .doc = doc };
    defer doc.deinit();
    doc.hooks = @import("zui_rt").hooks(rig.app.rt);
    const owner = try rig.app.owner.child();
    defer owner.deinit();
    const root = try doc.createElement(.column);
    try doc.mount(root);
    try View.mount(try owner.child(), doc, root, null, try panel.props(owner));
    _ = try g.Effect.new(owner, &panel, Panel.focusEditor);
    try doc.commit();

    var buf: [32]u8 = undefined;
    const read = doc.getElementById(View.nodeId(&buf, "read", second)).?;
    try doc.dispatch(try doc.inputFor(read, .click));
    const field = doc.getElementById(View.nodeId(&buf, "note", second)).?;
    try doc.dispatch(try doc.inputFor(field, .reject));
    try t.expectEqualStrings("guide-note error", (try doc.getAttribute(field, .class)).?);
    try doc.dispatch(try doc.inputFor(field, .{ .edit = "B" }));
    try t.expectEqualStrings("guide-note", (try doc.getAttribute(field, .class)).?);

    const go = doc.getElementById(View.nodeId(&buf, "go", second)).?;
    const up = try doc.inputFor(go, .{ .keydown = .{ .key = .up, .modifiers = .{ .alt = true } } });
    try t.expectEqual(native.sdk.Answer.prevent, doc.answer(&up));
    try t.expectEqual(field, doc.getElementById(View.nodeId(&buf, "note", second)).?);
    try doc.dispatch(try doc.inputFor(field, .{ .edit = "still B" }));
    const moved = try places.getUntracked();
    try t.expectEqual(second, moved.slice()[0].id);
    try t.expectEqualStrings("still B", moved.slice()[0].note.text());

    // An untrusted text drop must match a live entry of this guide.
    const tail = doc.getElementById("guide-drop-0").?;
    const first = moved.slice()[1].id;
    const before = doc.getElementById(View.nodeId(&buf, "drop", first)).?;
    var payload_buf: [32]u8 = undefined;
    const payload = View.dragPayload(&payload_buf, id, second);
    try t.expectEqualStrings(payload, (try doc.getAttribute(go, .draggable)).?);
    var other_buf: [32]u8 = undefined;
    for ([_][]const u8{ "trip-item:2", "guide-item:1:02", "guide-item:1:2x", View.dragPayload(&other_buf, id + 1, second) }) |invalid| {
        try doc.dispatch(try doc.inputFor(tail, .{ .drop = .{ .payload = invalid } }));
        try t.expectEqual(second, (try places.getUntracked()).slice()[0].id);
    }
    try doc.dispatch(try doc.inputFor(tail, .{ .drop = .{ .payload = payload } }));
    try t.expectEqual(second, (try places.getUntracked()).slice()[1].id);
    try doc.dispatch(try doc.inputFor(before, .{ .drop = .{ .payload = payload } }));
    try t.expectEqual(second, (try places.getUntracked()).slice()[0].id);
    try t.expectEqual(field, doc.getElementById(View.nodeId(&buf, "note", second)).?);

    const late = try doc.inputFor(field, .{ .edit = "too late" });
    try all.remove(id, second);
    try rig.app.rt.executor.runUntilIdle();
    try doc.commit();
    try t.expect(doc.getElementById(View.nodeId(&buf, "note", second)) == null);
    try doc.dispatch(late);
    try t.expectEqualStrings("", (try places.getUntracked()).slice()[0].note.text());
}

test "Spots and Keeper menu clicks act once without activating the opener" {
    const t = std.testing;
    const Probe = struct {
        calls: usize = 0,
        all: *guides.Guides,

        fn subject(_: *@This()) anyerror!guides.Subject {
            return .{ .place = .fromCoordinates(10, 20) };
        }

        fn spot(self: *@This(), action: SpotsView.Action) !void {
            self.calls += 1;
            try t.expectEqual(.home, action.spot);
            switch (action.request) {
                .middle => _ = try self.all.set(.home, try self.subject()),
                .clear => try self.all.clear(.home),
                else => return error.UnexpectedSpotAction,
            }
        }

        fn button(doc: *native.Document, node: native.Node, text: []const u8) !?native.Node {
            if (try doc.getNodeType(node) == .text and std.mem.eql(u8, std.mem.trim(u8, try doc.getText(node), " "), text)) {
                var parent = try doc.getParent(node);
                while (parent) |p| : (parent = try doc.getParent(p)) {
                    if (try doc.getElement(p) == .button) return p;
                }
            }
            var child = try doc.getFirstChild(node);
            while (child) |cnode| : (child = try doc.getNextSibling(cnode)) {
                if (try button(doc, cnode, text)) |found| return found;
            }
            return null;
        }

        fn openCount(doc: *native.Document, node: native.Node) !usize {
            var count: usize = 0;
            if (try doc.getNodeType(node) == .element and try doc.getElement(node) == .popover and
                (try doc.getAttribute(node, .open) orelse false)) count += 1;
            var child = try doc.getFirstChild(node);
            while (child) |cnode| : (child = try doc.getNextSibling(cnode)) count += try openCount(doc, cnode);
            return count;
        }

        fn click(doc: *native.Document, root: native.Node, text: []const u8, expected_open: usize) !void {
            const target = try button(doc, root, text) orelse return error.MissingButton;
            try doc.dispatch(try doc.inputFor(target, .click));
            // Setting or clearing a spot replaces the opener and its popover.
            try t.expectEqual(expected_open, try openCount(doc, root));
        }
    };
    var rig: @import("../places/world.zig").TestRig = undefined;
    try rig.start();
    defer rig.stop() catch unreachable;
    var doc = native.Document.init(t.allocator);
    defer doc.deinit();
    doc.hooks = @import("zui_rt").hooks(rig.app.rt);
    const owner = try rig.app.owner.child();
    defer owner.deinit();
    const root = try doc.createElement(.column);
    try doc.mount(root);
    var probe: Probe = .{ .all = &rig.app.guides };
    var props = try Spots.props(owner, &rig.app);
    props.action = try .init(owner, &probe, Probe.spot);
    try SpotsView.mount(try owner.child(), &doc, root, null, props);
    try Picker.mount(try owner.child(), &doc, root, null, .{
        .model = try keeperModel(owner, &rig.app, &probe, Probe.subject),
    });
    try doc.commit();

    try Probe.click(&doc, root, "Set Home", 1);
    try Probe.click(&doc, root, "Use the Middle of the Map", 0);
    try t.expectEqual(1, probe.calls);
    try Probe.click(&doc, root, "⋯", 1);
    try Probe.click(&doc, root, "Use the Middle of the Map", 0);
    try Probe.click(&doc, root, "⋯", 1);
    try Probe.click(&doc, root, "Clear", 0);
    try t.expectEqual(3, probe.calls);

    for ([_][]const u8{ "Set as Home", "Set as Work", "New Guide with This…" }) |item| {
        try Probe.click(&doc, root, "Add to Guide, Home or Work", 1);
        try Probe.click(&doc, root, item, 0);
    }
    try t.expect(try probe.all.at(.home) != null);
    try t.expect(try probe.all.at(.work) != null);
    try t.expect(try probe.all.open.getUntracked() != null);
}
