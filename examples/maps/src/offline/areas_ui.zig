//! Adapts the Maps area model to typed ZUI views at the shell's two GTK mount points.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const areas_mod = @import("areas.zig");
const state = @import("../state.zig");
const ui = @import("../ui.zig");
const Embedded = @import("../zui_embed.zig").Embedded;
const PanelView = @import("offline/OfflinePanel.zui");
const Row = @import("offline/OfflineRow.zui");
const Frame = @import("offline/FrameCard.zui");

comptime {
    std.debug.assert(areas_mod.max_name_bytes == @sizeOf(@FieldType(Frame.Name, "buffer")));
}

/// The shell keeps its native menu button so Preferences can open it directly.
pub const Panel = struct {
    app: *state.App,
    model: *areas_mod.Areas,
    button: *c.GtkWidget,
    popover: *c.GtkWidget,
    spinner: *c.GtkWidget,
    caption: *c.GtkWidget,
    embedded: Embedded = .{},
    records: Row.Records = .empty,

    pub fn build(self: *Panel, owner: g.Owner, app: *state.App) !void {
        self.* = .{
            .app = app,
            .model = &app.areas,
            .button = ui.widget(c.gtk_menu_button_new()),
            .popover = ui.widget(c.gtk_popover_new()),
            .spinner = ui.widget(c.gtk_spinner_new()),
            .caption = ui.label("Offline Areas", null),
        };
        errdefer c.g_object_unref(c.g_object_ref_sink(self.button));
        const face = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 6);
        ui.append(face, self.spinner);
        ui.append(face, self.caption);
        ui.append(face, ui.widget(c.gtk_image_new_from_icon_name("pan-down-symbolic")));
        c.gtk_menu_button_set_child(@ptrCast(self.button), face);
        c.gtk_widget_set_tooltip_text(self.button, "Keep parts of the map on this computer");
        c.gtk_menu_button_set_popover(@ptrCast(self.button), self.popover);
        ui.connect(self.popover, "show", onShown, self);
        ui.connect(self.popover, "closed", onClosed, self);

        const root = try self.mount(owner, app);
        errdefer self.embedded.close();
        configure(root, .panel);
        c.gtk_popover_set_child(@ptrCast(self.popover), root);
        _ = try g.RenderEffect.new(self.embedded.owner, self, showButton);
        _ = try g.watch(self.embedded.owner, self, asked, open, false);
    }

    fn mount(self: *Panel, owner: g.Owner, app: *state.App) !*c.GtkWidget {
        // The first render can allocate records before open returns an owner.
        errdefer self.dropRecords();
        const root = try self.embedded.open(app, PanelView, .{
            .availability = switch (app.areas.closed) {
                inline else => |v| @field(PanelView.Availability, @tagName(v)),
            },
            .loaded = app.areas.loaded.split()[0],
            .records = try .new(owner, self, snapshot),
            .usage = try .new(owner, self, usage),
            .refusal = try .new(owner, self, refusal),
            .offline_only = app.prefs.offline_only.split()[0],
            .action = try .init(owner, .{self}, act),
            .doc = &self.embedded.doc,
        });
        errdefer self.embedded.close();
        try self.embedded.owner.onCleanup(self, dropRecords);
        return root;
    }

    fn dropRecords(self: *Panel) void {
        self.records.deinit(self.app.rt.allocator);
    }

    // Each keyed component keeps just its id and a Memo. No slice into a
    // worker result survives replacement of the store's manifest.
    fn snapshot(self: *Panel) !Row.Snapshot {
        const list = try self.model.list();
        const revision = try self.model.rev.getUntracked();
        try self.records.ensureTotalCapacity(self.app.rt.allocator, list.len);
        self.records.clearRetainingCapacity();
        for (list) |*info| {
            const progress = info.progress;
            const phase = self.model.phase(info);
            var a: Row.Area = .{
                .phase = switch (phase) {
                    inline else => |v| @field(Row.Phase, @tagName(v)),
                },
                .updating = info.updating,
                .fault = if (self.model.faultOf(info.id)) |fault| fault.words() else null,
                .fraction = if (progress.total_tiles == 0) 0 else @as(f64, @floatFromInt(progress.done_tiles)) / @as(f64, @floatFromInt(progress.total_tiles)),
            };
            a.title.len = info.title_len;
            @memcpy(a.title.buffer[0..a.title.len], info.name());
            var when: [64]u8 = undefined;
            var buf: [32]u8 = undefined;
            _ = try std.fmt.bufPrint(&a.size, "{s}", .{areas_mod.sizeText(&buf, progress.bytes)});
            _ = try std.fmt.bufPrint(&a.detail, "{s} on disk · {s} · zoom {d}–{d}", .{
                std.mem.sliceTo(&a.size, 0), day(&when, info.updated_at), info.spec.min_zoom, info.spec.max_zoom,
            });
            _ = areas_mod.countText(&a.done, progress.done_tiles);
            _ = areas_mod.countText(&a.total, progress.total_tiles);
            self.records.putAssumeCapacityNoClobber(info.id, a);
        }
        return .{ .items = &self.records, .revision = revision };
    }

    fn usage(self: *Panel) !PanelView.Usage {
        const totals = try self.model.totals.get();
        var value: PanelView.Usage = .{};
        var buf: [32]u8 = undefined;
        _ = try std.fmt.bufPrint(&value.areas, "{s}", .{areas_mod.sizeText(&buf, totals.areas)});
        _ = try std.fmt.bufPrint(&value.browsed, "{s}", .{areas_mod.sizeText(&buf, try self.app.cache.used.get())});
        if (totals.free) |free| _ = try std.fmt.bufPrint(&value.free, "{s}", .{areas_mod.sizeText(&buf, free)});
        return value;
    }

    fn refusal(self: *Panel) ![]const u8 {
        return (try self.model.said.get()).words();
    }

    fn act(context: struct { *Panel }, action: Row.Action) !void {
        const self = context[0];
        const model = self.model;
        ui.report(switch (action) {
            .add => blk: {
                c.gtk_popover_popdown(@ptrCast(self.popover));
                break :blk model.startFraming();
            },
            .go => |id| model.goTo(id),
            .pause => |id| model.pause(id),
            .download => |id| model.download(id),
            .update => |id| model.update(id),
            .cancel => |id| model.cancel(id),
            .delete => |id| model.remove(id),
            .rename => |change| model.rename(change.id, change.name.slice()),
        });
    }

    fn asked(self: *Panel) anyerror!u32 {
        return self.model.asked.get();
    }

    /// Preferences asked for the list: show the button and open it.
    fn open(self: *Panel, _: u32, _: ?u32) anyerror!void {
        c.gtk_widget_set_visible(self.button, 1);
        c.gtk_menu_button_popup(@ptrCast(self.button));
    }

    fn showButton(self: *Panel) anyerror!void {
        const busy = try self.model.busy();
        c.gtk_widget_set_visible(self.spinner, @intFromBool(busy != 0));
        c.gtk_spinner_set_spinning(@ptrCast(self.spinner), @intFromBool(busy != 0));
        if (busy != 0) {
            ui.setTextFmt(self.caption, "Downloading {d} {s}", .{ busy, if (busy == 1) "area" else "areas" });
        } else ui.setText(self.caption, "Offline Areas");
    }

    /// The day an area was last downloaded whole, in this computer's own time.
    fn day(buf: []u8, unix: i64) []const u8 {
        if (unix == 0) return "Not whole yet";
        const when = c.g_date_time_new_from_unix_local(unix) orelse return "Updated";
        defer c.g_date_time_unref(when);
        const text = c.g_date_time_format(when, "%-e %b %Y") orelse return "Updated";
        defer c.g_free(text);
        return std.fmt.bufPrint(buf, "Updated {s}", .{std.mem.span(text)}) catch "Updated";
    }

    fn onShown(_: ?*c.GtkWidget, data: ?*anyopaque) callconv(.c) void {
        const self: *Panel = @ptrCast(@alignCast(data.?));
        ui.report(self.model.panel_open.set(true));
        ui.report(self.model.refresh());
        if (self.app.cache.net) |net| ui.report(net.measure());
    }

    fn onClosed(_: ?*c.GtkWidget, data: ?*anyopaque) callconv(.c) void {
        const self: *Panel = @ptrCast(@alignCast(data.?));
        ui.report(self.model.panel_open.set(false));
    }
};

/// The overlay itself is placed by GTK relative to the native map pane.
pub const FrameCard = struct {
    app: *state.App,
    root: *c.GtkWidget = undefined,
    embedded: Embedded = .{},
    draft: g.RwSignal(Frame.Name),
    was_on: bool = false,

    pub fn build(self: *FrameCard, owner: g.Owner, app: *state.App) !void {
        self.* = .{ .app = app, .draft = try .new(owner, .{}) };
        self.root = try self.embedded.open(app, Frame, .{
            .preview = try .new(owner, self, preview),
            .saving = app.areas.saving.split()[0],
            .offline_only = app.prefs.offline_only.split()[0],
            .draft = self.draft,
            .action = try .init(owner, .{self}, act),
            .width = areas_mod.card_width,
        });
        errdefer self.embedded.close();
        configure(self.root, .frame);
        // Escape also applies when a button, rather than the field, has focus.
        const keys = c.gtk_event_controller_key_new();
        ui.connect(keys, "key-pressed", onKey, self);
        c.gtk_widget_add_controller(self.root, keys);
        _ = try g.RenderEffect.new(self.embedded.owner, self, place);
    }

    fn wide(self: *FrameCard) !bool {
        const pane = try self.app.panes[0].get() orelse return true;
        return (try pane.size.get()).w >= areas_mod.narrow_below;
    }

    fn place(self: *FrameCard) !void {
        const on = (try self.app.areas.preview.get()) != null;
        c.gtk_widget_set_visible(self.root, @intFromBool(on));
        defer self.was_on = on;
        if (!on) return;
        const side = try self.wide();
        c.gtk_widget_set_halign(self.root, if (side) c.GTK_ALIGN_END else c.GTK_ALIGN_FILL);
        c.gtk_widget_set_valign(self.root, if (side) c.GTK_ALIGN_CENTER else c.GTK_ALIGN_END);
        if (!self.was_on) {
            try self.draft.set(.{});
            const doc = &self.embedded.doc;
            try doc.perform(doc.getElementById("name") orelse return error.MissingField, .focus);
        }
    }

    fn preview(self: *FrameCard) !Frame.Preview {
        const model = &self.app.areas;
        const frame = try model.preview.get() orelse return .{};
        const totals = try model.totals.get();
        var p: Frame.Preview = .{
            .ground = frame.bounds != null,
            .allowed = frame.allowed,
            .space = if (totals.free) |free| free >= frame.bytes else true,
            .low = !try self.wide(),
            .refusal = (try model.said.get()).words(),
        };
        var n: [16]u8 = undefined;
        var r: [24]u8 = undefined;
        var f: [32]u8 = undefined;
        _ = try std.fmt.bufPrint(&p.estimate, "Roughly {s} ({s} tiles)", .{ areas_mod.rough(&r, frame.bytes), areas_mod.countText(&n, frame.tiles) });
        if (totals.free) |free| {
            _ = try std.fmt.bufPrint(&p.disk, "Free on this disk: {s}", .{areas_mod.sizeText(&f, free)});
        } else {
            _ = try std.fmt.bufPrint(&p.disk, "Free room on this disk could not be told.", .{});
        }
        return p;
    }

    fn act(context: struct { *FrameCard }, action: Frame.Action) !void {
        const self = context[0];
        ui.report(switch (action) {
            .cancel => self.app.areas.stopFraming(),
            .download => |name| self.app.areas.save(name.slice()),
        });
    }

    fn onKey(_: ?*c.GtkEventControllerKey, keyval: c.guint, _: c.guint, _: c.GdkModifierType, data: ?*anyopaque) callconv(.c) c.gboolean {
        if (keyval != c.GDK_KEY_Escape) return 0;
        const self: *FrameCard = @ptrCast(@alignCast(data.?));
        ui.report(self.app.areas.stopFraming());
        return 1;
    }
};

// Tier 1 leaves natural-size limits and pre-insertion byte rejection to the
// embedding shell. Configure only the static controls, before GTK lays them out.
fn configure(widget: *c.GtkWidget, view: enum { panel, frame }) void {
    const name = std.mem.span(c.gtk_widget_get_css_name(widget));
    if (std.mem.eql(u8, name, "scrolledwindow")) {
        c.gtk_scrolled_window_set_propagate_natural_height(@ptrCast(widget), 1);
        c.gtk_scrolled_window_set_max_content_height(@ptrCast(widget), 440);
        return;
    }
    if (std.mem.eql(u8, name, "label")) {
        if (c.gtk_label_get_wrap(@ptrCast(widget)) != 0) {
            const chars: c_int = if (view == .frame) 40 else if (c.gtk_widget_has_css_class(widget, "areas-note") != 0) 52 else 36;
            c.gtk_label_set_max_width_chars(@ptrCast(widget), chars);
        }
        return;
    }
    if (std.mem.eql(u8, name, "entry")) return ui.limitBytes(widget, areas_mod.max_name_bytes);
    if (!std.mem.eql(u8, name, "box")) return;
    var child = c.gtk_widget_get_first_child(widget);
    while (child) |w| : (child = c.gtk_widget_get_next_sibling(w)) configure(w, view);
}
