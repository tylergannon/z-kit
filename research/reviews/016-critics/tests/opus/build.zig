const std = @import("std");
pub fn build(b: *std.Build) void {
    const opt = b.standardOptimizeOption(.{});
    const store = b.createModule(.{ .target = b.graph.host, .root_source_file = b.path("../research/proofs/016-handles/store.zig"), .optimize = opt });
    const t = b.createModule(.{ .target = b.graph.host, .root_source_file = b.path("breaks.zig"), .optimize = opt });
    t.addImport("store", store);
    const step = b.step("test", "breaks");
    step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = t })).step);
    const bm = b.createModule(.{ .target = b.graph.host, .root_source_file = b.path("batch.zig"), .optimize = .ReleaseFast });
    bm.addImport("store", b.createModule(.{ .target = b.graph.host, .root_source_file = b.path("../research/proofs/016-handles/store.zig"), .optimize = .ReleaseFast }));
    const run = b.addRunArtifact(b.addExecutable(.{ .name = "batch", .root_module = bm }));
    b.step("batch", "batch append cost").dependOn(&run.step);
}
