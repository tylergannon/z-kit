const std = @import("std");

pub fn build(b: *std.Build) void {
    const module = b.addModule("world_tiles", .{
        .root_source_file = b.path("src/root.zig"),
        .target = b.standardTargetOptions(.{}),
        .optimize = b.standardOptimizeOption(.{}),
    });
    const fixtures = b.addModule("tile_fixtures", .{
        .root_source_file = b.path("testdata/fixtures.zig"),
    });
    addTests(b, b.step("test", "Run offline tile tests"), b.path("."), module, fixtures);
}

pub fn addTests(
    b: *std.Build,
    gate: *std.Build.Step,
    base: std.Build.LazyPath,
    tiles: *std.Build.Module,
    fixtures: *std.Build.Module,
) void {
    // Keep the fixture import off the public world_tiles module.
    const tests = b.createModule(.{
        .root_source_file = base.path(b, "src/root.zig"),
        .target = tiles.resolved_target,
        .optimize = tiles.optimize,
    });
    tests.addImport("tile_fixtures", fixtures);
    gate.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = tests })).step);
}
