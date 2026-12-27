//! Its own file so the transit look's lane owns its key and touches no other thing floating on the map.
//!
//! The key to the transit look's lines: what each kind looks like, and what
//! the map does not know. There only while that look is shown.
const std = @import("std");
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
            ui.append(line, ui.label(row.mode.word(), null));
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
        drawSample(cr.?, row.mode, look.dark, w, h);
    }
};

fn drawSample(cr: *c.cairo_t, mode: transit.Mode, dark: bool, w: c_int, h: c_int) void {
    const look: Look = .{ .style = .transit, .dark = dark };
    carto.set(cr, carto.Palette.of(look).land, 1);
    c.cairo_paint(cr);
    transit.drawKeyLine(cr, mode, look, 0, @floatFromInt(w), @as(f64, @floatFromInt(h)) / 2);
}

test "transit key lists every mode once in reading order with its label" {
    const Mode = transit.Mode;
    const order = [_]Mode{ .rail, .metro, .light_rail, .tram, .ferry };
    const words = [_][]const u8{ "Rail", "Metro", "Light rail", "Tram", "Ferry" };
    try std.testing.expectEqual(@typeInfo(Mode).@"enum".field_names.len, Mode.all.len);
    try std.testing.expectEqualSlices(Mode, &order, &Mode.all);
    for (Mode.all, words) |mode, word| try std.testing.expectEqualStrings(word, mode.word());
}

fn argb(rgb: carto.Rgb) u32 {
    const r: u32 = @intFromFloat(@round(rgb.r * 255));
    const g8: u32 = @intFromFloat(@round(rgb.g * 255));
    const b: u32 = @intFromFloat(@round(rgb.b * 255));
    return 0xff000000 | (r << 16) | (g8 << 8) | b;
}

test "transit key paints each sample in its map ink on the matching ground" {
    // Magnify the sample so even the thin strokes have fully covered pixels.
    const scale = 4;
    const w = 34 * scale;
    const h = 12 * scale;
    var pixels: [w * h]u32 = @splat(0);
    const surface = c.cairo_image_surface_create_for_data(@ptrCast(&pixels), c.CAIRO_FORMAT_ARGB32, w, h, w * 4).?;
    defer c.cairo_surface_destroy(surface);
    const cr = c.cairo_create(surface).?;
    defer c.cairo_destroy(cr);
    c.cairo_scale(cr, scale, scale);
    for ([_]bool{ false, true }) |dark| {
        const pal = carto.Palette.of(.{ .style = .transit, .dark = dark });
        for (transit.Mode.all) |mode| {
            const ink = switch (mode) {
                .rail => pal.rail,
                .metro => pal.lines.metro,
                .light_rail => pal.lines.light_rail,
                .tram => pal.lines.tram,
                .ferry => pal.lines.ferry,
            };
            drawSample(cr, mode, dark, w / scale, h / scale);
            c.cairo_surface_flush(surface);
            try std.testing.expectEqual(argb(pal.land), pixels[0]);
            try std.testing.expect(std.mem.findScalar(u32, &pixels, argb(ink)) != null);
        }
    }
}
