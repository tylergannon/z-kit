//! Its own file so a new preference or window switch is saved here without a look at what the user keeps.
//!
//! How Preferences, the window's switches and the main map's place are
//! written in the session file and read back. The keys are listed in
//! `check.zig`; the file's version is `Session.data_version`.
const std = @import("std");
const c = @import("c");
const geo = @import("../geo.zig");
const prefs = @import("../prefs.zig");
const state = @import("../state.zig");
const checks = @import("check.zig");
const Check = checks.Check;
const group = checks.group;

/// Where the main map stood, if the file says.
pub fn view(check: *Check, earth: geo.World) ?geo.Camera {
    if (check.has(group, "zoom") or check.has(group, "x") or check.has(group, "y")) {
        const x = check.real(group, "x");
        const y = check.real(group, "y");
        const zoom = check.real(group, "zoom");
        // Where the map stood is not something the user keeps: a view that
        // is not whole, or out of the world, opens at home.
        if (x != null and y != null and zoom != null) {
            var camera: geo.Camera = .{ .x = @floatCast(x.?), .y = @floatCast(y.?), .zoom = @floatCast(zoom.?) };
            if (std.math.isFinite(camera.x + camera.y + camera.zoom)) camera = earth.limit(camera, .{});
            if (!std.math.isFinite(camera.x + camera.y + camera.zoom)) camera = state.App.home;
            return camera;
        }
    }
    return null;
}

/// Whether Offline Only was on is handed back as it was read: null when it
/// was not there or not understood, which the session must know of.
pub fn read(check: *Check, app: *state.App) !?bool {
    if (check.flag(group, "readout")) |v| try app.layout.readout.set(v);
    if (check.flag(group, "overview")) |v| try app.layout.overview.set(v);
    if (check.flag(group, "trip")) |v| try app.trips.show.set(v);
    const p = &app.prefs;
    if (check.choice(prefs.Theme, "theme")) |v| try p.theme.set(v);
    if (check.choice(prefs.MapStyle, "map_style")) |v| try p.style.set(v);
    if (check.choice(prefs.Units, "units")) |v| try p.units.set(v);
    if (check.choice(prefs.Wheel, "wheel")) |v| try p.wheel.set(v);
    if (check.flag(group, "reduced_motion")) |v| try p.reduced_motion.set(v);
    const offline = check.flag(group, "offline_only");
    if (offline) |v| try p.offline_only.set(v);
    if (check.has(group, "cache_mb")) {
        // Outside what this version allows is brought inside; not a number is not understood.
        if (check.whole(group, "cache_mb")) |mb| try p.setCacheCap(@min(mb, prefs.Prefs.max_cache_mb));
    }
    if (check.flag(group, "sidebar")) |v| try app.layout.sidebar.set(v);
    if (check.flag(group, "regions")) |v| try app.layout.regions.set(v);
    return offline;
}

/// Hears every one of them. The map's place is heard apart: it changes every frame of a drag.
pub fn track(app: *state.App) !void {
    _ = try app.layout.readout.get();
    _ = try app.layout.overview.get();
    _ = try app.trips.show.get();
    _ = try app.prefs.theme.get();
    _ = try app.prefs.style.get();
    _ = try app.prefs.units.get();
    _ = try app.prefs.wheel.get();
    _ = try app.prefs.reduced_motion.get();
    _ = try app.prefs.offline_only.get();
    _ = try app.prefs.cache_cap_mb.get();
    _ = try app.layout.sidebar.get();
    _ = try app.layout.regions.get();
}

pub fn write(file: ?*c.GKeyFile, app: *state.App) !void {
    if (app.panes[0].getUntracked() catch null) |pane| {
        const cam = try pane.camera.getUntracked();
        c.g_key_file_set_double(file, group, "x", cam.x);
        c.g_key_file_set_double(file, group, "y", cam.y);
        c.g_key_file_set_double(file, group, "zoom", cam.zoom);
    }
    c.g_key_file_set_boolean(file, group, "readout", @intFromBool(app.layout.readout.getUntracked() catch true));
    c.g_key_file_set_boolean(file, group, "overview", @intFromBool(app.layout.overview.getUntracked() catch true));
    c.g_key_file_set_boolean(file, group, "trip", @intFromBool(app.trips.show.getUntracked() catch false));
    const p = &app.prefs;
    c.g_key_file_set_string(file, group, "theme", @tagName(p.theme.getUntracked() catch .system));
    c.g_key_file_set_string(file, group, "map_style", @tagName(p.style.getUntracked() catch .explore));
    c.g_key_file_set_string(file, group, "units", @tagName(p.units.getUntracked() catch .km));
    c.g_key_file_set_string(file, group, "wheel", @tagName(p.wheel.getUntracked() catch .zoom));
    c.g_key_file_set_boolean(file, group, "reduced_motion", @intFromBool(p.reduced_motion.getUntracked() catch false));
    c.g_key_file_set_boolean(file, group, "offline_only", @intFromBool(p.offline_only.getUntracked() catch false));
    c.g_key_file_set_integer(file, group, "cache_mb", @intCast(p.cache_cap_mb.getUntracked() catch prefs.Prefs.default_cache_mb));
    c.g_key_file_set_boolean(file, group, "sidebar", @intFromBool(app.layout.sidebar.getUntracked() catch true));
    c.g_key_file_set_boolean(file, group, "regions", @intFromBool(app.layout.regions.getUntracked() catch false));
}
