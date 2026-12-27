const std = @import("std");
const zui = @import("src/zui/build_steps.zig");
const native = @import("tests/native/build_steps.zig");
const todo = @import("examples/todo/build_steps.zig");
const sheets = @import("examples/sheets/build_steps.zig");
const maps = @import("examples/maps/build_steps.zig");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const root_mod = b.addModule("z_kit", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    const todo_app = todo.addApp(b, root_mod);
    const options = .{ .target = target, .optimize = optimize };
    const graph = b.dependency("reactive_graph", options);
    const stores = b.dependency("reactive_stores", options);
    const compiler = zui.Compiler.init(b, b.path("src"), .{
        .kit = root_mod,
        .graph = graph.module("reactive_graph"),
        .stores = stores.module("reactive_stores"),
    });
    const routing = b.dependency("maps_routing", options);
    const tiles = b.dependency("world_tiles", options);
    const services = b.dependency("world_services", options);

    const portable = b.step("test", "Run portable Z-Kit tests without GTK");
    zui.addTests(b, suite(b, portable, "zui"), compiler);
    native.addTests(b, suite(b, portable, "native"), root_mod, todo_app);
    @import("reactive_graph").addTests(
        b,
        suite(b, portable, "reactive-graph"),
        graph.path("."),
        graph.module("reactive_graph"),
    );
    @import("reactive_stores").addTests(
        b,
        suite(b, portable, "reactive-stores"),
        stores.path("."),
        stores.module("reactive_stores"),
    );
    @import("maps_routing").addTests(
        b,
        suite(b, portable, "maps-routing"),
        routing.path("."),
        routing.module("maps_routing"),
        b.path("examples/maps/data/portland.zkmap"),
    );
    @import("world_tiles").addTests(
        b,
        suite(b, portable, "world-tiles"),
        tiles.path("."),
        tiles.module("world_tiles"),
        tiles.module("tile_fixtures"),
    );
    @import("world_services").addTests(
        b,
        suite(b, portable, "world-services"),
        services.path("."),
        services.module("world_services"),
    );

    const gtk = maps.gtkPrerequisite(b, target);
    const modules = if (gtk) |step| maps.gtkModules(b, b.path("hosts/gtk_support"), target, optimize, step) else null;
    todo.addGtk(b, root_mod, todo_app, gtk);
    maps.addSteps(b, compiler, .{
        .base = b.path("examples/maps"),
        .target = target,
        .optimize = optimize,
        .gtk = gtk,
        .modules = modules,
        .run = b.step("run-maps", "Open the interactive GTK 4 Portland Maps window"),
        .tests = b.step("test-maps", "Run the GTK 4 Maps unit tests (no display needed)"),
    });
    sheets.addSteps(b, .{
        .target = target,
        .optimize = optimize,
        .graph = graph.module("reactive_graph"),
        .c = if (modules) |m| m.c else null,
        .bridge = if (modules) |m| m.bridge else null,
        .core = suite(b, portable, "sheets-core"),
        .run = b.step("run-sheets", "Open Z-Kit Sheets in GTK 4"),
        .tests = b.step("test-sheets", "Build Sheets and run its tests (no display needed)"),
    });
}

fn suite(b: *std.Build, portable: *std.Build.Step, comptime name: []const u8) *std.Build.Step {
    const step = b.step("test-" ++ name, "Run portable " ++ name ++ " tests");
    portable.dependOn(step);
    return step;
}
