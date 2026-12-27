const std = @import("std");

pub fn gtkPrerequisite(b: *std.Build, target: std.Build.ResolvedTarget) ?*std.Build.Step {
    if (target.result.os.tag != .linux or b.graph.host.result.os.tag != .linux) return null;
    // Resolve PKG_CONFIG when the GTK step runs. Zig can reuse the build
    // configuration from a portable test run with a different environment.
    return &b.addSystemCommand(&.{
        "sh", "-c",
        \\exec "${PKG_CONFIG:-pkg-config}" --exists --print-errors gtk4
    }).step;
}

const Options = struct {
    base: std.Build.LazyPath,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.Optimize,
    gtk: ?*std.Build.Step,
    modules: ?GtkModules = null,
    run: *std.Build.Step,
    tests: *std.Build.Step,
};

// `all`, then one tag per directory under src/.
const Lane = enum { all, ground, pane, shell, portland, places, points, guides, trips, offline, session };

/// Both build roots supply the same ZUI compiler and graph module instances.
pub fn addSteps(b: *std.Build, compiler: anytype, options: Options) void {
    const lane = b.option(Lane, "lane", "Maps test directory under src/ (default all)") orelse .all;
    const require_gtk = options.gtk orelse {
        const missing = b.addFail("GTK targets require Linux and GTK 4 development files (pkg-config gtk4)");
        options.run.dependOn(&missing.step);
        options.tests.dependOn(&missing.step);
        return;
    };

    // The standalone Maps build has its own graph.
    const modules = options.modules orelse gtkModules(b, b.path("../../hosts/gtk_support"), options.target, options.optimize, require_gtk);

    const app = appModule(b, options, modules);
    compiler.addImports(app);
    const maps_exe = b.addExecutable(.{ .name = "z-kit-maps", .root_module = app });
    b.installArtifact(maps_exe);
    const run = b.addRunArtifact(maps_exe);
    run.has_side_effects = true;
    options.run.dependOn(&run.step);

    // Compile all GTK handlers even for a filtered test run.
    options.tests.dependOn(&maps_exe.step);
    const test_mod = appModule(b, options, modules);
    compiler.addImports(test_mod);
    const tiles = b.dependency("world_tiles", .{ .target = options.target, .optimize = options.optimize });
    test_mod.addImport("tile_fixtures", tiles.module("tile_fixtures"));
    const config = b.addOptions();
    config.addOption([]const u8, "lane", @tagName(lane));
    test_mod.addOptions("test_options", config);
    const unit = b.addTest(.{
        .root_module = test_mod,
        .filters = if (lane == .all) &.{} else &.{b.fmt("{s}.", .{@tagName(lane)})},
    });
    compiler.addDirectory(options.base.path(b, "src"), "examples/maps/src", &.{ maps_exe, unit });
    const tests = b.addRunArtifact(unit);
    // Discovery inspects the source tree, including files outside the import graph.
    tests.setCwd(options.base);
    tests.has_side_effects = true;
    options.tests.dependOn(&tests.step);
}

pub const GtkModules = struct { c: *std.Build.Module, bridge: *std.Build.Module };

/// Translate once per build graph so both hosts see identical C types.
pub fn gtkModules(b: *std.Build, base: std.Build.LazyPath, target: std.Build.ResolvedTarget, optimize: std.builtin.Optimize, prerequisite: *std.Build.Step) GtkModules {
    const gtk = b.addTranslateC(.{
        .root_source_file = base.path(b, "gtk.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    gtk.step.dependOn(prerequisite);
    gtk.linkSystemLibrary("gtk4", .{ .use_pkg_config = .yes });
    const c = gtk.createModule();
    const bridge = b.createModule(.{
        .root_source_file = base.path(b, "bridge.zig"),
        .target = target,
        .optimize = optimize,
    });
    bridge.addImport("c", c);
    bridge.addImport("reactive_graph", b.dependency("reactive_graph", .{ .target = target, .optimize = optimize }).module("reactive_graph"));
    return .{ .c = c, .bridge = bridge };
}

fn appModule(b: *std.Build, options: Options, modules: GtkModules) *std.Build.Module {
    const app = b.createModule(.{
        .root_source_file = options.base.path(b, "src/main.zig"),
        .target = options.target,
        .optimize = options.optimize,
        .link_libc = true,
    });
    app.addImport("c", modules.c);
    app.addImport("gtk_support", modules.bridge);
    // Paths are relative to the Maps package in both build entry points.
    app.addIncludePath(options.base.path(b, "../../include"));
    app.addCSourceFile(.{
        .file = options.base.path(b, "../../hosts/gtk/host.c"),
        .flags = &.{ "-std=c11", "-Wall", "-Wextra", "-Werror" },
    });
    // Identical options reuse the package instances shared with the portable suites.
    inline for (.{ "maps_routing", "world_tiles", "world_services" }) |name| {
        const dep = b.dependency(name, .{ .target = options.target, .optimize = options.optimize });
        app.addImport(name, dep.module(name));
    }
    app.addAnonymousImport("portland.zkmap", .{ .root_source_file = options.base.path(b, "data/portland.zkmap") });
    app.addAnonymousImport("planet.pbf", .{ .root_source_file = options.base.path(b, "data/planet.pbf") });
    app.linkSystemLibrary("gtk4", .{ .use_pkg_config = .yes });
    return app;
}
