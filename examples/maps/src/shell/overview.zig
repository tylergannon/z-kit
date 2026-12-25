//! Owns the small map of the whole planet, with a box where each open map is looking.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const wt = @import("world_tiles");
const carto = @import("../ground/carto.zig");
const geo = @import("../geo.zig");
const prefs = @import("../prefs.zig");
const render = @import("../portland/render.zig");
const state = @import("../state.zig");
const ui = @import("../ui.zig");
const App = state.App;

/// The small whole-area map with each open pane's viewport drawn on it.
pub const Overview = struct {
    gpa: std.mem.Allocator,
    app: *App,
    owner: g.Owner,
    /// The box this was put in, and is taken out of again.
    parent: *c.GtkWidget,
    root: *c.GtkWidget,
    area: *c.GtkWidget,
    /// The whole planet, painted once per size and look and reused every frame.
    base: ?*c.cairo_surface_t = null,
    base_size: geo.Size = .{},
    base_look: prefs.Look = .{},
    /// The planet's tile, which ships with the app. Null if it could not be read.
    planet: ?wt.mvt.Tile = null,
    signals: ui.Connections = .{},

    const height = 204;

    /// Puts the overview at the end of `parent`, a box that outlives it.
    pub fn create(gpa: std.mem.Allocator, app: *App, parent: *c.GtkWidget) !*Overview {
        const self = try gpa.create(Overview);
        errdefer gpa.destroy(self);
        const owner = try app.owner.child();
        errdefer owner.deinit();
        self.* = .{
            .gpa = gpa,
            .app = app,
            .owner = owner,
            .parent = parent,
            .root = ui.widget(c.gtk_overlay_new()),
            .area = ui.widget(c.gtk_drawing_area_new()),
        };
        if (app.world_hub) |hub| self.planet = hub.wholePlanet(app.worker.io, gpa) catch null;
        errdefer if (self.planet) |*planet| planet.deinit();
        ui.addClass(self.root, "card");
        ui.addClass(self.root, "overview");
        c.gtk_widget_set_overflow(self.root, c.GTK_OVERFLOW_HIDDEN);
        c.gtk_widget_set_size_request(self.area, -1, height);
        ui.a11yName(self.area, "Overview map");
        c.gtk_widget_set_tooltip_text(self.area, "Click or drag to move the map");
        c.gtk_widget_set_cursor_from_name(self.area, "crosshair");
        c.gtk_drawing_area_set_draw_func(@ptrCast(self.area), onDraw, self, null);
        c.gtk_overlay_set_child(@ptrCast(self.root), self.area);

        errdefer self.signals.disconnectAll();
        const drag = c.gtk_gesture_drag_new();
        self.signals.connect(drag, "drag-begin", onDragBegin, self);
        self.signals.connect(drag, "drag-update", onDragUpdate, self);
        c.gtk_widget_add_controller(self.area, @ptrCast(drag));

        const close = ui.widget(c.gtk_button_new_with_label("\u{2715}"));
        c.gtk_widget_set_halign(close, c.GTK_ALIGN_END);
        c.gtk_widget_set_valign(close, c.GTK_ALIGN_START);
        c.gtk_widget_set_tooltip_text(close, "Close the overview");
        ui.a11yName(close, "Close overview");
        self.signals.connect(close, "clicked", onClose, self);
        c.gtk_overlay_add_overlay(@ptrCast(self.root), close);

        // It sits under the place list, clear of both maps.
        _ = c.g_object_ref_sink(self.root);
        ui.append(parent, self.root);
        errdefer {
            c.gtk_box_remove(@ptrCast(parent), self.root);
            c.g_object_unref(self.root);
        }
        _ = try g.RenderEffect.new(owner, self, repaint);
        _ = try g.ImmediateEffect.new(owner, self, repaintLook);
        return self;
    }

    pub fn destroy(self: *Overview) void {
        self.owner.deinit();
        self.signals.disconnectAll();
        c.gtk_drawing_area_set_draw_func(@ptrCast(self.area), null, null, null);
        c.gtk_box_remove(@ptrCast(self.parent), self.root);
        c.g_object_unref(self.root);
        if (self.base) |base| c.cairo_surface_destroy(base);
        if (self.planet) |*planet| planet.deinit();
        self.gpa.destroy(self);
    }

    fn of(data: ?*anyopaque) *Overview {
        return @ptrCast(@alignCast(data.?));
    }

    // The window publishes this at the start of the frame. Invalidate this
    // view before the write returns, while GTK can still paint it this frame.
    fn repaintLook(self: *Overview) anyerror!void {
        _ = try self.app.looks.shown.get();
        c.gtk_widget_queue_draw(self.area);
    }

    fn repaint(self: *Overview) anyerror!void {
        _ = try self.app.active_pane.get();
        for (self.app.panes) |slot| if (try slot.get()) |pane| {
            _ = try pane.viewport.get();
        };
        c.gtk_widget_queue_draw(self.area);
    }

    /// The overview shows the Mercator square across its width, cut to its
    /// height about the middle latitudes. This is how far down the square the top edge is.
    fn lift(size: geo.Size) f32 {
        return @max(0, (size.w - size.h) * 0.42);
    }

    /// A spot on the planet (as fractions of the Mercator square) in overview pixels.
    fn place(size: geo.Size, at: geo.World.Spot) geo.Point {
        return .{ .x = @floatCast(at.x * size.w), .y = @as(f32, @floatCast(at.y * size.w)) - lift(size) };
    }

    fn onDraw(_: [*c]c.GtkDrawingArea, cr: ?*c.cairo_t, w: c_int, h: c_int, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const size: geo.Size = .{ .w = @floatFromInt(w), .h = @floatFromInt(h) };
        const look = self.app.looks.shown.getUntracked() catch prefs.Look{};
        if (self.base == null or !std.meta.eql(self.base_size, size) or !std.meta.eql(self.base_look, look)) {
            if (self.base) |old| c.cairo_surface_destroy(old);
            // Match the window's pixel density so the cached map stays sharp.
            const base = c.cairo_surface_create_similar(c.cairo_get_target(cr), c.CAIRO_CONTENT_COLOR, w, h).?;
            const paint = c.cairo_create(base).?;
            defer c.cairo_destroy(paint);
            const pal = carto.Palette.of(look);
            c.cairo_set_source_rgb(paint, pal.water.r, pal.water.g, pal.water.b);
            c.cairo_paint(paint);
            if (self.planet) |*planet| {
                c.cairo_translate(paint, 0, -lift(size));
                carto.draw(paint, planet, .{ .zoom = 0, .side = size.w, .look = look });
            }
            self.base = base;
            self.base_size = size;
            self.base_look = look;
        }
        c.cairo_set_source_surface(cr, self.base, 0, 0);
        c.cairo_paint(cr);
        const active = self.app.active_pane.getUntracked() catch 0;
        const world = self.app.map.world;
        // The active pane's box is drawn last so it stays on top.
        for ([_]bool{ false, true }) |active_pass| {
            for (self.app.panes, 0..) |slot, i| {
                const pane = (slot.getUntracked() catch null) orelse continue;
                if ((i == active) != active_pass) continue;
                const viewport = pane.viewport.getUntracked() catch continue;
                const a = place(size, world.unit(.{ .x = viewport.x0, .y = viewport.y0 }));
                const b = place(size, world.unit(.{ .x = viewport.x1, .y = viewport.y1 }));
                render.drawOverviewBox(cr.?, size, a, b, @intCast(i), i == active);
            }
        }
    }

    /// Centres the active pane on the overview point that was pressed or dragged to.
    /// A flight in progress stops: the hand on the overview wins.
    fn steer(self: *Overview, x: f64, y: f64) !void {
        const size: geo.Size = .{ .w = @floatFromInt(c.gtk_widget_get_width(self.area)), .h = @floatFromInt(c.gtk_widget_get_height(self.area)) };
        if (size.w < 1) return;
        const spot = self.app.map.world.fromUnit(.{
            .x = std.math.clamp(x / size.w, 0, 1),
            .y = std.math.clamp((y + lift(size)) / size.w, 0, 1),
        });
        const active = try self.app.active_pane.getUntracked();
        const pane = try self.app.panes[active].getUntracked() orelse return;
        const cam = try pane.camera.getUntracked();
        try pane.steer(.{ .x = spot.x, .y = spot.y, .zoom = cam.zoom });
    }

    fn onDragBegin(_: ?*c.GtkGestureDrag, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).steer(x, y));
    }

    fn onDragUpdate(gesture: ?*c.GtkGestureDrag, dx: f64, dy: f64, data: ?*anyopaque) callconv(.c) void {
        var x: f64 = 0;
        var y: f64 = 0;
        _ = c.gtk_gesture_drag_get_start_point(gesture, &x, &y);
        ui.report(of(data).steer(x + dx, y + dy));
    }

    fn onClose(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).app.layout.overview.set(false));
    }
};
