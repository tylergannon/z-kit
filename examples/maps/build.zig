const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseSafe });

    const graph = b.dependency("reactive_graph", .{ .target = target, .optimize = optimize }).module("reactive_graph");

    // One `reactive_graph` module for the app and for the stores package: both ask
    // for the same package with the same options, so the build hands back one instance.
    const stores = b.dependency("reactive_stores", .{ .target = target, .optimize = optimize }).module("reactive_stores");
    const routing = b.dependency("maps_routing", .{ .target = target, .optimize = optimize }).module("maps_routing");

    const gtk = b.addTranslateC(.{
        .root_source_file = b.path("src/gtk.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    gtk.linkSystemLibrary("gtk4", .{ .use_pkg_config = .yes });

    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    exe_mod.addImport("c", gtk.createModule());
    exe_mod.addImport("reactive_graph", graph);
    exe_mod.addImport("reactive_stores", stores);
    exe_mod.addImport("maps_routing", routing);
    exe_mod.addAnonymousImport("portland.zkmap", .{ .root_source_file = b.path("data/portland.zkmap") });
    exe_mod.linkSystemLibrary("gtk4", .{ .use_pkg_config = .yes });

    const exe = b.addExecutable(.{ .name = "z-kit-maps", .root_module = exe_mod });
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    run.has_side_effects = true;
    b.step("run", "Open the Maps window").dependOn(&run.step);

    const tests = b.addTest(.{ .root_module = exe_mod });
    b.step("test", "Run the Maps unit tests (no display needed)").dependOn(&b.addRunArtifact(tests).step);
}
