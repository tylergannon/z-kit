//! Owns what offline areas look like over a map: their outlines, their names and the frame for a new one.
//!
//! `pane.zig` decides when in a frame this is painted, with its one call to `paint`.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const areas_mod = @import("areas.zig");
const geo = @import("../geo.zig");
const state = @import("../state.zig");

/// One map view's drawing of the areas. It must stay at its address once watched.
pub const Overlay = struct {
    app: *state.App,
    /// The map it is drawn over, and which one that is: only the main map frames a new area.
    area: *c.GtkWidget,
    index: u8,
    /// The names of the areas, shaped once each. Dropped whenever the list changes.
    tags: [8]?*c.PangoLayout = @splat(null),

    pub fn watch(self: *Overlay, owner: g.Owner) !void {
        _ = try g.RenderEffect.new(owner, self, changed);
    }

    /// Call after the owner it was watched under is disposed.
    pub fn deinit(self: *Overlay) void {
        self.dropTags();
    }

    fn dropTags(self: *Overlay) void {
        for (&self.tags) |*tag| {
            if (tag.*) |layout| c.g_object_unref(layout);
            tag.* = null;
        }
    }

    /// Whether this map outlines the offline areas now: while their list is
    /// open, while a new one is framed, and whenever Offline Only is on, so
    /// that where the saved map ends can be seen.
    fn shown(self: *Overlay) !bool {
        const areas = &self.app.areas;
        return try areas.panel_open.getUntracked() or try areas.framing.getUntracked() or try self.app.prefs.offline_only.getUntracked();
    }

    /// The offline areas, their list being open, the frame for a new one: each changes what is drawn over the map.
    fn changed(self: *Overlay) anyerror!void {
        const areas = &self.app.areas;
        _ = try areas.list();
        _ = try areas.panel_open.get();
        _ = try areas.framing.get();
        _ = try self.app.prefs.offline_only.get();
        if (self.index == 0) _ = try areas.preview.get();
        self.dropTags();
        c.gtk_widget_queue_draw(self.area);
    }

    /// Outlines of the offline areas, each with its name, and the frame for a new one.
    pub fn paint(self: *Overlay, snapshot: *c.GtkSnapshot, cam: geo.Camera, size: geo.Size, dark: bool) void {
        if (!(self.shown() catch false)) return;
        const areas = &self.app.areas;
        const world = self.app.map.world;
        const line: c.GdkRGBA = if (dark) .{ .red = 0.45, .green = 0.72, .blue = 1.0, .alpha = 0.95 } else .{ .red = 0.05, .green = 0.42, .blue = 0.85, .alpha = 0.95 };
        // The name on its plate: white on the deep blue of the light look, near black on the pale blue of the dark one.
        const white: c.GdkRGBA = .{ .red = 1, .green = 1, .blue = 1, .alpha = 1 };
        const ink: c.GdkRGBA = if (dark) .{ .red = 0.04, .green = 0.09, .blue = 0.17, .alpha = 1 } else white;
        for (areas.infos, 0..) |*info, i| {
            const r = areas_mod.onScreen(world, cam, size, info.spec.bounds);
            if (r.x1 < 0 or r.y1 < 0 or r.x0 > size.w or r.y0 > size.h) continue;
            outline(snapshot, &line, r, if (info.updated_at == 0) 1 else 2);
            // Named where there is room for a name, at the corner that is in view.
            if (i >= self.tags.len or r.width() < 96 or r.height() < 40) continue;
            if (self.tags[i] == null) {
                const layout = c.gtk_widget_create_pango_layout(self.area, null) orelse continue;
                // An area that has never been whole says so on the map too: its outline is a promise, not yet kept.
                var words: [areas_mod.max_name_bytes + 32]u8 = undefined;
                const text = std.fmt.bufPrint(&words, "{s}{s}", .{ info.name(), if (info.updated_at == 0) " \u{00B7} not whole yet" else "" }) catch info.name();
                c.pango_layout_set_text(layout, text.ptr, @intCast(text.len));
                c.pango_layout_set_width(layout, 240 * c.PANGO_SCALE);
                c.pango_layout_set_ellipsize(layout, c.PANGO_ELLIPSIZE_MIDDLE);
                const attrs = c.pango_attr_list_new();
                c.pango_attr_list_insert(attrs, c.pango_attr_weight_new(c.PANGO_WEIGHT_BOLD));
                c.pango_attr_list_insert(attrs, c.pango_attr_size_new_absolute(11 * c.PANGO_SCALE));
                c.pango_layout_set_attributes(layout, attrs);
                c.pango_attr_list_unref(attrs);
                self.tags[i] = layout;
            }
            const layout = self.tags[i].?;
            var tw: c_int = 0;
            var th: c_int = 0;
            c.pango_layout_get_pixel_size(layout, &tw, &th);
            const x = @max(r.x0, 0);
            const y = @max(r.y0, 0);
            const plate_w: f32 = @floatFromInt(tw + 12);
            const plate_h: f32 = @floatFromInt(th + 6);
            if (x + plate_w > r.x1 or y + plate_h > r.y1) continue;
            fillRect(snapshot, &line, x, y, plate_w, plate_h);
            c.gtk_snapshot_save(snapshot);
            c.gtk_snapshot_translate(snapshot, &.{ .x = x + 6, .y = y + 3 });
            c.gtk_snapshot_append_layout(snapshot, layout, &ink);
            c.gtk_snapshot_restore(snapshot);
        }
        if (self.index != 0) return;
        const preview = (areas.preview.getUntracked() catch null) orelse return;
        const f = preview.rect;
        // Everything outside the frame is held back, so the frame is what the eye is left with.
        const shade: c.GdkRGBA = .{ .red = 0, .green = 0, .blue = 0, .alpha = if (dark) 0.42 else 0.26 };
        fillRect(snapshot, &shade, 0, 0, size.w, f.y0);
        fillRect(snapshot, &shade, 0, f.y1, size.w, size.h - f.y1);
        fillRect(snapshot, &shade, 0, f.y0, f.x0, f.height());
        fillRect(snapshot, &shade, f.x1, f.y0, size.w - f.x1, f.height());
        const bad: c.GdkRGBA = .{ .red = 0.85, .green = 0.22, .blue = 0.17, .alpha = 1 };
        outline(snapshot, if (preview.allowed) &white else &bad, f, 3);
        outline(snapshot, if (preview.allowed) &line else &bad, f.grow(-3), 1);
    }
};

fn fillRect(snapshot: *c.GtkSnapshot, rgba: *const c.GdkRGBA, x: f32, y: f32, w: f32, h: f32) void {
    if (w <= 0 or h <= 0) return;
    const rect: c.graphene_rect_t = .{ .origin = .{ .x = x, .y = y }, .size = .{ .width = w, .height = h } };
    c.gtk_snapshot_append_color(snapshot, rgba, &rect);
}

fn outline(snapshot: *c.GtkSnapshot, rgba: *const c.GdkRGBA, r: geo.Rect, thick: f32) void {
    fillRect(snapshot, rgba, r.x0, r.y0, r.width(), thick);
    fillRect(snapshot, rgba, r.x0, r.y1 - thick, r.width(), thick);
    fillRect(snapshot, rgba, r.x0, r.y0 + thick, thick, r.height() - 2 * thick);
    fillRect(snapshot, rgba, r.x1 - thick, r.y0 + thick, thick, r.height() - 2 * thick);
}
