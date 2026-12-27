//! What the user chose in Preferences, as reactive values. No GTK in here.
//!
//! Every view reads these through its own effects, so a change shows everywhere
//! at once: the map's colours, the window's, the scale bar's units.
const std = @import("std");
const g = @import("reactive_graph");

pub const Theme = enum {
    system,
    light,
    dark,

    pub fn label(theme: Theme) [:0]const u8 {
        return switch (theme) {
            .system => "System",
            .light => "Light",
            .dark => "Dark",
        };
    }
};

pub const MapStyle = enum {
    explore,
    muted,
    transit,

    pub fn label(style: MapStyle) [:0]const u8 {
        return switch (style) {
            .explore => "Explore",
            .muted => "Muted",
            .transit => "Transit",
        };
    }
};

pub const Units = enum {
    km,
    mi,

    pub fn label(units: Units) [:0]const u8 {
        return switch (units) {
            .km => "Kilometres",
            .mi => "Miles",
        };
    }
};

pub const Wheel = enum {
    zoom,
    pan,

    pub fn label(wheel: Wheel) [:0]const u8 {
        return switch (wheel) {
            .zoom => "Zooms the map",
            .pan => "Moves the map",
        };
    }
};

/// How the map is coloured: a style in its light or dark form.
pub const Look = struct { style: MapStyle = .explore, dark: bool = false };

pub const Prefs = struct {
    theme: g.RwSignal(Theme),
    style: g.RwSignal(MapStyle),
    units: g.RwSignal(Units),
    wheel: g.RwSignal(Wheel),
    reduced_motion: g.RwSignal(bool),
    /// Nothing is fetched while this is on; the map shows what is already on this computer.
    offline_only: g.RwSignal(bool),
    /// Most disk the temporary map cache may use, in MiB.
    cache_cap_mb: g.RwSignal(u32),
    /// What the desktop asks for. Written by the window from the system's settings.
    system_dark: g.RwSignal(bool),
    system_calm: g.RwSignal(bool),

    /// Dark colours are in force: the user's choice, or the desktop's under "System".
    dark: g.Memo(bool),
    /// Animations are off: the user's switch or the desktop's.
    calm: g.Memo(bool),
    look: g.Memo(Look),

    pub const default_cache_mb = 256;
    pub const min_cache_mb = 32;
    pub const max_cache_mb = 4096;

    /// `prefs` must stay at this address: its memos point at it.
    pub fn init(prefs: *Prefs, owner: g.Owner) !void {
        prefs.* = .{
            .theme = try .new(owner, .system),
            .style = try .new(owner, .explore),
            .units = try .new(owner, .km),
            .wheel = try .new(owner, .zoom),
            .reduced_motion = try .new(owner, false),
            .offline_only = try .new(owner, false),
            .cache_cap_mb = try .new(owner, default_cache_mb),
            .system_dark = try .new(owner, false),
            .system_calm = try .new(owner, false),
            .dark = undefined,
            .calm = undefined,
            .look = undefined,
        };
        prefs.dark = try .new(owner, prefs, computeDark);
        prefs.calm = try .new(owner, prefs, computeCalm);
        prefs.look = try .new(owner, prefs, computeLook);
    }

    fn computeDark(prefs: *Prefs) anyerror!bool {
        return switch (try prefs.theme.get()) {
            .system => try prefs.system_dark.get(),
            .light => false,
            .dark => true,
        };
    }

    fn computeCalm(prefs: *Prefs) anyerror!bool {
        return try prefs.reduced_motion.get() or try prefs.system_calm.get();
    }

    fn computeLook(prefs: *Prefs) anyerror!Look {
        return .{ .style = try prefs.style.get(), .dark = try prefs.dark.get() };
    }

    /// Writes a choice only when it differs, so a control echoing its own value does nothing.
    pub fn choose(signal: anytype, value: anytype) !void {
        if (try signal.getUntracked() != value) try signal.set(value);
    }

    pub fn setCacheCap(prefs: *Prefs, mb: u32) !void {
        try choose(prefs.cache_cap_mb, std.math.clamp(mb, min_cache_mb, max_cache_mb));
    }
};

/// A distance for people, in the chosen units: "350 m", "2.4 km", "800 ft", "1.5 mi".
pub fn distanceText(buf: []u8, metres: f64, units: Units) []const u8 {
    return switch (units) {
        .km => if (metres < 1000)
            std.fmt.bufPrint(buf, "{d:.0} m", .{metres})
        else if (metres < 100_000)
            std.fmt.bufPrint(buf, "{d:.1} km", .{metres / 1000})
        else
            std.fmt.bufPrint(buf, "{d:.0} km", .{metres / 1000}),
        .mi => blk: {
            const feet = metres / 0.3048;
            const miles = metres / 1609.344;
            break :blk if (feet < 1000)
                std.fmt.bufPrint(buf, "{d:.0} ft", .{feet})
            else if (miles < 100)
                std.fmt.bufPrint(buf, "{d:.1} mi", .{miles})
            else
                std.fmt.bufPrint(buf, "{d:.0} mi", .{miles});
        },
    } catch "";
}

/// A round distance for a scale bar about `want_px` long, and how long the bar is.
pub const ScaleBar = struct {
    /// The round number and its unit, as shown: 500 "m", 2 "km", 1000 "ft", 5 "mi".
    amount: f64,
    unit: [:0]const u8,
    pixels: f32,

    pub fn of(metres_per_pixel: f64, units: Units, want_px: f64) ScaleBar {
        const want_m = want_px * metres_per_pixel;
        const Step = struct { per: f64, name: [:0]const u8 };
        const small: Step, const big: Step = switch (units) {
            .km => .{ .{ .per = 1, .name = "m" }, .{ .per = 1000, .name = "km" } },
            .mi => .{ .{ .per = 0.3048, .name = "ft" }, .{ .per = 1609.344, .name = "mi" } },
        };
        // The big unit as soon as one whole one fits in the bar.
        const step = if (want_m >= big.per) big else small;
        const want = want_m / step.per;
        const magnitude = std.math.pow(f64, 10, @floor(@log10(want)));
        const lead = want / magnitude;
        const nice: f64 = if (lead >= 5) 5 else if (lead >= 2) 2 else 1;
        const amount = nice * magnitude;
        return .{ .amount = amount, .unit = step.name, .pixels = @floatCast(amount * step.per / metres_per_pixel) };
    }
};

test "dark follows the system until the user overrides it" {
    var rt = g.Runtime.init(std.testing.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    var prefs: Prefs = undefined;
    try prefs.init(owner);
    try std.testing.expect(!try prefs.dark.get());
    try prefs.system_dark.set(true);
    try std.testing.expect(try prefs.dark.get());
    try std.testing.expectEqual(Look{ .style = .explore, .dark = true }, try prefs.look.get());
    try prefs.theme.set(.light);
    try std.testing.expect(!try prefs.dark.get());
    try prefs.theme.set(.dark);
    try prefs.system_dark.set(false);
    try std.testing.expect(try prefs.dark.get());
    try prefs.system_calm.set(true);
    try std.testing.expect(try prefs.calm.get());
    try prefs.setCacheCap(1);
    try std.testing.expectEqual(Prefs.min_cache_mb, try prefs.cache_cap_mb.get());
}

test "scale bars are round numbers in the chosen units" {
    // Two metres a pixel: 90 px is 180 m, so the bar says 100 m and is 50 px long.
    const m = ScaleBar.of(2, .km, 90);
    try std.testing.expectEqual(100, m.amount);
    try std.testing.expectEqualStrings("m", m.unit);
    try std.testing.expectEqual(50, m.pixels);
    const km = ScaleBar.of(40, .km, 90);
    try std.testing.expectEqual(2, km.amount);
    try std.testing.expectEqualStrings("km", km.unit);
    const ft = ScaleBar.of(2, .mi, 90);
    try std.testing.expectEqual(500, ft.amount);
    try std.testing.expectEqualStrings("ft", ft.unit);
    try std.testing.expectApproxEqAbs(76.2, ft.pixels, 0.01);
    const mi = ScaleBar.of(1000, .mi, 90);
    try std.testing.expectEqual(50, mi.amount);
    try std.testing.expectEqualStrings("mi", mi.unit);
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("2.4 km", distanceText(&buf, 2400, .km));
    try std.testing.expectEqualStrings("1.5 mi", distanceText(&buf, 2414, .mi));
    try std.testing.expectEqualStrings("350 m", distanceText(&buf, 350, .km));
}
