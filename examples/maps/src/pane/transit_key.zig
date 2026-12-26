//! Its own file so the transit look's lane owns its key and touches no other thing floating on the map.
//!
//! The key to the transit look's lines: what each kind looks like, and what
//! the map does not know. There only while that look is shown.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const native = @import("z_kit").native;
const Embedded = @import("../zui_embed.zig").Embedded;
const component = @import("pane/TransitKey.zui");
const carto = @import("../ground/carto.zig");
const transit = @import("../ground/transit.zig");
const ui = @import("../ui.zig");
const Look = @import("../prefs.zig").Look;

/// Must stay at its address from `build` to `deinit`: each row's drawing keeps it.
pub const TransitKey = struct {
    shown: g.RwSignal(Look),
    root: *c.GtkWidget,
    embedded: Embedded = .{},
    lines: [transit.Mode.all.len]component.Line = undefined,
    rows: [transit.Mode.all.len]Row = undefined,

    const Row = struct { look: g.ReadSignal(Look), mode: transit.Mode, area: ?*c.GtkWidget = null };

    /// The pane places this mount point before its Owner exists. Hide the
    /// whole slot with the key, so the corner box adds no gap while hidden.
    pub fn build(self: *TransitKey, shown: g.RwSignal(Look)) void {
        self.* = .{ .shown = shown, .root = ui.box(c.GTK_ORIENTATION_VERTICAL, 0) };
        c.gtk_widget_set_visible(self.root, 0);
    }

    pub fn watch(self: *TransitKey, owner: g.Owner) !void {
        for (&self.rows, &self.lines, transit.Mode.all) |*row, *line, mode| {
            row.* = .{ .look = self.shown.split()[0], .mode = mode };
            line.* = .{ .label = mode.word() };
        }
        // The legend is static. Only the pane's slot and canvas ink change.
        const legend = try self.embedded.openWithSurfaces(owner, null, component, .{
            .lines = &self.lines,
        }, &.{.{
            .kind = "transit-swatch",
            .surface = .{ .context = self, .create = createSample, .destroy = dropSample },
        }});
        errdefer self.embedded.close();
        ui.append(self.root, legend);
        _ = try g.RenderEffect.new(self.embedded.owner, self, show);
    }

    pub fn deinit(self: *TransitKey) void {
        self.embedded.close();
    }

    // bind:this records the actual nodes before the host receives the batch.
    // Match slot and generation, independent of GTK's surface creation order.
    fn createSample(raw: ?*anyopaque, target: native.sdk.Ref, _: [*:0]const u8, guest: *?*anyopaque) callconv(.c) ?*c.GtkWidget {
        const self: *TransitKey = @ptrCast(@alignCast(raw.?));
        for (self.lines, &self.rows) |line, *row| {
            const node = line.swatch orelse continue;
            if (!target.eql(node.nativeRef())) continue;
            const area = ui.widget(c.gtk_drawing_area_new());
            row.area = area;
            guest.* = row;
            c.gtk_drawing_area_set_draw_func(@ptrCast(area), onDrawKey, row, null);
            return area;
        }
        return null;
    }

    fn dropSample(_: ?*anyopaque, guest: ?*anyopaque) callconv(.c) void {
        const row: *Row = @ptrCast(@alignCast(guest.?));
        c.gtk_drawing_area_set_draw_func(@ptrCast(row.area.?), null, null, null);
        row.area = null;
    }

    /// The key is there with the look it explains, in that look's own colours.
    fn show(self: *TransitKey) anyerror!void {
        const look = try self.shown.get();
        c.gtk_widget_set_visible(self.root, @intFromBool(look.style == .transit));
        for (self.rows) |row| {
            if (row.area) |area| c.gtk_widget_queue_draw(area);
        }
    }

    fn onDrawKey(_: ?*c.GtkDrawingArea, cr: ?*c.cairo_t, w: c_int, h: c_int, data: ?*anyopaque) callconv(.c) void {
        const row: *Row = @ptrCast(@alignCast(data.?));
        const look = row.look.getUntracked() catch return;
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
