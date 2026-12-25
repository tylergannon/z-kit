//! One map view: a drawing area with pan, zoom and pins, plus its floating controls.
//!
//! Pointer and key handlers only write this pane's signals or the app's inputs.
//! Painting, the readout, the scale bar and the cursor each follow from effects.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const geo = @import("../geo.zig");
const route = @import("../trips/route.zig");
const mapdata = @import("../portland/mapdata.zig");
const pins = @import("../portland/pins.zig");
const render = @import("../portland/render.zig");
const state = @import("../state.zig");
const ui = @import("../ui.zig");
const prefs = @import("../prefs.zig");
const canvas = @import("canvas.zig");
const worldview = @import("../ground/worldview.zig");
const carto = @import("../ground/carto.zig");
const marks_mod = @import("marks.zig");
const tools_mod = @import("../points/tools.zig");
const tools_ui = @import("../points/tools_ui.zig");
const guides_ui = @import("../guides/guides_ui.zig");
const guides_mod = @import("../guides/guides.zig");
const areas_mod = @import("../offline/areas.zig");
const ws = @import("world_services");
const Camera = geo.Camera;
const Point = geo.Point;

const Anim = union(enum) {
    /// Zoom toward `zoom`, keeping the world point under `anchor` still.
    zoom: struct { anchor: Point, zoom: f32 },
    /// Rise, travel and come down. `t` runs 0 to 1.
    fly: struct { flight: geo.Flight, t: f32 = 0 },
    /// Coasting after a flick, in screen pixels per second.
    fling: Point,
    /// With animations off: stay put while the pictures for `to` are fetched,
    /// then cut to it, so the cut never lands on empty ground. `left` is the
    /// longest it waits, in seconds.
    wait: struct { to: Camera, left: f32 },
};

pub const MapPane = struct {
    gpa: std.mem.Allocator,
    app: *state.App,
    state: state.Pane,
    fonts: *const render.Fonts,
    root: *c.GtkWidget,
    area: *c.GtkWidget,
    readout: *c.GtkWidget,
    corner: *c.GtkWidget,
    scale_area: *c.GtkWidget,
    scale_label: *c.GtkWidget,
    /// The key to the transit look's lines. There only while that look is shown.
    key: *c.GtkWidget,
    key_rows: [carto.Mode.all.len]KeyRow = undefined,

    signals: ui.Connections = .{},

    drag_from: Camera = .{},
    drag_last: Point = .{},
    drag_velocity: Point = .{},
    drag_time: i64 = 0,
    /// The camera and the fingers' midpoint when a pinch began.
    pinch_from: Camera = .{},
    pinch_at: Point = .{},
    /// When the last two-finger slide moved the map, to tell a flick from a stop.
    slide_time: i64 = 0,
    anim: ?Anim = null,
    tick: c.guint = 0,
    tick_time: i64 = 0,
    draws: u64 = 0,
    draw_micros: i64 = 0,
    /// Ready-drawn labels and pins. Only the draw callback touches them.
    sprites: render.Sprites,
    use_sprites: bool = true,
    /// Screen width on the left that a floating card covers; fly-to aims clear of it.
    covered_left: f32 = 0,
    /// How much of this map's left a place-of-the-world card covers when it is open here.
    card_cover: f32 = 0,
    /// The star on a saved world place. Made on first use, dropped with the pane.
    star: ?*c.PangoLayout = null,
    /// The symbols of guides, shaped once each.
    badges: [guides_mod.symbols.len]?*c.PangoLayout = @splat(null),
    /// The names of offline areas, shaped once each. Dropped whenever the list changes.
    area_tags: [8]?*c.PangoLayout = @splat(null),
    /// The user's own marks on this map: pins, the measured line, the menu's point.
    marks: marks_mod.Marks = undefined,
    /// The menu for a point of this map.
    menu: tools_ui.Menu = undefined,
    /// What a press on the map took hold of: the map itself, a measured point, or the open pin.
    held: Held = .map,
    /// From the pointer to the foot of what is held, so it does not jump to the pointer when taken.
    grip: Point = .{ .x = 0, .y = 0 },
    busy: g.Suspense = undefined,
    busy_pill: *c.GtkWidget,
    busy_spinner: *c.GtkWidget,
    /// The world's ground and names as GPU textures. Only the frame builder touches it.
    world: worldview.Layer = undefined,
    canvas_host: canvas.Host = undefined,
    /// Says when the map shown is not the newest there is: offline, or the server out of reach.
    notice: *c.GtkWidget,
    notice_text: *c.GtkWidget,
    notice_retry: *c.GtkWidget,
    /// How long each frame took to build and the gaps between frames while moving, for the stats line.
    frame_micros: [stat_samples]u32 = undefined,
    gap_micros: [stat_samples]u32 = undefined,
    gaps: usize = 0,
    /// Gaps of a tenth of a second or more while the map was moving.
    stalls: usize = 0,
    was_moving: bool = false,
    clocked_frames: usize = 0,
    last_frame: i64 = 0,
    const stat_samples = 8192;
    const Held = union(enum) { map, point: u8, pin: u32 };
    /// How far down the view that card can reach when it is at its tallest.
    const card_reach = 560;

    pub fn create(gpa: std.mem.Allocator, app: *state.App, index: u8, camera: Camera, fonts: *const render.Fonts) !*MapPane {
        const self = try gpa.create(MapPane);
        errdefer gpa.destroy(self);
        self.* = .{
            .gpa = gpa,
            .app = app,
            .state = undefined,
            .fonts = fonts,
            .root = ui.widget(c.gtk_overlay_new()),
            .area = undefined,
            .notice = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 8),
            .notice_text = ui.label("", null),
            .notice_retry = ui.widget(c.gtk_button_new_with_label("Try Again")),
            .readout = ui.label("", "readout"),
            .corner = ui.box(c.GTK_ORIENTATION_VERTICAL, 6),
            .scale_area = ui.widget(c.gtk_drawing_area_new()),
            .scale_label = ui.label("", "scale-label"),
            .key = ui.box(c.GTK_ORIENTATION_VERTICAL, 2),
            .busy_pill = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 7),
            .busy_spinner = ui.widget(c.gtk_spinner_new()),
            .sprites = .init(gpa),
        };
        errdefer self.sprites.deinit();
        self.canvas_host = .{ .ctx = self, .snapshot = onSnapshot, .resized = onResized };
        self.area = canvas.new(&self.canvas_host);
        // ZKIT_MAPS_SPRITES=off draws every label and pin afresh each frame, for comparing speed.
        const sprites_wanted = c.g_getenv("ZKIT_MAPS_SPRITES");
        self.use_sprites = sprites_wanted == null or !std.mem.eql(u8, std.mem.span(sprites_wanted), "off");
        _ = c.g_object_ref_sink(self.root);
        errdefer c.g_object_unref(self.root);
        self.build(index);
        errdefer self.signals.disconnectAll();
        try self.state.init(app, index, app.map.world.limit(camera, .{}));
        errdefer self.state.deinit();

        const owner = self.state.owner;
        try self.world.init(gpa, owner, app.world_hub, app.map.world);
        errdefer self.world.deinit();
        _ = try g.RenderEffect.new(owner, self, showNotice);
        _ = try g.watch(owner, self, offlineWanted, offlineChanged, false);
        // This pane's own count of loads it is waiting for. It goes with the pane.
        self.busy = try g.Suspense.provide(owner);
        _ = try g.RenderEffect.new(owner, self, showBusy);
        _ = try g.RenderEffect.new(owner, self, repaint);
        _ = try g.ImmediateEffect.new(owner, self, repaintLook);
        _ = try g.RenderEffect.new(owner, self, repaintWorldPins);
        self.marks = .{ .app = app, .area = self.area, .index = index };
        self.menu.build(app, index, self.area);
        try self.menu.watch(owner);
        _ = try g.RenderEffect.new(owner, self, repaintTools);
        _ = try g.RenderEffect.new(owner, self, repaintReach);
        _ = try g.RenderEffect.new(owner, self, repaintAreas);
        _ = try g.watch(owner, self, arrivals, onArrival, false);
        _ = try g.watch(owner, self, chosenLook, onChosen, true);
        _ = try g.RenderEffect.new(owner, self, showReadout);
        _ = try g.RenderEffect.new(owner, self, showScale);
        _ = try g.RenderEffect.new(owner, self, showKey);
        _ = try g.RenderEffect.new(owner, self, showCursor);
        _ = try g.watch(owner, self, wantedPlace, flyToPlace, false);
        _ = try g.watch(owner, self, wantedSpot, flyToSpot, false);
        _ = try g.watch(owner, self, wantedArea, flyToArea, false);
        _ = try g.watch(owner, self, wantedJump, flyToJump, false);
        _ = try g.watch(owner, self, steeredCount, onSteered, false);
        return self;
    }

    /// Stops the pane's effects, cuts every callback into it, then releases its
    /// widgets and frees it. The caller has already taken `root` out of its parent.
    pub fn destroy(self: *MapPane) void {
        if (self.tick != 0) c.gtk_widget_remove_tick_callback(self.area, self.tick);
        self.state.deinit();
        self.signals.disconnectAll();
        self.menu.deinit();
        self.marks.deinit();
        canvas.detach(self.area);
        self.world.deinit();
        self.sprites.deinit();
        if (self.star) |layout| c.g_object_unref(layout);
        for (self.badges) |badge| if (badge) |layout| c.g_object_unref(layout);
        self.dropAreaTags();
        c.gtk_drawing_area_set_draw_func(@ptrCast(self.scale_area), null, null, null);
        for (&self.key_rows) |*row| c.gtk_drawing_area_set_draw_func(@ptrCast(row.area), null, null, null);
        c.g_object_unref(self.root);
        self.gpa.destroy(self);
    }

    fn build(self: *MapPane, index: u8) void {
        const area = self.area;
        c.gtk_widget_set_hexpand(area, 1);
        c.gtk_widget_set_vexpand(area, 1);
        c.gtk_widget_set_focusable(area, 1);
        // The main map keeps room for the details card that floats over it.
        // Small enough that a narrow tiled window still fits the map beside the directions.
        c.gtk_widget_set_size_request(area, 180, 220);
        ui.a11yName(area, if (index == 0) "Map" else "Comparison map");
        ui.addClass(self.root, "map-pane");
        c.gtk_overlay_set_child(@ptrCast(self.root), area);

        // Bottom middle: what the map cannot show right now, in plain words.
        ui.addClass(self.notice, "card");
        ui.addClass(self.notice, "map-notice");
        c.gtk_widget_set_halign(self.notice, c.GTK_ALIGN_CENTER);
        c.gtk_widget_set_valign(self.notice, c.GTK_ALIGN_END);
        // A long notice takes a second line in a narrow map; it is never cut off at the window's edge.
        c.gtk_label_set_wrap(@ptrCast(self.notice_text), 1);
        c.gtk_label_set_max_width_chars(@ptrCast(self.notice_text), 90);
        ui.append(self.notice, self.notice_text);
        ui.addClass(self.notice_retry, "flat");
        self.signals.connect(self.notice_retry, "clicked", onRetry, self);
        ui.append(self.notice, self.notice_retry);
        c.gtk_widget_set_visible(self.notice, 0);
        c.gtk_overlay_add_overlay(@ptrCast(self.root), self.notice);

        ui.addClass(self.busy_pill, "card");
        ui.addClass(self.busy_pill, "busy-pill");
        c.gtk_widget_set_halign(self.busy_pill, c.GTK_ALIGN_CENTER);
        c.gtk_widget_set_valign(self.busy_pill, c.GTK_ALIGN_START);
        c.gtk_widget_set_can_target(self.busy_pill, 0);
        ui.append(self.busy_pill, self.busy_spinner);
        ui.append(self.busy_pill, ui.label("Finding route\u{2026}", null));
        c.gtk_widget_set_visible(self.busy_pill, 0);
        c.gtk_overlay_add_overlay(@ptrCast(self.root), self.busy_pill);

        const drag = c.gtk_gesture_drag_new();
        c.gtk_gesture_single_set_button(@ptrCast(drag), 1);
        self.signals.connect(drag, "drag-begin", onDragBegin, self);
        self.signals.connect(drag, "drag-update", onDragUpdate, self);
        self.signals.connect(drag, "drag-end", onDragEnd, self);
        c.gtk_widget_add_controller(area, @ptrCast(drag));

        const click = c.gtk_gesture_click_new();
        c.gtk_gesture_single_set_button(@ptrCast(click), 1);
        self.signals.connect(click, "pressed", onPressed, self);
        c.gtk_widget_add_controller(area, @ptrCast(click));

        // The other button opens the menu for the point under it.
        const other = c.gtk_gesture_click_new();
        c.gtk_gesture_single_set_button(@ptrCast(other), 3);
        self.signals.connect(other, "pressed", onOtherPressed, self);
        c.gtk_widget_add_controller(area, @ptrCast(other));

        // A wheel sends clicks; a trackpad sends the fingers' travel in pixels, and
        // says how fast they were going when they lifted.
        const scroll = c.gtk_event_controller_scroll_new(c.GTK_EVENT_CONTROLLER_SCROLL_BOTH_AXES | c.GTK_EVENT_CONTROLLER_SCROLL_KINETIC);
        self.signals.connect(scroll, "scroll-begin", onScrollBegin, self);
        self.signals.connect(scroll, "scroll", onScroll, self);
        self.signals.connect(scroll, "decelerate", onDecelerate, self);
        c.gtk_widget_add_controller(area, scroll);

        const pinch = c.gtk_gesture_zoom_new();
        self.signals.connect(pinch, "begin", onPinchBegin, self);
        self.signals.connect(pinch, "scale-changed", onPinch, self);
        c.gtk_widget_add_controller(area, @ptrCast(pinch));

        const motion = c.gtk_event_controller_motion_new();
        self.signals.connect(motion, "motion", onMotion, self);
        self.signals.connect(motion, "leave", onLeave, self);
        c.gtk_widget_add_controller(area, motion);

        const keys = c.gtk_event_controller_key_new();
        self.signals.connect(keys, "key-pressed", onKey, self);
        c.gtk_widget_add_controller(area, keys);

        // Zoom buttons, top right.
        const zoom = ui.box(c.GTK_ORIENTATION_VERTICAL, 0);
        ui.addClass(zoom, "card");
        ui.addClass(zoom, "zoom-box");
        c.gtk_widget_set_halign(zoom, c.GTK_ALIGN_END);
        c.gtk_widget_set_valign(zoom, c.GTK_ALIGN_START);
        const plus = ui.widget(c.gtk_button_new_with_label("+"));
        const minus = ui.widget(c.gtk_button_new_with_label("\u{2212}"));
        c.gtk_widget_set_tooltip_text(plus, "Zoom in (+)");
        c.gtk_widget_set_tooltip_text(minus, "Zoom out (\u{2212})");
        ui.a11yName(plus, "Zoom in");
        ui.a11yName(minus, "Zoom out");
        self.signals.connect(plus, "clicked", onZoomIn, self);
        self.signals.connect(minus, "clicked", onZoomOut, self);
        ui.append(zoom, plus);
        ui.append(zoom, ui.widget(c.gtk_separator_new(c.GTK_ORIENTATION_HORIZONTAL)));
        ui.append(zoom, minus);
        c.gtk_overlay_add_overlay(@ptrCast(self.root), zoom);

        // Scale bar and coordinate readout, bottom left.
        const corner = self.corner;
        c.gtk_widget_set_halign(corner, c.GTK_ALIGN_START);
        c.gtk_widget_set_valign(corner, c.GTK_ALIGN_END);
        ui.addClass(corner, "map-corner");
        c.gtk_widget_set_can_target(corner, 0);
        // The key to the lines, above them: what each kind looks like, and what the map does not know.
        ui.addClass(self.key, "card");
        ui.addClass(self.key, "transit-key");
        c.gtk_widget_set_halign(self.key, c.GTK_ALIGN_START);
        c.gtk_widget_set_visible(self.key, 0);
        ui.a11yName(self.key, "Key to the lines");
        for (&self.key_rows, carto.Mode.all) |*row, mode| {
            row.* = .{ .pane = self, .mode = mode, .area = ui.widget(c.gtk_drawing_area_new()) };
            const line = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 8);
            c.gtk_widget_set_size_request(row.area, 34, 12);
            c.gtk_widget_set_valign(row.area, c.GTK_ALIGN_CENTER);
            c.gtk_drawing_area_set_draw_func(@ptrCast(row.area), onDrawKey, row, null);
            ui.append(line, row.area);
            ui.append(line, ui.label(mode.word(), null));
            ui.append(self.key, line);
        }
        const told = ui.label("Colours show the kind of line. This map has no service colours or line numbers.", "transit-key-note");
        c.gtk_label_set_wrap(@ptrCast(told), 1);
        c.gtk_label_set_max_width_chars(@ptrCast(told), 24);
        ui.append(self.key, told);
        ui.append(corner, self.key);
        ui.addClass(self.readout, "card");
        ui.append(corner, self.readout);
        const scale = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 6);
        c.gtk_widget_set_size_request(self.scale_area, 150, 12);
        c.gtk_widget_set_valign(self.scale_area, c.GTK_ALIGN_END);
        c.gtk_drawing_area_set_draw_func(@ptrCast(self.scale_area), onDrawScale, self, null);
        ui.append(scale, self.scale_label);
        ui.append(scale, self.scale_area);
        ui.append(corner, scale);
        c.gtk_overlay_add_overlay(@ptrCast(self.root), corner);

        const credit = ui.label("\u{00A9} OpenStreetMap contributors \u{00B7} OpenFreeMap \u{00B7} OpenMapTiles", "attribution");
        c.gtk_widget_set_halign(credit, c.GTK_ALIGN_END);
        c.gtk_widget_set_valign(credit, c.GTK_ALIGN_END);
        c.gtk_widget_set_can_target(credit, 0);
        // In a narrow view the credit takes two lines rather than losing its start.
        c.gtk_label_set_wrap(@ptrCast(credit), 1);
        c.gtk_label_set_xalign(@ptrCast(credit), 1);
        c.gtk_label_set_justify(@ptrCast(credit), c.GTK_JUSTIFY_RIGHT);
        c.gtk_overlay_add_overlay(@ptrCast(self.root), credit);
    }

    fn of(data: ?*anyopaque) *MapPane {
        return @ptrCast(@alignCast(data.?));
    }

    fn scene(self: *MapPane) !pins.View {
        return .{
            .map = self.app.map,
            .cam = try self.state.camera.getUntracked(),
            .size = try self.state.size.getUntracked(),
            .shown = try self.app.matching.getUntracked(),
            .focused = try self.app.focused.getUntracked(),
            .riding = (try self.app.look_shown.getUntracked()).style == .transit,
            .selected = try self.app.selected.getUntracked(),
            .hovered = try self.app.hovered.getUntracked(),
            .saved = try self.app.saved.getUntracked(),
            .in_trip = (try self.app.trips.sequence.getUntracked()).places(),
        };
    }

    // ---- effects: the only code that touches this pane's widgets after build ----

    /// The "Finding route" pill. Reading the plan in this pane's own effect is what
    /// registers the pane with it; `busy` counts the loads this pane then waits for.
    fn showBusy(self: *MapPane) anyerror!void {
        {
            var plan = try self.app.trips.plan.read();
            plan.deinit();
        }
        const pending = try self.busy.pending();
        c.gtk_widget_set_visible(self.busy_pill, @intFromBool(pending));
        c.gtk_spinner_set_spinning(@ptrCast(self.busy_spinner), @intFromBool(pending));
    }

    // The window publishes this at the start of the frame. Invalidate this
    // view before the write returns, while GTK can still paint it this frame.
    fn repaintLook(self: *MapPane) anyerror!void {
        _ = try self.app.look_shown.get();
        c.gtk_widget_queue_draw(self.area);
    }

    /// World places marked on the map changed: results came, a card opened, one was saved.
    fn repaintWorldPins(self: *MapPane) anyerror!void {
        _ = try self.app.world.pins.get();
        c.gtk_widget_queue_draw(self.area);
    }

    /// The user's own marks changed: a pin, the measured line, a menu's point.
    fn repaintTools(self: *MapPane) anyerror!void {
        const t = &self.app.tools;
        {
            var guard = try t.pins.read();
            guard.deinit();
        }
        _ = try t.card.get();
        _ = try t.menu.get();
        _ = try t.measure.get();
        _ = try self.app.prefs.units.get();
        // A pin that becomes Home or Work changes its mark.
        _ = try self.app.guides.at(.home);
        _ = try self.app.guides.at(.work);
        c.gtk_widget_queue_draw(self.area);
    }

    /// While measuring, the line reaches for the pointer, so the pointer moving is a new picture.
    fn repaintReach(self: *MapPane) anyerror!void {
        if (!(try self.app.tools.measure.get()).on) return;
        _ = try self.state.pointer.get();
        c.gtk_widget_queue_draw(self.area);
    }

    fn dropAreaTags(self: *MapPane) void {
        for (&self.area_tags) |*tag| {
            if (tag.*) |layout| c.g_object_unref(layout);
            tag.* = null;
        }
    }

    /// Whether this map outlines the offline areas now: while their list is
    /// open, while a new one is framed, and whenever Offline Only is on, so
    /// that where the saved map ends can be seen.
    fn areasShown(self: *MapPane) !bool {
        const areas = &self.app.areas;
        return try areas.panel_open.getUntracked() or try areas.framing.getUntracked() or try self.app.prefs.offline_only.getUntracked();
    }

    /// The offline areas, their list being open, the frame for a new one: each changes what is drawn over the map.
    fn repaintAreas(self: *MapPane) anyerror!void {
        const areas = &self.app.areas;
        _ = try areas.list();
        _ = try areas.panel_open.get();
        _ = try areas.framing.get();
        _ = try self.app.prefs.offline_only.get();
        if (self.state.index == 0) _ = try areas.preview.get();
        self.dropAreaTags();
        c.gtk_widget_queue_draw(self.area);
    }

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

    /// Outlines of the offline areas, each with its name, and the frame for a new one.
    fn snapshotAreas(self: *MapPane, snapshot: *c.GtkSnapshot, view: pins.View, dark: bool) void {
        if (!(self.areasShown() catch false)) return;
        const areas = &self.app.areas;
        const world = self.app.map.world;
        const line: c.GdkRGBA = if (dark) .{ .red = 0.45, .green = 0.72, .blue = 1.0, .alpha = 0.95 } else .{ .red = 0.05, .green = 0.42, .blue = 0.85, .alpha = 0.95 };
        // The name on its plate: white on the deep blue of the light look, near black on the pale blue of the dark one.
        const white: c.GdkRGBA = .{ .red = 1, .green = 1, .blue = 1, .alpha = 1 };
        const ink: c.GdkRGBA = if (dark) .{ .red = 0.04, .green = 0.09, .blue = 0.17, .alpha = 1 } else white;
        for (areas.infos, 0..) |*info, i| {
            const r = areas_mod.onScreen(world, view.cam, view.size, info.spec.bounds);
            if (r.x1 < 0 or r.y1 < 0 or r.x0 > view.size.w or r.y0 > view.size.h) continue;
            outline(snapshot, &line, r, if (info.updated_at == 0) 1 else 2);
            // Named where there is room for a name, at the corner that is in view.
            if (i >= self.area_tags.len or r.width() < 96 or r.height() < 40) continue;
            if (self.area_tags[i] == null) {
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
                self.area_tags[i] = layout;
            }
            const layout = self.area_tags[i].?;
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
        if (self.state.index != 0) return;
        const preview = (areas.preview.getUntracked() catch null) orelse return;
        const f = preview.rect;
        // Everything outside the frame is held back, so the frame is what the eye is left with.
        const shade: c.GdkRGBA = .{ .red = 0, .green = 0, .blue = 0, .alpha = if (dark) 0.42 else 0.26 };
        fillRect(snapshot, &shade, 0, 0, view.size.w, f.y0);
        fillRect(snapshot, &shade, 0, f.y1, view.size.w, view.size.h - f.y1);
        fillRect(snapshot, &shade, 0, f.y0, f.x0, f.height());
        fillRect(snapshot, &shade, f.x1, f.y0, view.size.w - f.x1, f.height());
        const bad: c.GdkRGBA = .{ .red = 0.85, .green = 0.22, .blue = 0.17, .alpha = 1 };
        outline(snapshot, if (preview.allowed) &white else &bad, f, 3);
        outline(snapshot, if (preview.allowed) &line else &bad, f.grow(-3), 1);
    }

    fn repaint(self: *MapPane) anyerror!void {
        _ = try self.state.camera.get();
        _ = try self.app.matching.get();
        // Read by `scene`: it can change while `matching` stays the same set.
        _ = try self.app.focused.get();
        _ = try self.app.marked_street.get();
        _ = try self.app.selected.get();
        _ = try self.app.hovered.get();
        _ = try self.app.saved.get();
        _ = try self.app.trips.legs.get();
        _ = try self.app.trips.sequence.get();
        _ = try self.app.trail.count.get();
        _ = try self.app.trips.inspected.get();
        _ = try self.app.trips.turn.get();
        _ = try self.isMarked();
        try self.world.arrived.track();
        // The look chosen sets the workers going; the look on show is what is drawn.
        _ = try self.app.prefs.look.get();
        c.gtk_widget_queue_draw(self.area);
    }

    /// Says what the ground on show could not be fetched for, and offers the way out.
    fn showNotice(self: *MapPane) anyerror!void {
        const trouble = try self.world.trouble.get();
        // With areas of the user's own, the outlines on the map say where the saved map is; the notice points at them.
        const areas = &self.app.areas;
        const list = try areas.list();
        const kept = trouble == .offline and list.len != 0;
        // An outline round an area that is not whole promises less than one round a whole area.
        var part = false;
        for (list) |*info| part = part or !(info.progress.complete() and !info.updating) or info.updated_at == 0;
        // While a new area is framed the frame is the outline in sight, and it is saved nowhere: nothing is said of outlines.
        const framing = self.state.index == 0 and try areas.framing.get();
        const text: ?[*:0]const u8 = switch (trouble) {
            .none => null,
            .offline => if (kept and framing) null else if (kept and part) "Offline \u{2014} the map is saved inside the outlined areas, in part where one isn\u{2019}t whole yet" else if (kept) "Offline \u{2014} the map is only saved inside the outlined areas" else "This area isn\u{2019}t saved for offline use",
            .offline_own => "Offline \u{2014} showing the Portland map that came with the app",
            .no_server => "Can\u{2019}t reach the map server \u{2014} showing what is saved",
        };
        c.gtk_widget_set_visible(self.notice, @intFromBool(text != null));
        if (text) |words| c.gtk_label_set_text(@ptrCast(self.notice_text), words);
        c.gtk_widget_set_visible(self.notice_retry, @intFromBool(text != null and (trouble == .no_server or trouble == .offline)));
        c.gtk_button_set_label(@ptrCast(self.notice_retry), if (kept) "Offline Areas" else if (trouble == .offline) "Go to Portland" else "Try Again");
    }

    fn offlineWanted(self: *MapPane) anyerror!u32 {
        return self.app.net_epoch.get();
    }

    /// The store has gone online or offline, which changes what can be had: ask
    /// again for what was refused.
    fn offlineChanged(self: *MapPane, _: u32, _: ?u32) anyerror!void {
        try self.world.retry();
    }

    fn onRetry(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const trouble = self.world.trouble.getUntracked() catch return;
        // Offline over ground that was never saved: the bundled map is the one place to go.
        if (trouble == .offline) {
            // With areas saved, their list is the way to one of them.
            if (self.app.areas.infos.len != 0) return ui.report(self.app.areas.openPanel());
            ui.report(self.app.select(null));
            return ui.report(self.app.jumpTo(self.app.map.lat0, self.app.map.lon0, 15));
        }
        ui.report(self.world.retry());
    }

    /// With two maps open, the one the sidebar follows gets a thin frame.
    fn isMarked(self: *MapPane) !bool {
        return try self.app.show_compare.get() and try self.app.active_pane.get() == self.state.index;
    }

    fn showReadout(self: *MapPane) anyerror!void {
        const visible = try self.app.show_readout.get();
        c.gtk_widget_set_visible(self.readout, @intFromBool(visible));
        if (!visible) return;
        const cam = try self.state.camera.get();
        const world = self.app.map.world;
        // Under the pointer when it is over this map, otherwise the map's centre.
        const at: geo.World.Spot = if (try self.state.pointer.get()) |p| cam.toSpot(try self.state.size.get(), p) else .{ .x = cam.x, .y = cam.y };
        const ll = world.latLon(at);
        // Web-map zoom level, the number map users know.
        const level = world.level(cam.zoom);
        ui.setTextFmt(self.readout, "{d:.5}\u{00B0} {s}   {d:.5}\u{00B0} {s}   \u{00B7}   zoom {d:.1}", .{
            @abs(ll.lat), if (ll.lat >= 0) "N" else "S", @abs(ll.lon), if (ll.lon >= 0) "E" else "W", level,
        });
    }

    /// The scale bar for the ground at the middle of the view: Mercator stretches
    /// with latitude, so the same zoom is a different distance in Reykjavik and Cairo.
    fn scaleNow(self: *MapPane, cam: Camera, units: prefs.Units) prefs.ScaleBar {
        const world = self.app.map.world;
        const lat = world.latLon(.{ .x = cam.x, .y = cam.y }).lat;
        return .of(world.metresPerPixel(lat, cam.zoom), units, 90);
    }

    fn showScale(self: *MapPane) anyerror!void {
        const bar = self.scaleNow(try self.state.camera.get(), try self.app.prefs.units.get());
        ui.setTextFmt(self.scale_label, "{d} {s}", .{ bar.amount, bar.unit });
        c.gtk_widget_set_size_request(self.scale_area, @intFromFloat(@ceil(bar.pixels) + 4), 12);
        c.gtk_widget_queue_draw(self.scale_area);
    }

    /// The key is there with the look it explains, in that look's own colours.
    fn showKey(self: *MapPane) anyerror!void {
        const look = try self.app.look_shown.get();
        c.gtk_widget_set_visible(self.key, @intFromBool(look.style == .transit));
        for (&self.key_rows) |*row| c.gtk_widget_queue_draw(row.area);
    }

    const KeyRow = struct { pane: *MapPane, mode: carto.Mode, area: *c.GtkWidget };

    fn onDrawKey(_: ?*c.GtkDrawingArea, cr: ?*c.cairo_t, w: c_int, h: c_int, data: ?*anyopaque) callconv(.c) void {
        const row: *KeyRow = @ptrCast(@alignCast(data.?));
        const look = row.pane.app.look_shown.getUntracked() catch return;
        // On the ground's own colour, as on the map.
        const pal = carto.Palette.of(.{ .style = .transit, .dark = look.dark });
        c.cairo_set_source_rgb(cr, pal.land.r, pal.land.g, pal.land.b);
        c.cairo_paint(cr);
        carto.drawKeyLine(cr.?, row.mode, .{ .style = .transit, .dark = look.dark }, 0, @floatFromInt(w), @as(f64, @floatFromInt(h)) / 2);
    }

    fn showCursor(self: *MapPane) anyerror!void {
        const dragging = try self.state.dragging.get();
        const over_pin = try self.state.pin_hover.get() != null;
        // Measuring, or placing a pin: the next click sets a point.
        const placing = (try self.app.tools.measure.get()).on or (if (try self.app.tools.card.get()) |card| card.moving else false);
        c.gtk_widget_set_cursor_from_name(self.area, if (dragging) "grabbing" else if (placing) "crosshair" else if (over_pin) "pointer" else "grab");
    }

    fn wantedPlace(self: *MapPane) anyerror!?mapdata.PlaceIndex {
        return self.app.goto.get();
    }

    /// Runs on each "show on map" request, never on the first subscribe.
    /// Only the pane the user last touched moves.
    fn flyToPlace(self: *MapPane, wanted: ?mapdata.PlaceIndex, _: ??mapdata.PlaceIndex) anyerror!void {
        const place = wanted orelse return;
        if (try self.app.active_pane.getUntracked() != self.state.index) return;
        const cam = try self.state.camera.getUntracked();
        const size = try self.state.size.getUntracked();
        const target = self.app.map.places[place].at;
        // Keep the zoom the user chose; only come closer from far out, where pins are dots.
        const zoom: f32 = if (cam.zoom >= 1.0) cam.zoom else 1.9;
        // Aim for the part of the map no floating card covers: beside the card when
        // there is room, otherwise low in the view, under it.
        var dx: f32 = 0;
        var dy: f32 = 0;
        if (self.covered_left > 0) {
            if (size.w > self.covered_left + 360) {
                dx = self.covered_left / 2;
            } else if (size.h > 420) dy = size.h / 2 - 120;
        }
        self.flyTo(.{ .x = target.x - dx / zoom, .y = target.y - dy / zoom, .zoom = zoom });
    }

    fn wantedSpot(self: *MapPane) anyerror!?Point {
        return self.app.look_at.get();
    }

    /// A street or a turn: centre it in the part of the map no card covers, close enough to read.
    fn flyToSpot(self: *MapPane, wanted: ?Point, _: ??Point) anyerror!void {
        const at = wanted orelse return;
        if (try self.app.active_pane.getUntracked() != self.state.index) return;
        const cam = try self.state.camera.getUntracked();
        const size = try self.state.size.getUntracked();
        const zoom = @max(cam.zoom, 1.9);
        const card_open = try self.app.selected.getUntracked() != null;
        const dx: f32 = if (card_open and self.covered_left > 0 and size.w > self.covered_left + 360) self.covered_left / 2 else 0;
        self.flyTo(.{ .x = at.x - dx / zoom, .y = at.y, .zoom = zoom });
    }

    fn wantedJump(self: *MapPane) anyerror!?state.Jump {
        return self.app.jump.get();
    }

    /// A city or typed coordinates, anywhere on the planet.
    fn flyToJump(self: *MapPane, wanted: ?state.Jump, _: ??state.Jump) anyerror!void {
        const to = wanted orelse return;
        if (try self.app.active_pane.getUntracked() != self.state.index) return;
        const world = self.app.map.world;
        const at = world.fromLatLon(.{ .lat = to.lat, .lon = to.lon });
        const zoom = world.zoomOf(to.level);
        // With a card open, arrive beside it when there is room, otherwise below it.
        const size = try self.state.size.getUntracked();
        var dx: f32 = 0;
        var dy: f32 = 0;
        const cover = try self.cardCover();
        if (cover > 0) {
            if (size.w > cover + 360) {
                dx = cover / 2;
            } else if (size.h > 420) dy = size.h / 2 - 120;
        }
        self.flyTo(.{ .x = at.x - dx / zoom, .y = at.y - dy / zoom, .zoom = zoom });
    }

    /// How much of the left of this map a card covers now: Portland's, which is
    /// always over the main map, or the world's, which is over the map it was opened from.
    fn cardCover(self: *MapPane) !f32 {
        if (self.state.index == 0 and try self.app.selected.getUntracked() != null) return self.covered_left;
        if (try self.app.world.card.getUntracked()) |card| if (card.pane == self.state.index) return self.card_cover;
        if (try self.app.tools.card.getUntracked()) |card| if (card.pane == self.state.index) return self.card_cover;
        return 0;
    }

    fn wantedArea(self: *MapPane) anyerror!?state.Area {
        return self.app.show_area.get();
    }

    /// The whole trip: fit it into the part of the map no card covers, with room round the pins.
    fn flyToArea(self: *MapPane, wanted: ?state.Area, _: ??state.Area) anyerror!void {
        const area = wanted orelse return;
        if (try self.app.active_pane.getUntracked() != self.state.index) return;
        const size = try self.state.size.getUntracked();
        const cover = try self.cardCover();
        // Beside the card whenever a usable strip is left there, even a narrow one:
        // a smaller trip in the clear beats a bigger one with a stop under the card.
        const covered: f32 = if (size.w > cover + 200) cover else 0;
        const room_w = @max(100, size.w - covered - 140);
        const room_h = @max(120, size.h - 200);
        const rect = area.rect;
        const zoom = std.math.clamp(@min(room_w / @max(1, rect.width()), room_h / @max(1, rect.height())), self.app.map.world.zoomOf(geo.World.min_level), 3.2);
        self.flyTo(.{ .x = (rect.x0 + rect.x1) / 2 - covered / 2 / zoom, .y = (rect.y0 + rect.y1) / 2, .zoom = zoom });
    }

    // ---- animation ----

    fn start(self: *MapPane, anim: Anim) void {
        self.anim = anim;
        if (self.tick == 0) {
            self.tick_time = 0;
            self.tick = c.gtk_widget_add_tick_callback(self.area, onTick, self, null);
        }
    }

    fn arrivals(self: *MapPane) anyerror!u64 {
        try self.world.arrived.track();
        return self.world.announced;
    }

    fn chosenLook(self: *MapPane) anyerror!prefs.Look {
        return self.app.prefs.look.get();
    }

    fn onChosen(self: *MapPane, _: prefs.Look, _: ?prefs.Look) anyerror!void {
        try self.reportLook();
    }

    /// Says, in this pane's own state, whether the map can show the look chosen
    /// whole right now. Worked out afresh each time, never from a frame: when
    /// the choice changes and when pictures arrive. The app waits on it.
    fn reportLook(self: *MapPane) !void {
        const chosen = try self.app.prefs.look.getUntracked();
        const can: ?prefs.Look = if (self.world.ready(chosen, c.g_get_monotonic_time())) chosen else null;
        if (!std.meta.eql(can, try self.state.look_ready.getUntracked())) try self.state.look_ready.set(can);
    }

    /// Pictures came in, so the disk cache may have grown: whoever shows its size is told.
    /// And a chosen look that was waiting for them may now be ready to show.
    fn onArrival(self: *MapPane, _: u64, _: ?u64) anyerror!void {
        try self.reportLook();
        try self.app.cache_touched.set(try self.app.cache_touched.getUntracked() +% 1);
    }

    fn steeredCount(self: *MapPane) anyerror!u32 {
        return self.state.steered.get();
    }

    fn onSteered(self: *MapPane, _: u32, _: ?u32) anyerror!void {
        self.halt();
    }

    /// Stops whatever is moving the map. A hand on the map always wins.
    fn halt(self: *MapPane) void {
        self.anim = null;
        self.rested();
    }

    /// A movement has ended. The wait until the next one is rest, and is not
    /// counted as a gap between two frames of a moving map.
    fn rested(self: *MapPane) void {
        self.was_moving = false;
    }

    /// Animations are switched off, here or on the desktop.
    fn calm(self: *MapPane) bool {
        return self.app.prefs.calm.getUntracked() catch false;
    }

    /// Goes to `wanted` by rising, travelling and coming down, the short way
    /// round the planet. With animations off it simply goes.
    pub fn flyTo(self: *MapPane, wanted: Camera) void {
        const from = self.state.camera.getUntracked() catch return;
        const size = self.state.size.getUntracked() catch return;
        var to = self.state.limit(wanted) catch return;
        to.x = self.app.map.world.nearest(from.x, to.x);
        if (self.calm()) {
            // A short hop over ground already on show can cut at once.
            if (self.world.whole(to, size, self.displayScale())) {
                self.halt();
                return ui.report(self.state.moveTo(to));
            }
            return self.start(.{ .wait = .{ .to = to, .left = calm_wait } });
        }
        self.start(.{ .fly = .{ .flight = .plan(from, to, size) } });
    }

    /// Where the map will be once the running animation ends.
    fn heading(self: *MapPane) Camera {
        const cam = self.state.camera.getUntracked() catch Camera{};
        return switch (self.anim orelse return cam) {
            .fly => |f| f.flight.to,
            .wait => |w| w.to,
            else => cam,
        };
    }

    fn onTick(_: [*c]c.GtkWidget, clock: ?*c.GdkFrameClock, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self = of(data);
        const now = c.gdk_frame_clock_get_frame_time(clock);
        const dt: f32 = if (self.tick_time == 0) 1.0 / 60.0 else std.math.clamp(@as(f32, @floatFromInt(now - self.tick_time)) / 1e6, 0.001, 0.05);
        self.tick_time = now;
        const done = self.step(dt) catch |err| blk: {
            std.log.err("maps: {t}", .{err});
            break :blk true;
        };
        if (!done) return 1;
        self.anim = null;
        self.rested();
        self.tick = 0;
        return 0;
    }

    /// Advances the running animation by writing the camera signal. True when it has settled.
    fn step(self: *MapPane, dt: f32) !bool {
        const anim = self.anim orelse return true;
        const cam = try self.state.camera.getUntracked();
        const size = try self.state.size.getUntracked();
        switch (anim) {
            .zoom => |z| {
                const gap = @log(z.zoom) - @log(cam.zoom);
                const settled = @abs(gap) < 0.003;
                const next = if (settled) z.zoom else @exp(@log(cam.zoom) + gap * (1 - @exp(-dt * 16)));
                try self.state.moveTo(cam.zoomedAbout(size, z.anchor, next));
                // Also settled when the map's limits stopped the zoom short of its target.
                return settled or (try self.state.camera.getUntracked()).zoom == cam.zoom;
            },
            .fly => |f| {
                const t = @min(1, f.t + dt / f.flight.seconds());
                try self.state.moveTo(f.flight.at(t));
                self.anim = .{ .fly = .{ .flight = f.flight, .t = t } };
                return t >= 1;
            },
            .wait => |w| {
                const left = w.left - dt;
                if (left <= 0 or self.world.whole(w.to, size, self.displayScale())) {
                    try self.state.moveTo(w.to);
                    return true;
                }
                self.anim = .{ .wait = .{ .to = w.to, .left = left } };
                // Each frame orders what is still missing over there.
                c.gtk_widget_queue_draw(self.area);
                return false;
            },
            .fling => |v| {
                // Coasts on, losing speed evenly, the way a thrown thing slides to rest.
                const decay = @exp(-dt * fling_drag);
                const next: Point = .{ .x = v.x * decay, .y = v.y * decay };
                try self.state.moveTo(cam.panned(v.x * dt, v.y * dt));
                self.anim = .{ .fling = next };
                return std.math.hypot(next.x, next.y) < 12 or std.meta.eql(cam, try self.state.camera.getUntracked());
            },
        }
    }

    /// How fast a coasting map loses speed, per second. A flick travels its
    /// speed divided by this: 1500 px/s carries about 430 px.
    const fling_drag = 3.5;
    /// The longest a cut waits for its destination's pictures, in seconds.
    const calm_wait = 1.5;

    fn fling(self: *MapPane, v: Point) void {
        if (self.calm()) return;
        self.start(.{ .fling = v });
    }

    fn zoomBy(self: *MapPane, factor: f32, anchor: Point) void {
        const world = self.app.map.world;
        const from = switch (self.anim orelse Anim{ .fling = .{} }) {
            .zoom => |z| z.zoom,
            else => (self.state.camera.getUntracked() catch return).zoom,
        };
        const to = std.math.clamp(from * factor, world.zoomOf(geo.World.min_level), world.zoomOf(geo.World.max_level));
        if (self.calm()) {
            self.halt();
            return self.zoomNow(to, anchor);
        }
        self.start(.{ .zoom = .{ .anchor = anchor, .zoom = to } });
    }

    /// Zooms at once, with the ground under `anchor` staying put.
    fn zoomNow(self: *MapPane, zoom: f32, anchor: Point) void {
        const cam = self.state.camera.getUntracked() catch return;
        const size = self.state.size.getUntracked() catch return;
        ui.report(self.state.moveTo(cam.zoomedAbout(size, anchor, zoom)));
    }

    fn centre(self: *MapPane) Point {
        const size = self.state.size.getUntracked() catch geo.Size{};
        return .{ .x = size.w / 2, .y = size.h / 2 };
    }

    // ---- GTK handlers: write inputs, nothing else ----

    /// Builds one frame: the world's ground and names as GPU textures, then what
    /// the app itself adds around Portland (pins, routes, the trail) on top.
    fn onSnapshot(ctx: *anyopaque, snapshot: *c.GtkSnapshot, _: f32, _: f32) void {
        const self: *MapPane = @ptrCast(@alignCast(ctx));
        const began = c.g_get_monotonic_time();
        defer self.clocked(began);
        const view = self.scene() catch return;
        if (view.size.w < 1 or view.size.h < 1) return;
        const sharp = self.displayScale();
        const chosen = self.app.prefs.look.getUntracked() catch prefs.Look{};
        const shown = self.app.look_shown.getUntracked() catch chosen;
        // Where the map will be when the running animation ends: pictures are ordered for there.
        const ahead: ?Camera = if (self.anim) |anim| switch (anim) {
            .zoom => |z| self.state.limit(view.cam.zoomedAbout(view.size, z.anchor, z.zoom)) catch null,
            .fly => |f| f.flight.to,
            .wait => |w| w.to,
            .fling => null,
        } else null;
        const moving = self.anim != null or (self.state.dragging.getUntracked() catch false);

        // Whole device pixels from here: a picture's edge on a half pixel shows as a hairline.
        c.gtk_snapshot_save(snapshot);
        const inv: f32 = @floatCast(1 / sharp);
        c.gtk_snapshot_scale(snapshot, inv, inv);
        const corner = self.cornerOnSurface();
        const nudge: c.graphene_point_t = .{
            .x = @floatCast(@round(corner[0] * sharp) - corner[0] * sharp),
            .y = @floatCast(@round(corner[1] * sharp) - corner[1] * sharp),
        };
        c.gtk_snapshot_translate(snapshot, &nudge);
        self.world.paintAs(snapshot, view.cam, view.size, sharp, shown, chosen, ahead);
        // The trip's line lies on the ground and under the names, so a street or a station on the way stays readable.
        c.gtk_snapshot_restore(snapshot);
        self.marks.paintTrip(snapshot, .{ .cam = view.cam, .size = view.size }, shown.dark);
        c.gtk_snapshot_save(snapshot);
        c.gtk_snapshot_scale(snapshot, inv, inv);
        c.gtk_snapshot_translate(snapshot, &nudge);
        // Where the app's own pins stand, it names the ground too, so pins and
        // street names share one claim on room; the world's names stop at its edge.
        const own_places: ?geo.Rect = if (self.ownNames(view.cam)) self.app.map.bounds else null;
        // Names and pins go with the look the ground is in this frame, which trails the chosen one by a moment.
        // Where the world names Portland's ground itself, pins and names share the room: a name keeps off a pin.
        var claims: [64]worldview.Claim = undefined;
        var claimed: usize = 0;
        if (own_places == null and state.Pane.pinsVisible(self.app.map.world, view.cam)) {
            const layout: pins.Layout = .compute(view);
            for (layout.kind, 0..) |kind, i| {
                const held: struct { dy: f32, half: f32 } = switch (kind) {
                    .badge => .{ .dy = 0, .half = pins.badge_radius + 3 },
                    .balloon => .{ .dy = -pins.balloon_lift, .half = pins.balloon_radius + 4 },
                    else => continue,
                };
                if (claimed == claims.len) break;
                const at = self.app.map.world.unit(.{ .x = self.app.map.places[i].at.x, .y = self.app.map.places[i].at.y });
                claims[claimed] = .{ .u = at.x, .v = at.y, .dy = held.dy, .half = held.half };
                claimed += 1;
            }
        }
        // The marks for places of the world and the user's pins hold their room too: no map name sits under one.
        claimed = self.claimMarks(&claims, claimed);
        if (self.world.paintNames(snapshot, view.cam, view.size, sharp, self.world.shownLook(), moving, own_places, claims[0..claimed])) c.gtk_widget_queue_draw(self.area);
        c.gtk_snapshot_restore(snapshot);

        // The user's own marks and their names are given room first, off Portland's pins;
        // then Portland's pin names keep off them.
        var badges: [64]geo.Rect = undefined;
        var badged: usize = 0;
        if (state.Pane.pinsVisible(self.app.map.world, view.cam)) {
            const layout: pins.Layout = .compute(view);
            for (layout.kind, 0..) |kind, i| {
                const at = layout.at[i];
                const box: geo.Rect = switch (kind) {
                    .badge => .{ .x0 = at.x - pins.badge_radius, .y0 = at.y - pins.badge_radius, .x1 = at.x + pins.badge_radius, .y1 = at.y + pins.badge_radius },
                    .balloon => .{ .x0 = at.x - pins.balloon_radius, .y0 = at.y - pins.balloon_lift - pins.balloon_radius, .x1 = at.x + pins.balloon_radius, .y1 = at.y },
                    else => continue,
                };
                if (badged == badges.len) break;
                badges[badged] = box;
                badged += 1;
            }
        }
        const mine: marks_mod.View = .{ .cam = view.cam, .size = view.size };
        const marked_room = self.marks.plan(mine, badges[0..badged], self.app.prefs.units.getUntracked() catch .km);
        self.snapshotPortland(snapshot, view, sharp, marked_room);
        self.snapshotWorldPins(snapshot, view);
        self.marks.paint(snapshot, mine, shown.dark);
        self.marks.paintStops(snapshot, mine);
        self.snapshotAreas(snapshot, view, shown.dark);
        const marked = (self.app.show_compare.getUntracked() catch false) and (self.app.active_pane.getUntracked() catch 0) == self.state.index;
        if (marked) {
            const rgb = render.activeFrameColor(self.state.index);
            const rgba: c.GdkRGBA = .{ .red = @floatCast(rgb[0]), .green = @floatCast(rgb[1]), .blue = @floatCast(rgb[2]), .alpha = 0.9 };
            const w = view.size.w;
            const h = view.size.h;
            for ([_][4]f32{ .{ 0, 0, w, 3 }, .{ 0, h - 3, w, 3 }, .{ 0, 3, 3, h - 6 }, .{ w - 3, 3, 3, h - 6 } }) |r| {
                const edge: c.graphene_rect_t = .{ .origin = .{ .x = r[0], .y = r[1] }, .size = .{ .width = r[2], .height = r[3] } };
                c.gtk_snapshot_append_color(snapshot, &rgba, &edge);
            }
        }
    }

    fn claimMarks(self: *MapPane, claims: *[64]worldview.Claim, taken: usize) usize {
        var n = taken;
        const world = self.app.map.world;
        const marks = self.app.world.pins.getUntracked() catch return n;
        for (marks.list()) |pin| {
            if (n == claims.len) return n;
            const at = world.unit(.{ .x = pin.x, .y = pin.y });
            claims[n] = .{ .u = at.x, .v = at.y, .dy = 0, .half = pinRadius(pin.kind) + 3 };
            n += 1;
        }
        var guard = self.app.tools.pins.readUntracked() catch return n;
        defer guard.deinit();
        for (guard.value.list.slice()) |pin| {
            if (n == claims.len) return n;
            const at = world.unit(world.fromLatLon(.{ .lat = pin.lat, .lon = pin.lon }));
            claims[n] = .{ .u = at.x, .v = at.y, .dy = -marks_mod.stem, .half = marks_mod.head_radius + 4 };
            n += 1;
        }
        // The numbered visits of a trip beyond the bundled map.
        const seq = self.app.trips.sequence.getUntracked() catch return n;
        if (seq.far) for (seq.at[0..seq.len]) |maybe| {
            const here = maybe orelse continue;
            if (n == claims.len) return n;
            const at = world.unit(world.fromLatLon(.{ .lat = here.lat, .lon = here.lon }));
            claims[n] = .{ .u = at.x, .v = at.y, .dy = 0, .half = 14 };
            n += 1;
        };
        return n;
    }

    const pin_red: c.GdkRGBA = .{ .red = 0.90, .green = 0.26, .blue = 0.27, .alpha = 1 };
    const pin_gold: c.GdkRGBA = .{ .red = 0.96, .green = 0.62, .blue = 0.04, .alpha = 1 };
    const pin_white: c.GdkRGBA = .{ .red = 1, .green = 1, .blue = 1, .alpha = 1 };
    const pin_shade: c.GdkRGBA = .{ .red = 0, .green = 0, .blue = 0, .alpha = 0.35 };

    fn pinRadius(kind: @import("../places/world.zig").Pin.Kind) f32 {
        return switch (kind) {
            .result => 7,
            .saved, .guide => 9,
            .home, .work => 10,
            .open => 11,
        };
    }

    const pin_blue: c.GdkRGBA = .{ .red = 0.11, .green = 0.45, .blue = 0.91, .alpha = 1 };

    /// Where a world pin stands in this view: the copy of the planet nearest the middle.
    fn pinOnScreen(self: *MapPane, view: pins.View, pin: @import("../places/world.zig").Pin) Point {
        const x = self.app.map.world.nearest(view.cam.x, pin.x);
        return view.cam.spotToScreen(view.size, .{ .x = x, .y = pin.y });
    }

    /// Search results, saved world places and the open card's place: discs
    /// drawn by the GPU, so they cost the same anywhere on the planet. A
    /// result is a red dot, a saved place a gold one with a star, and the
    /// open place is the large one with a white centre.
    fn snapshotWorldPins(self: *MapPane, snapshot: *c.GtkSnapshot, view: pins.View) void {
        const marks = self.app.world.pins.getUntracked() catch return;
        for (marks.list()) |pin| {
            const at = self.pinOnScreen(view, pin);
            const r = pinRadius(pin.kind);
            if (at.x < -r or at.y < -r or at.x > view.size.w + r or at.y > view.size.h + r) continue;
            const ring: f32 = if (pin.kind == .open) 3 else 2;
            const box: c.graphene_rect_t = .{ .origin = .{ .x = at.x - r, .y = at.y - r }, .size = .{ .width = 2 * r, .height = 2 * r } };
            var disc: c.GskRoundedRect = undefined;
            // Home, Work and a guide's place stand as rounded squares, so they
            // are told from results and stars by shape and not by colour alone.
            const corner: f32 = switch (pin.kind) {
                .home, .work, .guide => 4,
                else => r,
            };
            _ = c.gsk_rounded_rect_init_from_rect(&disc, &box, corner);
            c.gtk_snapshot_append_outset_shadow(snapshot, &disc, &pin_shade, 0, 1, 0.5, 3);
            c.gtk_snapshot_push_rounded_clip(snapshot, &disc);
            c.gtk_snapshot_append_color(snapshot, switch (pin.kind) {
                .saved => &pin_gold,
                .home, .work => &pin_blue,
                .guide => &guides_ui.tints[pin.tint % guides_ui.tints.len],
                .result, .open => &pin_red,
            }, &box);
            c.gtk_snapshot_pop(snapshot);
            c.gtk_snapshot_append_border(snapshot, &disc, &[4]f32{ ring, ring, ring, ring }, &[4]c.GdkRGBA{ pin_white, pin_white, pin_white, pin_white });
            switch (pin.kind) {
                .result => {},
                .home, .work => {
                    const cr = c.gtk_snapshot_append_cairo(snapshot, &box) orelse continue;
                    defer c.cairo_destroy(cr);
                    c.cairo_set_source_rgba(cr, 1, 1, 1, 1);
                    guides_ui.drawSpot(cr, if (pin.kind == .home) .home else .work, at.x, at.y, 0.72);
                },
                .guide => {
                    // Its guide's own symbol, in white on its guide's colour.
                    const which = pin.symbol % self.badges.len;
                    const layout = self.badges[which] orelse made: {
                        const fresh = c.gtk_widget_create_pango_layout(self.area, null) orelse continue;
                        var markup: [96]u8 = undefined;
                        const text = std.fmt.bufPrintSentinel(&markup, "<span size=\"8500\" weight=\"bold\">{s}</span>", .{guides_mod.symbols[which]}, 0) catch continue;
                        c.pango_layout_set_markup(fresh, text.ptr, -1);
                        self.badges[which] = fresh;
                        break :made fresh;
                    };
                    var w: c_int = 0;
                    var h: c_int = 0;
                    c.pango_layout_get_pixel_size(layout, &w, &h);
                    c.gtk_snapshot_save(snapshot);
                    c.gtk_snapshot_translate(snapshot, &c.graphene_point_t{ .x = at.x - @as(f32, @floatFromInt(w)) / 2, .y = at.y - @as(f32, @floatFromInt(h)) / 2 });
                    c.gtk_snapshot_append_layout(snapshot, layout, &pin_white);
                    c.gtk_snapshot_restore(snapshot);
                },
                .open => {
                    const inner: c.graphene_rect_t = .{ .origin = .{ .x = at.x - 3.5, .y = at.y - 3.5 }, .size = .{ .width = 7, .height = 7 } };
                    var dot: c.GskRoundedRect = undefined;
                    _ = c.gsk_rounded_rect_init_from_rect(&dot, &inner, 3.5);
                    c.gtk_snapshot_push_rounded_clip(snapshot, &dot);
                    c.gtk_snapshot_append_color(snapshot, &pin_white, &inner);
                    c.gtk_snapshot_pop(snapshot);
                },
                .saved => {
                    const layout = self.star orelse made: {
                        const fresh = c.gtk_widget_create_pango_layout(self.area, null) orelse continue;
                        c.pango_layout_set_markup(fresh, "<span size=\"8500\" weight=\"bold\">\u{2605}</span>", -1);
                        self.star = fresh;
                        break :made fresh;
                    };
                    var w: c_int = 0;
                    var h: c_int = 0;
                    c.pango_layout_get_pixel_size(layout, &w, &h);
                    c.gtk_snapshot_save(snapshot);
                    c.gtk_snapshot_translate(snapshot, &c.graphene_point_t{ .x = at.x - @as(f32, @floatFromInt(w)) / 2, .y = at.y - @as(f32, @floatFromInt(h)) / 2 });
                    c.gtk_snapshot_append_layout(snapshot, layout, &pin_white);
                    c.gtk_snapshot_restore(snapshot);
                },
            }
        }
    }

    /// The world pin under a point of the window, the topmost first.
    fn worldPinAt(self: *MapPane, view: pins.View, at: Point) ?@import("../places/world.zig").Pin {
        const marks = self.app.world.pins.getUntracked() catch return null;
        var i: usize = marks.len;
        while (i != 0) {
            i -= 1;
            const pin = marks.items[i];
            const on = self.pinOnScreen(view, pin);
            if (std.math.hypot(on.x - at.x, on.y - at.y) <= pinRadius(pin.kind) + 5) return pin;
        }
        return null;
    }

    /// Close enough in for Portland's pins to stand as badges, or with the bundled
    /// map as the ground on show: there the app names its own ground.
    fn ownNames(self: *MapPane, cam: Camera) bool {
        return cam.zoom >= 0.75 or self.world.bundled_shown;
    }

    /// The part of the window where Portland's own data shows, if any of it does.
    fn portlandOnScreen(self: *MapPane, view: pins.View) ?geo.Rect {
        if (!state.Pane.pinsVisible(self.app.map.world, view.cam)) return null;
        const b = self.app.map.bounds;
        const a = view.cam.toScreen(view.size, .{ .x = b.x0, .y = b.y0 });
        const z = view.cam.toScreen(view.size, .{ .x = b.x1, .y = b.y1 });
        // Room for a pin's name that hangs past the edge of the mapped area.
        const r: geo.Rect = .{ .x0 = @max(0, a.x - 160), .y0 = @max(0, a.y - 60), .x1 = @min(view.size.w, z.x + 160), .y1 = @min(view.size.h, z.y + 60) };
        return if (r.x1 > r.x0 and r.y1 > r.y0) r else null;
    }

    /// Pins, saved places, the trip's route and the trail, drawn with Cairo over
    /// the part of the window Portland takes up. Elsewhere on the planet this
    /// costs nothing. The ground under them is the world layer's, which draws
    /// it from the bundled map when the world's cannot be fetched.
    fn snapshotPortland(self: *MapPane, snapshot: *c.GtkSnapshot, view: pins.View, scale: f64, marked_room: []const geo.Rect) void {
        const on = self.portlandOnScreen(view) orelse return;
        const bounds: c.graphene_rect_t = .{ .origin = .{ .x = on.x0, .y = on.y0 }, .size = .{ .width = on.width(), .height = on.height() } };
        const cr = c.gtk_snapshot_append_cairo(snapshot, &bounds) orelse return;
        defer c.cairo_destroy(cr);
        c.cairo_rectangle(cr, on.x0, on.y0, on.width(), on.height());
        c.cairo_clip(cr);
        self.draws += 1;
        const trips = &self.app.trips;
        var legs = trips.legs.getUntracked() catch return;
        var seq = trips.sequence.getUntracked() catch return;
        // A trip that leaves this map is drawn whole with the world's marks, not in two halves.
        if (seq.far) {
            seq = .{};
            legs = .{};
        }
        // The plan owns the route lines. It is borrowed for the length of this draw only.
        var plan_guard = trips.plan.read() catch return;
        defer plan_guard.deinit();
        const plan: ?*const route.Plan = if (plan_guard.value.*) |*outcome| switch (outcome.*) {
            .ok => |*found| found,
            .err => null,
        } else null;
        // The world's names already on this ground: a pin's name is not printed over them.
        var name_room: [256 + 220]geo.Rect = undefined;
        const base_names = self.ownNames(view.cam);
        const world_names: usize = if (base_names) 0 else self.world.nameBoxes(view.cam, view.size, scale, on, name_room[0..256]).len;
        @memcpy(name_room[world_names..][0..marked_room.len], marked_room);
        const names_here: []const geo.Rect = name_room[0 .. world_names + marked_room.len];
        render.drawMap(cr, self.fonts, view, .{
            .seq = &seq,
            .legs = &legs,
            .line = if (plan) |found| found.choice(legs.alternate).line else &.{},
            .other = if (plan) |found| if (found.alternate != null) .{
                .legs = &found.choice(!legs.alternate).legs,
                .line = found.choice(!legs.alternate).line,
            } else null else null,
            .trail = self.app.trail.points.items,
            .street = self.app.marked_street.getUntracked() catch null,
            .inspected = trips.inspected.getUntracked() catch null,
        }, true, .{ .sprites = if (self.use_sprites) &self.sprites else null, .scale = scale, .base_names = base_names, .dark = self.world.shownLook().dark, .claimed = names_here });
    }

    /// Where this view's corner sits on the window's surface, in window units.
    fn cornerOnSurface(self: *MapPane) [2]f64 {
        const native = c.gtk_widget_get_native(self.area) orelse return .{ 0, 0 };
        const origin: c.graphene_point_t = .{ .x = 0, .y = 0 };
        var at: c.graphene_point_t = undefined;
        if (c.gtk_widget_compute_point(self.area, @ptrCast(@alignCast(native)), &origin, &at) == 0) return .{ 0, 0 };
        var tx: f64 = 0;
        var ty: f64 = 0;
        c.gtk_native_get_surface_transform(native, &tx, &ty);
        return .{ at.x + tx, at.y + ty };
    }

    /// Notes how long this frame took to build, and how long since the last one while the map moves.
    fn clocked(self: *MapPane, began: i64) void {
        const now = c.g_get_monotonic_time();
        self.frame_micros[self.clocked_frames % stat_samples] = @intCast(@min(now - began, std.math.maxInt(u32)));
        self.clocked_frames += 1;
        self.draw_micros += now - began;
        // A gap counts when the map was moving at both of its ends, however long
        // it was: a freeze is exactly what this is here to show.
        const moving = self.anim != null or (self.state.dragging.getUntracked() catch false);
        if (self.last_frame != 0 and moving and self.was_moving) {
            const gap = began - self.last_frame;
            self.gap_micros[self.gaps % stat_samples] = @intCast(@min(gap, std.math.maxInt(u32)));
            self.gaps += 1;
            if (gap >= 100_000) self.stalls += 1;
        }
        self.was_moving = moving;
        self.last_frame = began;
    }

    /// The typical, 99th-percentile and worst of the samples kept, in milliseconds.
    pub fn spread(samples: []u32) [3]f64 {
        if (samples.len == 0) return .{ 0, 0, 0 };
        std.mem.sort(u32, samples, {}, std.sort.asc(u32));
        const ms = struct {
            fn of(v: u32) f64 {
                return @as(f64, @floatFromInt(v)) / 1000;
            }
        }.of;
        return .{ ms(samples[samples.len / 2]), ms(samples[samples.len * 99 / 100]), ms(samples[samples.len - 1]) };
    }

    /// One line on how the frames went, for `ZKIT_MAPS_STATS`.
    pub fn printStats(self: *MapPane, name: []const u8) void {
        const frames: usize = @min(self.clocked_frames, stat_samples);
        if (frames == 0) return;
        const took = spread(self.frame_micros[0..frames]);
        const gap = spread(self.gap_micros[0..@min(self.gaps, stat_samples)]);
        std.debug.print("{s}: {d} frames; building one took {d:.2} ms typically, {d:.2} at the 99th percentile, {d:.2} at worst; while moving, frames came {d:.1} ms apart typically, {d:.1} at the 99th percentile, {d:.1} at worst, {d} of 100 ms or more; {d} world pictures drawn by workers ({d} MiB held), {d} orders called back ({d} of them answered after being replaced), {d} frames showed a stand-in somewhere, {d} name textures ({d} KiB)\n", .{
            name,                                self.world.frames,   took[0],            took[1],                took[2],
            gap[0],                              gap[1],              gap[2],             self.stalls,            self.world.rendered,
            self.world.held >> 20,               self.world.canceled, self.world.retired, self.world.soft_frames, self.world.names.made,
            self.world.names.sprite_bytes >> 10,
        });
    }

    /// Device pixels per window unit, so cached tiles are as sharp as direct drawing.
    fn displayScale(self: *MapPane) f64 {
        const native = c.gtk_widget_get_native(self.area) orelse return 1;
        const surface = c.gtk_native_get_surface(native) orelse return 1;
        return c.gdk_surface_get_scale(surface);
    }

    fn onDrawScale(_: [*c]c.GtkDrawingArea, cr: ?*c.cairo_t, _: c_int, h: c_int, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const cam = self.state.camera.getUntracked() catch return;
        const units = self.app.prefs.units.getUntracked() catch return;
        render.drawScaleBar(cr.?, self.scaleNow(cam, units).pixels, @floatFromInt(h));
    }

    fn onResized(ctx: *anyopaque, w: f32, h: f32) void {
        const self: *MapPane = @ptrCast(@alignCast(ctx));
        // In a narrow view the scale sits above the credit line, not under it.
        if (w < 560) c.gtk_widget_add_css_class(self.corner, "narrow") else c.gtk_widget_remove_css_class(self.corner, "narrow");
        if (w < 330) c.gtk_widget_add_css_class(self.corner, "slim") else c.gtk_widget_remove_css_class(self.corner, "slim");
        ui.report(self.state.resize(.{ .w = w, .h = h }));
    }

    fn onDragBegin(_: ?*c.GtkGestureDrag, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        self.halt();
        self.drag_from = self.state.camera.getUntracked() catch return;
        self.drag_last = .{ .x = @floatCast(x), .y = @floatCast(y) };
        self.drag_velocity = .{};
        self.drag_time = c.g_get_monotonic_time();
        _ = c.gtk_widget_grab_focus(self.area);
        ui.report(self.app.activate(self.state.index));
        // A press on a measured point, or on the pin whose card is open, takes hold of that and not the map.
        self.held = .map;
        self.grip = .{ .x = 0, .y = 0 };
        if (self.toolsView()) |view| if (self.marks.hit(view, .{ .x = @floatCast(x), .y = @floatCast(y) })) |hit| {
            switch (hit) {
                .point => |index| self.held = .{ .point = index },
                .dropped => |id| if (self.app.tools.card.getUntracked() catch null) |card| {
                    if (card.id == id) self.held = .{ .pin = id };
                },
            }
            if (self.held != .map) if (self.marks.standing(view, hit)) |foot| {
                self.grip = .{ .x = foot.x - @as(f32, @floatCast(x)), .y = foot.y - @as(f32, @floatCast(y)) };
            };
        };
        ui.report(self.state.dragging.set(true));
    }

    fn toolsView(self: *MapPane) ?marks_mod.View {
        return .{ .cam = self.state.camera.getUntracked() catch return null, .size = self.state.size.getUntracked() catch return null };
    }

    /// Opens the menu for a point of this view, on whatever is there.
    fn openMenuAt(self: *MapPane, at: Point) void {
        const view = self.scene() catch return;
        const mine: marks_mod.View = .{ .cam = view.cam, .size = view.size };
        const where = self.marks.latLon(mine, at);
        var target: tools_mod.Target = .ground;
        if (self.marks.hit(mine, at)) |hit| switch (hit) {
            .point => |index| target = .{ .point = index },
            .dropped => |id| target = .{ .dropped = id },
        } else if (self.worldPinAt(view, at)) |pin| {
            if (self.app.world.pinPlace(pin)) |place| target = .{ .place = place };
        } else if (state.Pane.pinsVisible(self.app.map.world, view.cam)) {
            if (pins.Layout.compute(view).hit(at)) |place| target = .{ .portland = place };
        }
        _ = c.gtk_widget_grab_focus(self.area);
        ui.report(self.app.tools.openMenu(self.state.index, where, at.x, at.y, target));
    }

    /// The Menu key and Shift+F10: at the pointer when it is over this map, else at the middle.
    pub fn openMenuByKey(self: *MapPane) void {
        const size = self.state.size.getUntracked() catch return;
        const pointer = self.state.pointer.getUntracked() catch null;
        self.openMenuAt(pointer orelse .{ .x = size.w / 2, .y = size.h / 2 });
    }

    fn onOtherPressed(_: ?*c.GtkGestureClick, _: c_int, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        self.halt();
        self.openMenuAt(.{ .x = @floatCast(x), .y = @floatCast(y) });
    }

    fn onDragUpdate(gesture: ?*c.GtkGestureDrag, dx: f64, dy: f64, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const from = self.drag_from;
        const off: Point = .{ .x = @floatCast(dx), .y = @floatCast(dy) };
        if (self.held != .map) {
            var x: f64 = 0;
            var y: f64 = 0;
            _ = c.gtk_gesture_drag_get_start_point(gesture, &x, &y);
            const view = self.toolsView() orelse return;
            const to = self.marks.latLon(view, .{ .x = @as(f32, @floatCast(x + dx)) + self.grip.x, .y = @as(f32, @floatCast(y + dy)) + self.grip.y });
            switch (self.held) {
                .point => |index| ui.report(self.app.tools.movePoint(index, to)),
                // The pin follows the hand; it is put down, and its address asked for, when let go.
                .pin => |id| if (std.math.hypot(dx, dy) >= 4) {
                    self.marks.carried = .{ .id = id, .at = to };
                    c.gtk_widget_queue_draw(self.area);
                },
                .map => {},
            }
            return;
        }
        const now = c.g_get_monotonic_time();
        const dt = @as(f32, @floatFromInt(now - self.drag_time)) / 1e6;
        if (dt > 0.004) {
            const blend: f32 = 0.6;
            self.drag_velocity = .{
                .x = self.drag_velocity.x * (1 - blend) + (off.x - self.drag_last.x) / dt * blend,
                .y = self.drag_velocity.y * (1 - blend) + (off.y - self.drag_last.y) / dt * blend,
            };
            self.drag_last = off;
            self.drag_time = now;
        }
        ui.report(self.state.moveTo(from.panned(off.x, off.y)));
    }

    /// Which route (false the first, true the alternate) is the one not on show and
    /// passes within `reach` map metres of `at`. Null when there is none.
    fn otherRouteAt(self: *MapPane, at: Point, reach: f32) ?bool {
        const trips = &self.app.trips;
        const legs = trips.legs.getUntracked() catch return null;
        if (!legs.has_alternate or legs.stale) return null;
        var guard = trips.plan.read() catch return null;
        defer guard.deinit();
        const outcome = guard.value.* orelse return null;
        const plan = switch (outcome) {
            .ok => |*found| found,
            .err => return null,
        };
        // Where the two share a street the click is on both: that is not a choice.
        if (route.distanceToLine(plan.choice(legs.alternate).line, at) <= reach) return null;
        if (route.distanceToLine(plan.choice(!legs.alternate).line, at) > reach) return null;
        return !legs.alternate;
    }

    fn onDragEnd(gesture: ?*c.GtkGestureDrag, dx: f64, dy: f64, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        ui.report(self.state.dragging.set(false));
        self.rested();
        const held = self.held;
        self.held = .map;
        if (self.marks.carried) |carried| {
            // The pin was dragged: it is put down where the hand let go.
            self.marks.carried = null;
            return ui.report(self.app.tools.move(carried.id, carried.at));
        }
        if (held == .point and std.math.hypot(dx, dy) >= 4) return;
        if (std.math.hypot(dx, dy) < 4) {
            // A press and release in place is a click: pick the place under it, or clear the selection.
            var x: f64 = 0;
            var y: f64 = 0;
            _ = c.gtk_gesture_drag_get_start_point(gesture, &x, &y);
            const view = self.scene() catch return;
            const tools = &self.app.tools;
            const mine: marks_mod.View = .{ .cam = view.cam, .size = view.size };
            const spot: Point = .{ .x = @floatCast(x + dx), .y = @floatCast(y + dy) };
            const own = self.marks.hit(mine, spot);
            // Measuring has the clicks: each one is a point, and no card opens.
            if ((tools.measure.getUntracked() catch tools_mod.Measure{}).on) {
                if (own == null or own.? != .point) ui.report(tools.addPoint(self.marks.latLon(mine, spot)));
                return;
            }
            // "Move" was chosen on a pin's card: this click is where it goes.
            if (tools.card.getUntracked() catch null) |card| if (card.moving) {
                return ui.report(tools.move(card.id, self.marks.latLon(mine, spot)));
            };
            if (own) |hit| switch (hit) {
                .dropped => |id| return ui.report(tools.openPin(id)),
                .point => {},
            };
            // A world place's mark is on top of everything else on the map.
            if (self.worldPinAt(view, .{ .x = @floatCast(x + dx), .y = @floatCast(y + dy) })) |pin| {
                return ui.report(self.app.world.openPin(pin));
            }
            const hit = if (state.Pane.pinsVisible(self.app.map.world, view.cam)) pins.Layout.compute(view).hit(.{ .x = @floatCast(x + dx), .y = @floatCast(y + dy) }) else null;
            const place = hit orelse {
                // A click on the line of the other route switches to it.
                if (self.marks.otherWayAt(.{ .cam = view.cam, .size = view.size }, .{ .x = @floatCast(x + dx), .y = @floatCast(y + dy) })) |alternate| {
                    return ui.report(self.app.trips.chooseAlternate(alternate));
                }
                if (self.otherRouteAt(view.cam.toWorld(view.size, .{ .x = @floatCast(x + dx), .y = @floatCast(y + dy) }), 9 / view.cam.zoom)) |alternate| {
                    return ui.report(self.app.trips.chooseAlternate(alternate));
                }
                // A name of the world's on the map is the place it names.
                if (self.world.nameAt(view.cam, view.size, self.displayScale(), spot)) |named| {
                    const where = self.app.map.world.latLon(self.app.map.world.fromUnit(.{ .x = named.u, .y = named.v }));
                    var place: @import("../places/world.zig").Place = .{ .lat = where.lat, .lon = where.lon, .level = @floatCast(self.app.map.world.level(view.cam.zoom)) };
                    place.name.set(named.text());
                    place.kind.set(named.word());
                    // Brought out from under the card it is about to open, when it would be there.
                    const hidden = spot.x < self.card_cover + 40 and spot.y < card_reach;
                    return ui.report(self.app.world.openNamed(place, hidden));
                }
                ui.report(self.app.world.close());
                ui.report(tools.closeCard());
                return ui.report(self.app.select(null));
            };
            // A pin whose card would open on top of it is brought out from under the card.
            const at = view.cam.toScreen(view.size, self.app.map.places[place].at);
            const hidden = self.covered_left > 0 and at.x < self.covered_left + 40 and at.y < card_reach;
            ui.report(if (hidden) self.app.showOnMap(place) else self.app.select(place));
            return;
        }
        const idle = @as(f32, @floatFromInt(c.g_get_monotonic_time() - self.drag_time)) / 1e6;
        const v = self.drag_velocity;
        if (idle < 0.08 and std.math.hypot(v.x, v.y) > 200) self.fling(v);
    }

    fn onPressed(_: ?*c.GtkGestureClick, n_press: c_int, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
        if (n_press == 2) of(data).zoomBy(2, .{ .x = @floatCast(x), .y = @floatCast(y) });
    }

    fn onScrollBegin(_: ?*c.GtkEventControllerScroll, data: ?*anyopaque) callconv(.c) void {
        // Fingers on the trackpad stop a coasting or flying map, like a hand on it.
        of(data).halt();
    }

    fn onScroll(controller: ?*c.GtkEventControllerScroll, dx: f64, dy: f64, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self = of(data);
        ui.report(self.app.activate(self.state.index));
        const anchor = (self.state.pointer.getUntracked() catch null) orelse self.centre();
        const mods = c.gtk_event_controller_get_current_event_state(@ptrCast(controller));
        const ctrl = mods & c.GDK_CONTROL_MASK != 0;
        const cam = self.state.camera.getUntracked() catch return 1;
        if (c.gtk_event_controller_scroll_get_unit(controller) == c.GDK_SCROLL_UNIT_SURFACE) {
            // Two fingers on a trackpad: the map goes with them, pixel for pixel.
            self.halt();
            if (ctrl) {
                self.zoomNow(cam.zoom * @exp(@as(f32, @floatCast(-dy)) * 0.01), anchor);
            } else {
                self.slide_time = c.g_get_monotonic_time();
                ui.report(self.state.moveTo(cam.panned(-dx, -dy)));
            }
            return 1;
        }
        // A mouse wheel, in clicks. It zooms at the pointer unless the user prefers it to move the map.
        const pans = (self.app.prefs.wheel.getUntracked() catch .zoom) == .pan;
        if (pans != ctrl) {
            if (self.anim) |anim| if (anim != .zoom) self.halt();
            const shift = mods & c.GDK_SHIFT_MASK != 0;
            const notch = 90.0;
            const to = self.heading().panned(if (shift) -dy * notch else -dx * notch, if (shift) 0 else -dy * notch);
            if (self.calm()) ui.report(self.state.moveTo(to)) else self.flyTo(to);
            return 1;
        }
        self.zoomBy(@exp(@as(f32, @floatCast(-dy)) * 0.36), anchor);
        return 1;
    }

    /// The fingers left the trackpad still moving: the map coasts on.
    fn onDecelerate(_: ?*c.GtkEventControllerScroll, vx: f64, vy: f64, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const idle = @as(f32, @floatFromInt(c.g_get_monotonic_time() - self.slide_time)) / 1e6;
        if (idle > 0.08 or std.math.hypot(vx, vy) < 200) return;
        self.fling(.{ .x = @floatCast(-vx), .y = @floatCast(-vy) });
    }

    fn pinchCentre(self: *MapPane, gesture: ?*c.GtkGesture) Point {
        var x: f64 = 0;
        var y: f64 = 0;
        if (c.gtk_gesture_get_bounding_box_center(gesture, &x, &y) == 0) return self.centre();
        return .{ .x = @floatCast(x), .y = @floatCast(y) };
    }

    fn onPinchBegin(gesture: ?*c.GtkGesture, _: ?*c.GdkEventSequence, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        self.halt();
        self.pinch_from = self.state.camera.getUntracked() catch return;
        self.pinch_at = self.pinchCentre(gesture);
        ui.report(self.app.activate(self.state.index));
    }

    /// Pinch: the ground between the fingers stays between the fingers, and
    /// follows them if they move while pinching.
    fn onPinch(gesture: ?*c.GtkGestureZoom, scale: f64, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        const size = self.state.size.getUntracked() catch return;
        const world = self.app.map.world;
        const at = self.pinchCentre(@ptrCast(gesture));
        const zoom = std.math.clamp(self.pinch_from.zoom * @as(f32, @floatCast(scale)), world.zoomOf(geo.World.min_level), world.zoomOf(geo.World.max_level));
        const cam = self.pinch_from.zoomedAbout(size, self.pinch_at, zoom).panned(at.x - self.pinch_at.x, at.y - self.pinch_at.y);
        ui.report(self.state.moveTo(cam));
    }

    fn onMotion(_: ?*c.GtkEventControllerMotion, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).state.pointer.set(.{ .x = @floatCast(x), .y = @floatCast(y) }));
    }

    fn onLeave(_: ?*c.GtkEventControllerMotion, data: ?*anyopaque) callconv(.c) void {
        ui.report(of(data).state.pointer.set(null));
    }

    fn onKey(_: ?*c.GtkEventControllerKey, keyval: c.guint, _: c.guint, mods: c.GdkModifierType, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self = of(data);
        if (mods & (c.GDK_CONTROL_MASK | c.GDK_ALT_MASK) != 0) return 0;
        const target = self.heading();
        const nudge = 140 / target.zoom;
        switch (keyval) {
            c.GDK_KEY_plus, c.GDK_KEY_equal, c.GDK_KEY_KP_Add => self.zoomBy(1.6, self.centre()),
            c.GDK_KEY_minus, c.GDK_KEY_underscore, c.GDK_KEY_KP_Subtract => self.zoomBy(1.0 / 1.6, self.centre()),
            c.GDK_KEY_Left => self.flyTo(.{ .x = target.x - nudge, .y = target.y, .zoom = target.zoom }),
            c.GDK_KEY_Right => self.flyTo(.{ .x = target.x + nudge, .y = target.y, .zoom = target.zoom }),
            c.GDK_KEY_Up => self.flyTo(.{ .x = target.x, .y = target.y - nudge, .zoom = target.zoom }),
            c.GDK_KEY_Down => self.flyTo(.{ .x = target.x, .y = target.y + nudge, .zoom = target.zoom }),
            c.GDK_KEY_0, c.GDK_KEY_Home => self.flyTo(state.App.home),
            c.GDK_KEY_Menu => self.openMenuByKey(),
            c.GDK_KEY_F10 => if (mods & c.GDK_SHIFT_MASK != 0) self.openMenuByKey() else return 0,
            else => return 0,
        }
        ui.report(self.app.activate(self.state.index));
        return 1;
    }

    fn onZoomIn(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        ui.report(self.app.activate(self.state.index));
        self.zoomBy(1.6, self.centre());
    }

    fn onZoomOut(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        ui.report(self.app.activate(self.state.index));
        self.zoomBy(1.0 / 1.6, self.centre());
    }
};
