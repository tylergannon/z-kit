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
    addTests(b, b.step("test", "Run routing tests"), b.path("."), router, drawingFixture(b));
}

// The drawing lives in Maps and may be absent from a standalone package archive.
fn drawingFixture(b: *std.Build) ?std.Build.LazyPath {
    if (b.option([]const u8, "fixture", "Path to a Portland drawing fixture (ZKMAP01 or ZKMAP02)")) |path|
        return b.graph.cwdRelativePath(path);
    const path = "../../examples/maps/data/portland.zkmap";
    const file = b.root.openFile(b.graph.io, path, .{}) catch return null;
    file.close(b.graph.io);
    return b.path(path);
}

pub fn addTests(
    b: *std.Build,
    gate: *std.Build.Step,
    base: std.Build.LazyPath,
    router: *std.Build.Module,
    fixture: ?std.Build.LazyPath,
) void {
    gate.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = router })).step);

    const real_streets = b.createModule(.{
        .root_source_file = base.path(b, "src/portland_test.zig"),
        .target = router.resolved_target,
        .optimize = router.optimize,
    });
    real_streets.addImport("maps_routing", router);
    gate.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = real_streets })).step);

    const drawing = fixture orelse return;
    const integration = b.createModule(.{
        .root_source_file = base.path(b, "src/drawing_test.zig"),
        .target = router.resolved_target,
        .optimize = router.optimize,
    });
    integration.addImport("maps_routing", router);
    integration.addAnonymousImport("portland.zkmap", .{ .root_source_file = drawing });
    gate.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = integration })).step);
}
