//! One map view: a drawing area with pan, zoom and pins. Its floating controls
//! are `PaneChrome.zui` and its menu `PointMenu.zui`; they are given what to show from here.
//!
//! Owns the order everything is painted in and which marks and names get room
//! first (`onSnapshot`); a new layer is added there and nowhere else. The hand
//! is `gestures.zig`, movement `motion.zig`, hits `pick.zig`, marks `marks.zig`.
//! Painting follows from effects, and what floats over the map from the memos given to it.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const geo = @import("../geo.zig");
const route = @import("../trips/route.zig");
const pins = @import("../portland/pins.zig");
const render = @import("../portland/render.zig");
const state = @import("../state.zig");
const ui = @import("../ui.zig");
const prefs = @import("../prefs.zig");
const canvas = @import("canvas.zig");
const layer_mod = @import("../ground/layer.zig");
const names_mod = @import("../ground/names.zig");
const marks_mod = @import("marks.zig");
const Pick = @import("pick.zig").Pick;
const Motion = @import("motion.zig").Motion;
const Gestures = @import("gestures.zig").Gestures;
const TransitKey = @import("transit_key.zig").TransitKey;
const sdk = @import("z_kit").native.sdk;
const zui = @import("zui_rt");
const Bridge = @import("../bridge.zig").Bridge;
const Embedded = @import("../zui_embed.zig").Embedded;
const Chrome = @import("pane/PaneChrome.zui");
const PointMenu = @import("pane/PointMenu.zui");
const tools_mod = @import("../points/tools.zig");
const Overlay = @import("../offline/overlay.zig").Overlay;
const Camera = geo.Camera;

pub const MapPane = struct {
    gpa: std.mem.Allocator,
    app: *state.App,
    state: state.Pane,
    fonts: *const render.Fonts,
    /// What the shell places. It holds the map with its controls, and the shell's own cards over them.
    root: *c.GtkWidget,
    area: *c.GtkWidget,
    scale_area: *c.GtkWidget,
    key: TransitKey = undefined,
    chrome: Embedded = .{},

    draws: u64 = 0,
    draw_micros: i64 = 0,
    /// Ready-drawn labels and pins. Only the draw callback touches them.
    sprites: render.Sprites,
    use_sprites: bool = true,
    /// The offline areas outlined over this map.
    areas: Overlay = undefined,
    /// The user's own marks on this map: pins, the measured line, the menu's point.
    marks: marks_mod.Marks = undefined,
    /// What is under a point of this map.
    pick: Pick = undefined,
    /// How the map moves by itself.
    motion: Motion = undefined,
    /// What the hand does to it.
    gestures: Gestures = undefined,
    busy: g.Suspense = undefined,
    /// The world's ground and names as GPU textures. Only the frame builder touches it.
    world: layer_mod.Layer = undefined,
    canvas_host: canvas.Host = undefined,
    /// How long each frame took to build and the gaps between frames while moving, for the stats line.
    frame_micros: [stat_samples]u32 = undefined,
    gap_micros: [stat_samples]u32 = undefined,
    gaps: usize = 0,
    /// Gaps of a tenth of a second or more while the map was moving.
    stalls: usize = 0,
    clocked_frames: usize = 0,
    last_frame: i64 = 0,
    const stat_samples = 8192;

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
            .scale_area = ui.widget(c.gtk_drawing_area_new()),
            .sprites = .init(gpa),
        };
        errdefer self.sprites.deinit();
        self.canvas_host = .{ .ctx = self, .snapshot = onSnapshot, .resized = onResized };
        self.area = canvas.new(&self.canvas_host);
        // ZKIT_MAPS_SPRITES=off draws every label and pin afresh each frame, for comparing speed.
        const sprites_wanted = c.g_getenv("ZKIT_MAPS_SPRITES");
        self.use_sprites = sprites_wanted == null or !std.mem.eql(u8, std.mem.span(sprites_wanted), "off");
        for ([_]*c.GtkWidget{ self.root, self.area, self.scale_area }) |widget| _ = c.g_object_ref_sink(widget);
        errdefer self.releaseWidgets();
        self.marks = .{ .app = app, .area = self.area, .index = index };
        self.pick = .{ .app = app, .view = &self.state, .marks = &self.marks };
        self.motion = .{ .app = app, .view = &self.state, .area = self.area, .ground = &self.world };
        self.gestures = .{ .app = app, .view = &self.state, .area = self.area, .motion = &self.motion, .pick = &self.pick, .marks = &self.marks, .ground = &self.world };
        c.gtk_drawing_area_set_draw_func(@ptrCast(self.scale_area), onDrawScale, self, null);
        self.gestures.connect();
        errdefer self.gestures.disconnect();
        try self.state.init(app, index, app.map.world.limit(camera, .{}));
        errdefer self.state.deinit();

        const owner = self.state.owner;
        try self.world.init(gpa, owner, app.world_hub, app.map.world);
        errdefer self.world.deinit();
        _ = try g.watch(owner, self, offlineWanted, offlineChanged, false);
        // This pane's own count of loads it is waiting for. It goes with the pane.
        self.busy = try g.Suspense.provide(owner);
        _ = try g.RenderEffect.new(owner, self, awaitRoute);
        _ = try g.RenderEffect.new(owner, self, repaint);
        _ = try g.ImmediateEffect.new(owner, self, repaintLook);
        _ = try g.RenderEffect.new(owner, self, repaintWorldPins);
        _ = try g.RenderEffect.new(owner, self, repaintTools);
        _ = try g.RenderEffect.new(owner, self, repaintReach);
        self.areas = .{ .app = app, .area = self.area, .index = index };
        try self.areas.watch(owner);
        _ = try g.watch(owner, self, arrivals, onArrival, false);
        _ = try g.watch(owner, self, chosenLook, onChosen, true);
        _ = try g.RenderEffect.new(owner, self, repaintScale);
        try self.openChrome(owner);
        try self.key.watch(owner);
        try self.motion.watch(owner);
        return self;
    }

    /// Stops the pane's effects, cuts every callback into it, then releases its
    /// widgets and frees it. The caller has already taken `root` out of its parent.
    pub fn destroy(self: *MapPane) void {
        self.motion.deinit();
        self.state.deinit();
        self.gestures.disconnect();
        self.marks.deinit();
        canvas.detach(self.area);
        self.world.deinit();
        self.sprites.deinit();
        self.areas.deinit();
        c.gtk_drawing_area_set_draw_func(@ptrCast(self.scale_area), null, null, null);
        self.key.deinit();
        self.releaseWidgets();
        self.gpa.destroy(self);
    }

    fn releaseWidgets(self: *MapPane) void {
        for ([_]*c.GtkWidget{ self.scale_area, self.area, self.root }) |widget| c.g_object_unref(widget);
    }

    /// Puts the map and what floats over it into `root`. The pane's owner closes it again.
    fn openChrome(self: *MapPane, owner: g.Owner) !void {
        self.key.build(self.app.looks.shown);
        const app = self.app;
        const chrome = try self.chrome.openWithSurfaces(owner, Bridge.fromWorker(app.worker), Chrome, .{
            .name = if (self.state.index == 0) "Map" else "Comparison map",
            .second = self.state.index != 0,
            .cursor = try .new(owner, self, cursorNow),
            .active = try .new(owner, self, isMarked),
            .notice = try .new(owner, self, noticeNow),
            .busy = try .new(owner, self.busy, g.Suspense.pending),
            .room = try .new(owner, self, roomNow),
            .transit = try .new(owner, app, transitShown),
            .readout = try .new(owner, self, readoutNow),
            .scale = try .new(owner, self, scaleShown),
            .on_action = try .init(owner, self, act),
            .menu = try .newWithCompare(owner, self, menuNow, sameMenu),
            .address = try .new(owner, self, addressNow),
            .on_choose = try .init(owner, self, choose),
            .on_dismiss = try .init(owner, self, dismiss),
        }, &.{
            .{ .kind = "map-canvas", .surface = .{ .context = self.area, .create = hand } },
            .{ .kind = "scale-bar", .surface = .{ .context = self.scale_area, .create = hand } },
            .{ .kind = "transit-key", .surface = .{ .context = self.key.root, .create = hand } },
        });
        c.gtk_overlay_set_child(@ptrCast(self.root), chrome);
    }

    /// The pane makes these widgets itself, as its own parts draw on them. Here each is given its place.
    fn hand(widget: ?*anyopaque, _: sdk.Ref, _: [*:0]const u8, _: *?*anyopaque) callconv(.c) ?*c.GtkWidget {
        return @ptrCast(@alignCast(widget));
    }

    // ---- effects: they ask for a new picture, and nothing else ----

    /// Reading the plan in this pane's own effect is what registers the pane with
    /// it; `busy` counts the loads this pane then waits for.
    fn awaitRoute(self: *MapPane) anyerror!void {
        var plan = try self.app.trips.plan.read();
        plan.deinit();
    }

    // The window publishes this at the start of the frame. Invalidate this
    // view before the write returns, while GTK can still paint it this frame.
    fn repaintLook(self: *MapPane) anyerror!void {
        _ = try self.app.looks.shown.get();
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

    fn repaint(self: *MapPane) anyerror!void {
        _ = try self.state.camera.get();
        _ = try self.app.browse.matching.get();
        // Read by `scene`: it can change while `matching` stays the same set.
        _ = try self.app.browse.focused.get();
        _ = try self.app.browse.marked_street.get();
        _ = try self.app.browse.selected.get();
        _ = try self.app.browse.hovered.get();
        _ = try self.app.browse.saved.get();
        _ = try self.app.trips.legs.get();
        _ = try self.app.trips.sequence.get();
        _ = try self.app.trail.count.get();
        _ = try self.app.trips.inspected.get();
        _ = try self.app.trips.turn.get();
        try self.world.arrived.track();
        // The look chosen sets the workers going; the look on show is what is drawn.
        _ = try self.app.prefs.look.get();
        c.gtk_widget_queue_draw(self.area);
    }

    fn repaintScale(self: *MapPane) anyerror!void {
        _ = try self.state.camera.get();
        _ = try self.app.prefs.units.get();
        c.gtk_widget_queue_draw(self.scale_area);
    }

    // ---- what the controls are given to show ----

    /// What the ground on show could not be fetched for.
    fn noticeNow(self: *MapPane) anyerror!?Chrome.Notice {
        const trouble = try self.world.trouble.get();
        // With areas of the user's own, the outlines on the map say where the saved map is; the notice points at them.
        const areas = &self.app.areas;
        const list = try areas.list();
        // While a new area is framed the frame is the outline in sight, and it is saved nowhere: nothing is said of outlines.
        const framing = self.state.index == 0 and try areas.framing.get();
        return switch (trouble) {
            .none => null,
            .offline => if (list.len == 0) .not_saved else if (framing) null else for (list) |*info| {
                // An outline round an area that is not whole promises less than one round a whole area.
                if (!(info.progress.complete() and !info.updating) or info.updated_at == 0) break .areas_in_part;
            } else .areas,
            .offline_own => .bundled,
            .no_server => .no_server,
        };
    }

    fn offlineWanted(self: *MapPane) anyerror!u32 {
        return self.app.cache.epoch.get();
    }

    /// The store has gone online or offline, which changes what can be had: ask
    /// again for what was refused.
    fn offlineChanged(self: *MapPane, _: u32, _: ?u32) anyerror!void {
        try self.world.retry();
    }

    /// The way out that the notice offers.
    fn answerNotice(self: *MapPane) void {
        const trouble = self.world.trouble.getUntracked() catch return;
        // Offline over ground that was never saved: the bundled map is the one place to go.
        if (trouble == .offline) {
            // With areas saved, their list is the way to one of them.
            if (self.app.areas.infos.len != 0) return ui.report(self.app.areas.openPanel());
            ui.report(self.app.select(null));
            return ui.report(self.app.camera.jumpTo(self.app.map.lat0, self.app.map.lon0, 15));
        }
        ui.report(self.world.retry());
    }

    /// With two maps open, the one the sidebar follows gets a thin frame.
    fn isMarked(self: *MapPane) anyerror!bool {
        return try self.app.layout.compare.get() and try self.app.active_pane.get() == self.state.index;
    }

    /// The point under the pointer when it is over this map, otherwise the map's centre.
    fn readoutNow(self: *MapPane) anyerror!?Chrome.Readout {
        if (!try self.app.layout.readout.get()) return null;
        const cam = try self.state.camera.get();
        const world = self.app.map.world;
        const at: geo.World.Spot = if (try self.state.pointer.get()) |p| cam.toSpot(try self.state.size.get(), p) else .{ .x = cam.x, .y = cam.y };
        const ll = world.latLon(at);
        // Web-map zoom level, the number map users know.
        return .{ .lat = ll.lat, .lon = ll.lon, .zoom = world.level(cam.zoom) };
    }

    /// In a narrow view the scale sits above the credit line, not under it.
    fn roomNow(self: *MapPane) anyerror!Chrome.Room {
        const w = (try self.state.size.get()).w;
        return if (w < 330) .slim else if (w < 560) .narrow else .wide;
    }

    fn transitShown(app: *state.App) anyerror!bool {
        return (try app.looks.shown.get()).style == .transit;
    }

    /// The scale bar for the ground at the middle of the view: Mercator stretches
    /// with latitude, so the same zoom is a different distance in Reykjavik and Cairo.
    fn scaleNow(self: *MapPane, cam: Camera, units: prefs.Units) prefs.ScaleBar {
        const world = self.app.map.world;
        const lat = world.latLon(.{ .x = cam.x, .y = cam.y }).lat;
        return .of(world.metresPerPixel(lat, cam.zoom), units, 90);
    }

    fn scaleShown(self: *MapPane) anyerror!Chrome.Scale {
        const bar = self.scaleNow(try self.state.camera.get(), try self.app.prefs.units.get());
        return .{ .amount = bar.amount, .unit = bar.unit, .width = @intFromFloat(@ceil(bar.pixels) + 4) };
    }

    fn cursorNow(self: *MapPane) anyerror!sdk.Cursor {
        const dragging = try self.state.dragging.get();
        const over_pin = try self.state.pin_hover.get() != null;
        // Measuring, or placing a pin: the next click sets a point.
        const placing = (try self.app.tools.measure.get()).on or (if (try self.app.tools.card.get()) |card| card.moving else false);
        return if (dragging) .grabbing else if (placing) .crosshair else if (over_pin) .pointer else .grab;
    }

    /// The menu open on this map. Only its opening is followed: the items are
    /// those that suited the point then, whatever changes while it is read.
    fn menuNow(self: *MapPane) anyerror!?PointMenu.View {
        const tools = &self.app.tools;
        const menu = try tools.menu.get() orelse return null;
        if (menu.pane != self.state.index) return null;
        var view: PointMenu.View = .{
            .serial = menu.serial,
            .x = @intFromFloat(@round(@max(0, menu.x))),
            .y = @intFromFloat(@round(@max(0, menu.y))),
            .lat = menu.lat,
            .lon = menu.lon,
        };
        var buf: [tools_mod.max_items]tools_mod.Item = undefined;
        const items = tools_mod.items(menu.target, try self.app.prefs.offline_only.getUntracked(), (try tools.measure.getUntracked()).on, &buf);
        for (items, 0..) |item, i| try view.items.append(.{
            .key = menu.serial *% tools_mod.max_items +% @as(u32, @intCast(i)),
            .id = @backingInt(item.command),
            .label = item.label,
            .reason = item.reason,
            .starts_group = i != 0 and items[i - 1].group != item.group,
        });
        return view;
    }

    fn sameMenu(old: ?PointMenu.View, new: ?PointMenu.View) bool {
        return if (old) |a| if (new) |b| a.serial == b.serial else false else new == null;
    }

    fn addressNow(self: *MapPane) anyerror!PointMenu.Address {
        const menu = try self.app.tools.menu.get() orelse return .none;
        if (menu.pane != self.state.index) return .none;
        return switch (try self.app.tools.here.get()) {
            .ready => |found| ready: {
                var text: @FieldType(PointMenu.Address, "ready") = .{};
                for (found.text()) |byte| try text.append(byte);
                break :ready .{ .ready = text };
            },
            inline else => |_, tag| @unionInit(PointMenu.Address, @tagName(tag), {}),
        };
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
        try self.app.cache.touched.set(try self.app.cache.touched.getUntracked() +% 1);
    }

    // ---- GTK handlers: write inputs, nothing else ----

    /// Builds one frame: the world's ground and names as GPU textures, then what
    /// the app itself adds around Portland (pins, routes, the trail) on top.
    fn onSnapshot(ctx: *anyopaque, snapshot: *c.GtkSnapshot, _: f32, _: f32) void {
        const self: *MapPane = @ptrCast(@alignCast(ctx));
        const began = c.g_get_monotonic_time();
        defer self.clocked(began);
        const view = self.pick.scene() catch return;
        if (view.size.w < 1 or view.size.h < 1) return;
        const sharp = canvas.scale(self.area);
        const chosen = self.app.prefs.look.getUntracked() catch prefs.Look{};
        const shown = self.app.looks.shown.getUntracked() catch chosen;
        // Where the map will be when the running animation ends: pictures are ordered for there.
        const ahead = self.motion.destination(view.cam, view.size);
        const moving = self.motion.moving();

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
        var claims: [64]names_mod.Claim = undefined;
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
        claimed = self.marks.claim(&claims, claimed);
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
        self.marks.paintWorldPins(snapshot, mine);
        self.marks.paint(snapshot, mine, shown.dark);
        self.marks.paintStops(snapshot, mine);
        self.areas.paint(snapshot, view.cam, view.size, shown.dark);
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
            .street = self.app.browse.marked_street.getUntracked() catch null,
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
        const moving = self.motion.moving();
        if (self.last_frame != 0 and moving and self.motion.was_moving) {
            const gap = began - self.last_frame;
            self.gap_micros[self.gaps % stat_samples] = @intCast(@min(gap, std.math.maxInt(u32)));
            self.gaps += 1;
            if (gap >= 100_000) self.stalls += 1;
        }
        self.motion.was_moving = moving;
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

    fn onDrawScale(_: [*c]c.GtkDrawingArea, cr: ?*c.cairo_t, _: c_int, h: c_int, data: ?*anyopaque) callconv(.c) void {
        const self: *MapPane = @ptrCast(@alignCast(data.?));
        const cam = self.state.camera.getUntracked() catch return;
        const units = self.app.prefs.units.getUntracked() catch return;
        render.drawScaleBar(cr.?, self.scaleNow(cam, units).pixels, @floatFromInt(h));
    }

    fn onResized(ctx: *anyopaque, w: f32, h: f32) void {
        const self: *MapPane = @ptrCast(@alignCast(ctx));
        ui.report(self.state.resize(.{ .w = w, .h = h }));
    }

    // ---- what the controls ask for ----

    fn act(self: *MapPane, action: Chrome.Action) !void {
        switch (action) {
            .notice => self.answerNotice(),
            .zoom_in, .zoom_out => {
                ui.report(self.app.activate(self.state.index));
                self.motion.zoomBy(if (action == .zoom_in) 1.6 else 1.0 / 1.6, self.motion.centre());
            },
        }
    }

    fn choose(self: *MapPane, id: u8) !void {
        const tools = &self.app.tools;
        const command: tools_mod.Command = @fromBackingInt(@intCast(id));
        if (command == .copy_coordinates) {
            const menu = try tools.menu.getUntracked() orelse return;
            // Latitude first, to five places: what this app's search box and other maps take.
            var buf: [64]u8 = undefined;
            const text = try std.fmt.bufPrintSentinel(&buf, "{d:.5}, {d:.5}", .{ menu.lat, menu.lon }, 0);
            c.gdk_clipboard_set_text(c.gtk_widget_get_clipboard(self.area), text.ptr);
        }
        ui.report(tools.act(command));
    }

    fn dismiss(self: *MapPane, _: void) !void {
        const menu = try self.app.tools.menu.getUntracked() orelse return;
        if (menu.pane == self.state.index) ui.report(self.app.tools.closeMenu());
    }
};
