//! Its own file so the transit look's lane owns its key and touches no other thing floating on the map.
//!
//! The key to the transit look's lines: what each kind looks like, and what
//! the map does not know. There only while that look is shown.
const c = @import("c");
const g = @import("reactive_graph");
const carto = @import("../ground/carto.zig");
const transit = @import("../ground/transit.zig");
const ui = @import("../ui.zig");
const Look = @import("../prefs.zig").Look;

/// Must stay at its address from `build` to `deinit`: each row's drawing keeps it.
pub const TransitKey = struct {
    shown: g.RwSignal(Look),
    root: *c.GtkWidget,
    rows: [transit.Mode.all.len]Row,

    const Row = struct { key: *TransitKey, mode: transit.Mode, area: *c.GtkWidget };

    /// `shown` is the look on screen. The caller puts `root` where it goes.
    pub fn build(self: *TransitKey, shown: g.RwSignal(Look)) void {
        self.shown = shown;
        self.root = ui.box(c.GTK_ORIENTATION_VERTICAL, 2);
        ui.addClass(self.root, "card");
        ui.addClass(self.root, "transit-key");
        c.gtk_widget_set_halign(self.root, c.GTK_ALIGN_START);
        c.gtk_widget_set_visible(self.root, 0);
        ui.a11yName(self.root, "Key to the lines");
        for (&self.rows, transit.Mode.all) |*row, mode| {
            row.* = .{ .key = self, .mode = mode, .area = ui.widget(c.gtk_drawing_area_new()) };
            const line = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 8);
            c.gtk_widget_set_size_request(row.area, 34, 12);
            c.gtk_widget_set_valign(row.area, c.GTK_ALIGN_CENTER);
            c.gtk_drawing_area_set_draw_func(@ptrCast(row.area), onDrawKey, row, null);
            ui.append(line, row.area);
            ui.append(line, ui.label(mode.word(), null));
            ui.append(self.root, line);
        }
        const told = ui.label("Colours show the kind of line. This map has no service colours or line numbers.", "transit-key-note");
        c.gtk_label_set_wrap(@ptrCast(told), 1);
        c.gtk_label_set_max_width_chars(@ptrCast(told), 24);
        ui.append(self.root, told);
    }

    pub fn watch(self: *TransitKey, owner: g.Owner) !void {
        _ = try g.RenderEffect.new(owner, self, show);
    }

    /// The widgets can outlive this; their drawing cannot.
    pub fn deinit(self: *TransitKey) void {
        for (&self.rows) |*row| c.gtk_drawing_area_set_draw_func(@ptrCast(row.area), null, null, null);
    }

    /// The key is there with the look it explains, in that look's own colours.
    fn show(self: *TransitKey) anyerror!void {
        const look = try self.shown.get();
        c.gtk_widget_set_visible(self.root, @intFromBool(look.style == .transit));
        for (&self.rows) |*row| c.gtk_widget_queue_draw(row.area);
    }

    fn onDrawKey(_: ?*c.GtkDrawingArea, cr: ?*c.cairo_t, w: c_int, h: c_int, data: ?*anyopaque) callconv(.c) void {
        const row: *Row = @ptrCast(@alignCast(data.?));
        const look = row.key.shown.getUntracked() catch return;
        // On the ground's own colour, as on the map.
        const pal = carto.Palette.of(.{ .style = .transit, .dark = look.dark });
        c.cairo_set_source_rgb(cr, pal.land.r, pal.land.g, pal.land.b);
        c.cairo_paint(cr);
        transit.drawKeyLine(cr.?, row.mode, .{ .style = .transit, .dark = look.dark }, 0, @floatFromInt(w), @as(f64, @floatFromInt(h)) / 2);
    }
};
