//! The window owns the header bar. Its children and menus belong to Header.zui.
const std = @import("std");
const c = @import("c");
const prefs = @import("../prefs.zig");
const App = @import("../state.zig").App;
const Bridge = @import("../bridge.zig").Bridge;
const Embedded = @import("../zui_embed.zig").Embedded;
const View = @import("shell/Header.zui");

pub const Header = struct {
    app: *App,
    bar: *c.GtkWidget = undefined,
    embedded: Embedded = .{},
    on_prefs: *const fn (ctx: *anyopaque) void,
    ctx: *anyopaque,

    /// Keep the header at this address until the shell closes its documents.
    pub fn build(self: *Header, app: *App, ctx: *anyopaque, on_prefs: *const fn (ctx: *anyopaque) void) !void {
        self.* = .{ .app = app, .on_prefs = on_prefs, .ctx = ctx };
        const owner = app.owner;
        self.bar = try self.embedded.openWithRoot(owner, Bridge.fromWorker(app.worker), .header, View, .{
            .width = app.layout.width.split()[0],
            .sidebar = try .new(owner, app, sidebarOn),
            .directions = app.trips.show,
            .compare = app.layout.compare,
            .overview = app.layout.overview,
            .readout = app.layout.readout,
            .regions = app.layout.regions,
            .style = try .new(owner, app, mapStyle),
            .theme = try .new(owner, app, appearance),
            .action = try .init(owner, self, act),
        }, &.{});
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

    fn act(self: *Header, action: View.Action) !void {
        switch (action) {
            .sidebar => try self.app.toggleSidebar(),
            .style => |style| switch (style) {
                inline else => |value| try prefs.Prefs.choose(self.app.prefs.style, @field(prefs.MapStyle, @tagName(value))),
            },
            .theme => |theme| switch (theme) {
                inline else => |value| try prefs.Prefs.choose(self.app.prefs.theme, @field(prefs.Theme, @tagName(value))),
            },
            .preferences => self.on_prefs(self.ctx),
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
        c.gdk_clipboard_set_text(c.gtk_widget_get_clipboard(self.bar), text.ptr);
    }
};

test "a shared link opens the same view in a browser" {
    var buf: [96]u8 = undefined;
    try std.testing.expectEqualStrings("https://www.openstreetmap.org/#map=13/48.85660/2.35220", try Header.linkText(&buf, 48.8566, 2.3522, 12.2));
    try std.testing.expectEqualStrings("https://www.openstreetmap.org/#map=19/-33.86880/151.20930", try Header.linkText(&buf, -33.8688, 151.2093, 19));
}
