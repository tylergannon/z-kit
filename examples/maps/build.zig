const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseSafe });

    // Until packages/reactive_graph is merged, a stand-in with the same public
    // surface is used. `-Dgraph=../../packages/reactive_graph/src/root.zig` swaps it.
    const graph_root = b.option([]const u8, "graph", "Path to reactive_graph's root source file") orelse "src/interim_graph.zig";
    const graph = b.createModule(.{ .root_source_file = b.path(graph_root), .target = target, .optimize = optimize });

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
