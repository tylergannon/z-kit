const std = @import("std");

pub fn build(b: *std.Build) void {
    const host = b.graph.host;
    const tool = b.addExecutable(.{
        .name = "check-helper",
        .root_module = b.createModule(.{ .root_source_file = b.path("check.zig"), .target = host }),
    });
    const generate = b.addRunArtifact(tool);
    generate.addFileArg(b.path("domain.zig"));
    const output = generate.addOutputFileArg("values.zig");
    b.step("generate", "Inspect value functions").dependOn(&b.addInstallFile(output, "values.zig").step);

    const list = b.createModule(.{
        .root_source_file = b.path("../004-list-identity/model.zig"),
        .target = host,
    });
    const root = b.createModule(.{ .root_source_file = b.path("tests.zig"), .target = host });
    root.addImport("list", list);
    root.addAnonymousImport("boundary", .{
        .root_source_file = b.path("../003-mutator-escape/proof.zig"),
        .target = host,
    });
    const values = b.createModule(.{ .root_source_file = output, .target = host });
    values.addImport("list", list);
    root.addImport("values", values);
    const step = b.step("test", "Compare helpers and reject escapes");
    const original = b.addTest(.{ .root_module = root });
    const grammar = b.addTest(.{ .root_module = tool.root_module });
    step.dependOn(&b.addRunArtifact(original).step);
    step.dependOn(&b.addRunArtifact(grammar).step);
}
