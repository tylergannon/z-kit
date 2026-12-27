//! What the header's buttons show and do. Its buttons and menus belong to Header.zui.
const std = @import("std");
const g = @import("reactive_graph");
const prefs = @import("../prefs.zig");
const App = @import("../state.zig").App;
const PrefsDialog = @import("prefs_dialog.zig").PrefsDialog;
const Window = @import("window.zig").Window;
const View = @import("shell/Header.zui");

pub const Header = struct {
    app: *App,
    window: *Window,
    prefs: *PrefsDialog,

    pub fn props(self: *Header, owner: g.Owner) !View.Props {
        const app = self.app;
        return .{
            .width = app.layout.width.split()[0],
            .sidebar = try .new(owner, app, sidebarOn),
            .directions = app.trips.show,
            .compare = app.layout.compare,
            .overview = app.layout.overview,
            .readout = app.layout.readout,
            .regions = app.layout.regions,
            .map_style = .fromMemo(try .new(owner, app, mapStyle), try .init(owner, app, chooseStyle)),
            .theme = .fromMemo(try .new(owner, app, appearance), try .init(owner, app, chooseTheme)),
            .action = try .init(owner, self, act),
        };
    }

    fn sidebarOn(app: *App) !bool {
        return app.layout.sidebarOn();
    }

    fn mapStyle(app: *App) !View.Style {
        return switch (try app.prefs.style.get()) {
            inline else => |value| @field(View.Style, @tagName(value)),
        };
    }

    fn appearance(app: *App) !View.Theme {
        return switch (try app.prefs.theme.get()) {
            inline else => |value| @field(View.Theme, @tagName(value)),
        };
    }

    fn chooseStyle(app: *App, style: View.Style) !void {
        switch (style) {
            inline else => |value| try prefs.Prefs.choose(app.prefs.style, @field(prefs.MapStyle, @tagName(value))),
        }
    }

    fn chooseTheme(app: *App, theme: View.Theme) !void {
        switch (theme) {
            inline else => |value| try prefs.Prefs.choose(app.prefs.theme, @field(prefs.Theme, @tagName(value))),
        }
    }

    fn act(self: *Header, action: View.Action) !void {
        switch (action) {
            .sidebar => try self.app.toggleSidebar(),
            .preferences => try self.prefs.open(),
            .copy => |what| try self.copy(what),
        }
    }

    /// Where the map the user last touched is looking.
    fn where(self: *Header) ?struct { lat: f64, lon: f64, level: f64 } {
        const app = self.app;
        const index = app.active_pane.getUntracked() catch 0;
        const pane = (app.panes[index].getUntracked() catch null) orelse (app.panes[0].getUntracked() catch null) orelse return null;
        const cam = pane.camera.getUntracked() catch return null;
        const at = app.map.world.latLon(.{ .x = cam.x, .y = cam.y });
        return .{ .lat = at.lat, .lon = at.lon, .level = app.map.world.level(cam.zoom) };
    }

    /// A link any browser opens at the same place. OpenStreetMap counts zoom
    /// with 256-pixel tiles, one level more than this map's.
    pub fn linkText(buf: []u8, lat: f64, lon: f64, level: f64) ![:0]u8 {
        return std.mem.printSentinel(buf, "https://www.openstreetmap.org/#map={d:.0}/{d:.5}/{d:.5}", .{ std.math.clamp(@round(level + 1), 0, 19), lat, lon }, 0);
    }

    fn copy(self: *Header, what: View.Share) !void {
        const at = self.where() orelse return error.NoActiveMap;
        var buf: [96]u8 = undefined;
        const text = switch (what) {
            .link => try linkText(&buf, at.lat, at.lon, at.level),
            .coordinates => try std.mem.printSentinel(&buf, "{d:.5}, {d:.5}", .{ at.lat, at.lon }, 0),
        };
        self.window.copy(text.ptr);
    }
};

test "a shared link opens the same view in a browser" {
    var buf: [96]u8 = undefined;
    try std.testing.expectEqualStrings("https://www.openstreetmap.org/#map=13/48.85660/2.35220", try Header.linkText(&buf, 48.8566, 2.3522, 12.2));
    try std.testing.expectEqualStrings("https://www.openstreetmap.org/#map=19/-33.86880/151.20930", try Header.linkText(&buf, -33.8688, 151.2093, 19));
}

test "the header and Preferences follow each other's theme and map style" {
    const t = std.testing;
    const native = @import("z_kit").native;
    const Dialog = @import("shell/PrefsDialog.zui");
    const Find = struct {
        fn labelled(doc: *native.Document, node: native.Node, label: []const u8) !?native.Node {
            if (try doc.getNodeType(node) != .element) return null;
            if (try doc.getAttribute(node, .a11y_label)) |found| if (std.mem.eql(u8, found, label)) return node;
            var child = try doc.getFirstChild(node);
            while (child) |next| : (child = try doc.getNextSibling(next)) if (try labelled(doc, next, label)) |found| return found;
            return null;
        }
    };
    var map = try @import("../portland/mapdata.zig").Map.load(t.allocator, @import("../portland/mapdata.zig").Map.embedded);
    defer map.deinit();
    var box: @import("../trips/route.zig").Box = .{};
    defer box.deinit();
    var host: @import("../testing.zig").Host = undefined;
    host.init();
    defer host.deinit();
    var app: App = undefined;
    try app.init(&host.rt, &map, &host.worker, &box, .{});
    defer app.deinit();
    var doc = native.Document.init(t.allocator);
    defer doc.deinit();
    doc.hooks = @import("zui_rt").hooks(&host.rt);
    const owner = try app.owner.child();
    defer owner.deinit();
    var dialog: PrefsDialog = .{ .app = &app, .window = undefined };
    defer dialog.deinit();
    var header: Header = .{ .app = &app, .window = undefined, .prefs = &dialog };
    const root = try doc.createElement(.column);
    try doc.mount(root);
    try View.mount(try owner.child(), &doc, root, null, try header.props(owner));
    try Dialog.mount(try owner.child(), &doc, root, null, try dialog.props(owner));
    try doc.commit();

    const light = (try Find.labelled(&doc, root, "Light")).?;
    const dark = (try Find.labelled(&doc, root, "Dark")).?;
    const theme = (try Find.labelled(&doc, root, "Theme")).?;
    try doc.dispatch(try doc.inputFor(dark, .{ .toggle = true }));
    try t.expectEqual(.dark, try app.prefs.theme.get());
    try t.expectEqual(@backingInt(prefs.Theme.dark), (try doc.getAttribute(theme, .selected_index)).?);
    try doc.dispatch(try doc.inputFor(theme, .{ .change = .{ .index = @backingInt(prefs.Theme.light) } }));
    try t.expect((try doc.getAttribute(light, .checked)).? and !(try doc.getAttribute(dark, .checked)).?);

    const muted = doc.getElementById("style-muted").?;
    const style = (try Find.labelled(&doc, root, "Map style")).?;
    try doc.dispatch(try doc.inputFor(muted, .{ .toggle = true }));
    try t.expectEqual(@backingInt(prefs.MapStyle.muted), (try doc.getAttribute(style, .selected_index)).?);
    try doc.dispatch(try doc.inputFor(style, .{ .change = .{ .index = @backingInt(prefs.MapStyle.explore) } }));
    try t.expect(!(try doc.getAttribute(muted, .checked)).?);
    // Pressing the chosen one again leaves it chosen.
    try doc.dispatch(try doc.inputFor(light, .{ .toggle = false }));
    try t.expect((try doc.getAttribute(light, .checked)).?);
}
