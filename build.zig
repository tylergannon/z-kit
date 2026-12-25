const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const root_mod = b.addModule("z_kit", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    const portable = b.step("test", "Run portable Z-Kit tests without GTK");
    const document_tests = b.createModule(.{
        .root_source_file = b.path("tests/native/document.zig"),
        .target = target,
        .optimize = optimize,
    });
    const todo_app = b.createModule(.{
        .root_source_file = b.path("examples/todo/app.zig"),
        .target = target,
        .optimize = optimize,
    });
    todo_app.addImport("z_kit", root_mod);
    document_tests.addImport("z_kit", root_mod);
    document_tests.addImport("todo", todo_app);
    portable.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = document_tests })).step);

    const wrong_type = b.createModule(.{
        .root_source_file = b.path("tests/compile_errors/attribute_type.zig"),
        .target = target,
        .optimize = optimize,
    });
    wrong_type.addImport("z_kit", root_mod);
    const negative = b.addObject(.{ .name = "wrong-attribute-type", .root_module = wrong_type });
    negative.expect_errors = .{ .contains = "expected type 'bool', found 'i32'" };
    portable.dependOn(&negative.step);

    const abi = b.createModule(.{ .target = target, .optimize = optimize });
    abi.addIncludePath(b.path("include"));
    abi.addCSourceFile(.{ .file = b.path("tests/native/abi.c"), .flags = &.{ "-std=c11", "-ffreestanding", "-Wall", "-Wextra", "-Werror" } });
    portable.dependOn(&b.addObject(.{ .name = "zvelte-abi", .root_module = abi }).step);

    // Portable standalone Leptos reactive packages, Portland router, and worldwide OSM packages.
    const reactive_graph = b.dependency("reactive_graph", .{ .target = target, .optimize = optimize }).module("reactive_graph");
    const reactive_stores = b.dependency("reactive_stores", .{ .target = target, .optimize = optimize }).module("reactive_stores");
    const maps_routing = b.dependency("maps_routing", .{ .target = target, .optimize = optimize }).module("maps_routing");
    const world_tiles = b.dependency("world_tiles", .{ .target = target, .optimize = optimize }).module("world_tiles");
    const world_services = b.dependency("world_services", .{ .target = target, .optimize = optimize }).module("world_services");

    portable.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = reactive_graph })).step);
    portable.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = reactive_stores })).step);
    const invalid_store_opt = b.addObject(.{
        .name = "invalid-store-option",
        .root_module = b.createModule(.{
            .root_source_file = b.path("packages/reactive_stores/src/invalid_option.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "reactive_stores", .module = reactive_stores }},
        }),
    });
    invalid_store_opt.expect_errors = .{ .contains = "unknown store option skipp" };
    portable.dependOn(&invalid_store_opt.step);

    portable.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = maps_routing })).step);
    const routing_portland = b.createModule(.{
        .root_source_file = b.path("packages/maps_routing/src/portland_test.zig"),
        .target = target,
        .optimize = optimize,
    });
    routing_portland.addImport("maps_routing", maps_routing);
    portable.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = routing_portland })).step);
    const routing_drawing = b.createModule(.{
        .root_source_file = b.path("packages/maps_routing/src/drawing_test.zig"),
        .target = target,
        .optimize = optimize,
    });
    routing_drawing.addImport("maps_routing", maps_routing);
    routing_drawing.addAnonymousImport("portland.zkmap", .{ .root_source_file = b.path("examples/maps/data/portland.zkmap") });
    portable.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = routing_drawing })).step);

    const world_tiles_tests = b.createModule(.{
        .root_source_file = b.path("packages/world_tiles/src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    for ([_][]const u8{ "world", "tokyo", "paris", "portland" }) |name| {
        const file = b.fmt("{s}.pbf", .{name});
        world_tiles_tests.addAnonymousImport(file, .{
            .root_source_file = b.path(b.fmt("packages/world_tiles/testdata/{s}", .{file})),
        });
    }
    portable.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = world_tiles_tests })).step);

    portable.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = world_services })).step);
    const world_services_fixtures = b.createModule(.{
        .root_source_file = b.path("packages/world_services/src/tests.zig"),
        .target = target,
        .optimize = optimize,
    });
    world_services_fixtures.addImport("world_services", world_services);
    for ([_][]const u8{
        "photon_tokyo",           "photon_shibuya",        "photon_austin_reverse",
        "osrm_paris",             "osrm_paris_walk",       "osrm_paris_cycle",
        "osrm_paris_multistop",   "osrm_no_route",         "overpass_paris",
        "overpass_austin_nearby", "photon_paris_bakeries", "photon_tokyo_cafes",
    }) |fixture| {
        world_services_fixtures.addAnonymousImport(fixture, .{
            .root_source_file = b.path(b.fmt("packages/world_services/testdata/{s}.json", .{fixture})),
        });
    }
    portable.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = world_services_fixtures })).step);

    const run = b.step("run-todo", "Open the interactive GTK 4 todo window");
    const run_maps = b.step("run-maps", "Open the interactive GTK 4 Portland Maps window");
    const maps_tests = b.step("test-maps", "Run the GTK 4 Maps unit tests (no display needed)");
    const gtk_tests = b.step("test-gtk", "Inspect GTK widgets and storage on the current display");
    const keys = b.step("test-gtk-keys", "Drive both GTK editor moves with real Wayland keys in private Sway");
    if (target.result.os.tag != .linux or b.graph.host.result.os.tag != .linux) {
        const missing = b.addFail("GTK targets require Linux and GTK 4 development files (pkg-config gtk4)");
        run.dependOn(&missing.step);
        run_maps.dependOn(&missing.step);
        maps_tests.dependOn(&missing.step);
        keys.dependOn(&missing.step);
        gtk_tests.dependOn(&missing.step);
        return;
    }

    const native = b.createModule(.{
        .root_source_file = b.path("examples/todo/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    native.addImport("z_kit", root_mod);
    native.addImport("todo", todo_app);
    native.addIncludePath(b.path("include"));
    native.addCSourceFile(.{ .file = b.path("hosts/gtk/host.c"), .flags = &.{ "-std=c11", "-Wall", "-Wextra", "-Werror" } });
    native.linkSystemLibrary("gtk4", .{ .use_pkg_config = .yes });
    const pkg_config = b.graph.environ_map.get("PKG_CONFIG") orelse "pkg-config";
    const require_gtk = b.addSystemCommand(&.{ pkg_config, "--exists", "--print-errors", "gtk4" });
    const todo = b.addExecutable(.{ .name = "z-kit-todo", .root_module = native });
    todo.step.dependOn(&require_gtk.step);
    b.installArtifact(todo);
    const execute = b.addRunArtifact(todo);
    execute.has_side_effects = true;
    run.dependOn(&execute.step);

    const test_module = b.createModule(.{
        .root_source_file = b.path("tests/gtk/native.zig"),
        .target = target,
        .optimize = optimize,
    });
    test_module.addImport("desktop", native);
    test_module.addImport("z_kit", root_mod);
    const native_tests = b.addTest(.{ .root_module = test_module });
    native_tests.step.dependOn(&require_gtk.step);
    // Inherit the current display environment. The private Sway driver makes warnings fatal.
    const inspect = b.addRunArtifact(native_tests);
    inspect.has_side_effects = true;
    gtk_tests.dependOn(&inspect.step);

    const key_module = b.createModule(.{
        .root_source_file = b.path("tests/gtk/keyboard.zig"),
        .target = target,
        .optimize = optimize,
    });
    key_module.addImport("desktop", native);
    key_module.addImport("z_kit", root_mod);
    const key_probe = b.addExecutable(.{ .name = "z-kit-todo-keys", .root_module = key_module });
    key_probe.step.dependOn(&require_gtk.step);
    const keyboard = b.addSystemCommand(&.{"python3"});
    keyboard.addFileArg(b.path("tests/gtk/keyboard.py"));
    keyboard.addArtifactArg(key_probe);
    if (b.option([]const u8, "keyboard-move", "Run only focused, neighbor, cross, or undo")) |mode| keyboard.addArg(mode);
    keyboard.has_side_effects = true;
    keys.dependOn(&keyboard.step);

    const maps_gtk = b.addTranslateC(.{
        .root_source_file = b.path("examples/maps/src/gtk.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    maps_gtk.linkSystemLibrary("gtk4", .{ .use_pkg_config = .yes });

    const maps_mod = b.createModule(.{
        .root_source_file = b.path("examples/maps/src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    maps_mod.addImport("c", maps_gtk.createModule());
    maps_mod.addImport("reactive_graph", reactive_graph);
    maps_mod.addImport("reactive_stores", reactive_stores);
    maps_mod.addImport("maps_routing", maps_routing);
    maps_mod.addImport("world_tiles", world_tiles);
    maps_mod.addImport("world_services", world_services);
    maps_mod.addAnonymousImport("portland.zkmap", .{ .root_source_file = b.path("examples/maps/data/portland.zkmap") });
    maps_mod.addAnonymousImport("planet.pbf", .{ .root_source_file = b.path("examples/maps/data/planet.pbf") });
    for ([_][]const u8{ "world", "tokyo", "paris", "portland" }) |name| {
        const file = b.fmt("{s}.pbf", .{name});
        maps_mod.addAnonymousImport(file, .{ .root_source_file = b.path(b.fmt("packages/world_tiles/testdata/{s}", .{file})) });
    }
    maps_mod.linkSystemLibrary("gtk4", .{ .use_pkg_config = .yes });

    const maps_exe = b.addExecutable(.{ .name = "z-kit-maps", .root_module = maps_mod });
    maps_exe.step.dependOn(&require_gtk.step);
    b.installArtifact(maps_exe);
    const run_maps_cmd = b.addRunArtifact(maps_exe);
    run_maps_cmd.has_side_effects = true;
    run_maps.dependOn(&run_maps_cmd.step);

    const maps_unit = b.addTest(.{ .root_module = maps_mod });
    maps_unit.step.dependOn(&require_gtk.step);
    maps_tests.dependOn(&maps_exe.step);
    maps_tests.dependOn(&b.addRunArtifact(maps_unit).step);
}
