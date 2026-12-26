//! Owns the small map of the whole planet, with a box where each open map is looking.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const native = @import("z_kit").native;
const Bridge = @import("../bridge.zig").Bridge;
const Embedded = @import("../zui_embed.zig").Embedded;
const component = @import("shell/Overview.zui");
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
    embedded: Embedded = .{},
    area: ?*c.GtkWidget = null,
    close_idle: c.guint = 0,
    /// The whole planet, painted once per size and look and reused every frame.
    base: ?*c.cairo_surface_t = null,
    base_size: geo.Size = .{},
    base_look: prefs.Look = .{},
    /// The planet's tile, which ships with the app. Null if it could not be read.
    planet: ?wt.mvt.Tile = null,
    signals: ui.Connections = .{},

    /// Puts the overview at the end of `parent`, a box that outlives it.
    pub fn create(gpa: std.mem.Allocator, app: *App, parent: *c.GtkWidget) !*Overview {
        const self = try gpa.create(Overview);
        errdefer gpa.destroy(self);
        const owner = try app.owner.child();
        errdefer owner.deinit();
        self.* = .{ .gpa = gpa, .app = app, .owner = owner };
        if (app.world_hub) |hub| self.planet = hub.wholePlanet(app.worker.io, gpa) catch null;
        errdefer if (self.planet) |*planet| planet.deinit();

        const root = try self.embedded.openWithSurfaces(owner, Bridge.fromWorker(app.worker), component, .{
            .on_close = try .init(owner, self, requestClose),
        }, &.{.{
            .kind = "overview-canvas",
            .surface = .{ .context = self, .create = createCanvas, .destroy = dropCanvas },
        }});
        ui.append(parent, root);
        _ = try g.RenderEffect.new(owner, self, repaint);
        _ = try g.ImmediateEffect.new(owner, self, repaintLook);
        return self;
    }

    pub fn destroy(self: *Overview) void {
        if (self.close_idle != 0) _ = c.g_source_remove(self.close_idle);
        self.owner.deinit();
        if (self.base) |base| c.cairo_surface_destroy(base);
        if (self.planet) |*planet| planet.deinit();
        self.gpa.destroy(self);
    }

    fn createCanvas(raw: ?*anyopaque, _: native.sdk.Ref, _: [*:0]const u8, _: *?*anyopaque) callconv(.c) ?*c.GtkWidget {
        const self = of(raw);
        const area = ui.widget(c.gtk_drawing_area_new());
        self.area = area;
        c.gtk_drawing_area_set_draw_func(@ptrCast(area), onDraw, self, null);
        const drag = c.gtk_gesture_drag_new();
        self.signals.connect(drag, "drag-begin", onDragBegin, self);
        self.signals.connect(drag, "drag-update", onDragUpdate, self);
        c.gtk_widget_add_controller(area, @ptrCast(drag));
        return area;
    }

    fn dropCanvas(raw: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
        const self = of(raw);
        self.signals.disconnectAll();
        c.gtk_drawing_area_set_draw_func(@ptrCast(self.area.?), null, null, null);
        self.area = null;
    }

    fn of(data: ?*anyopaque) *Overview {
        return @ptrCast(@alignCast(data.?));
    }

    // The window publishes this at the start of the frame. Invalidate this
    // view before the write returns, while GTK can still paint it this frame.
    fn repaintLook(self: *Overview) anyerror!void {
        _ = try self.app.looks.shown.get();
        if (self.area) |area| c.gtk_widget_queue_draw(area);
    }

    fn repaint(self: *Overview) anyerror!void {
        _ = try self.app.active_pane.get();
        for (self.app.panes) |slot| if (try slot.get()) |pane| {
            _ = try pane.viewport.get();
        };
        if (self.area) |area| c.gtk_widget_queue_draw(area);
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
        // Clip the canvas to the inside of the card's one-pixel border.
        const r = @min(11.0, size.w / 2, size.h / 2);
        const pi: f64 = std.math.pi;
        c.cairo_save(cr);
        defer c.cairo_restore(cr);
        c.cairo_new_sub_path(cr);
        c.cairo_arc(cr, size.w - r, r, r, -pi / 2, 0);
        c.cairo_arc(cr, size.w - r, size.h - r, r, 0, pi / 2);
        c.cairo_arc(cr, r, size.h - r, r, pi / 2, pi);
        c.cairo_arc(cr, r, r, r, pi, 3 * pi / 2);
        c.cairo_close_path(cr);
        c.cairo_clip(cr);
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
        const area = self.area orelse return;
        const size: geo.Size = .{ .w = @floatFromInt(c.gtk_widget_get_width(area)), .h = @floatFromInt(c.gtk_widget_get_height(area)) };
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

    // Changing the switch retires this very host. Let dispatch return before
    // the shell effect can close it, and cancel the idle if the view goes first.
    fn requestClose(self: *Overview, _: void) anyerror!void {
        if (self.close_idle == 0) self.close_idle = c.g_idle_add_full(c.G_PRIORITY_HIGH_IDLE, closeLater, self, null);
    }

    fn closeLater(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self = of(data);
        self.close_idle = 0;
        ui.report(self.app.layout.overview.set(false));
        return c.G_SOURCE_REMOVE;
    }
};
