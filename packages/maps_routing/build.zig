const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const router = b.addModule("maps_routing", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    router.addAnonymousImport("portland.zkroute", .{ .root_source_file = b.path("data/portland.zkroute") });
    const step = b.step("test", "Run routing tests");
    step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = router })).step);

    const real_streets = b.createModule(.{
        .root_source_file = b.path("src/portland_test.zig"),
        .target = target,
        .optimize = optimize,
    });
    real_streets.addImport("maps_routing", router);
    step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = real_streets })).step);

    // Keep the Portland fixture in Maps. A package archive can still run unit tests.
    const default_fixture = "../../examples/maps/data/portland.zkmap";
    const fixture = if (b.option([]const u8, "fixture", "Path to a Portland drawing fixture (ZKMAP01 or ZKMAP02)")) |path|
        b.graph.cwdRelativePath(path)
    else blk: {
        const file = b.root.openFile(b.graph.io, default_fixture, .{}) catch return;
        file.close(b.graph.io);
        break :blk b.path(default_fixture);
    };
    const integration = b.createModule(.{
        .root_source_file = b.path("src/drawing_test.zig"),
        .target = target,
        .optimize = optimize,
    });
    integration.addImport("maps_routing", router);
    integration.addAnonymousImport("portland.zkmap", .{ .root_source_file = fixture });
    step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = integration })).step);
}
