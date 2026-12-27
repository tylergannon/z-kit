const std = @import("std");

pub fn build(b: *std.Build) void {
    const services = b.addModule("world_services", .{
        .root_source_file = b.path("src/root.zig"),
        .target = b.standardTargetOptions(.{}),
        .optimize = b.standardOptimizeOption(.{}),
    });
    const fixtures = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = services.resolved_target,
        .optimize = services.optimize,
    });
    fixtures.addImport("world_services", services);
    for ([_][]const u8{
        "photon_tokyo",           "photon_shibuya",        "photon_austin_reverse",
        "osrm_paris",             "osrm_paris_walk",       "osrm_paris_cycle",
        "osrm_paris_multistop",   "osrm_no_route",         "overpass_paris",
        "overpass_austin_nearby", "photon_paris_bakeries", "photon_tokyo_cafes",
    }) |fixture| {
        fixtures.addAnonymousImport(fixture, .{
            .root_source_file = b.path(b.fmt("testdata/{s}.json", .{fixture})),
        });
    }
    const test_step = b.step("test", "Run world services tests without network access");
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = services })).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = fixtures })).step);
}
