//! Standalone experiment. No dependency on the Z-Kit product build.
const std = @import("std");

pub fn build(b: *std.Build) void {
    const host = b.graph.host;
    const transformer = b.addExecutable(.{
        .name = "instrument",
        .root_module = b.createModule(.{
            .root_source_file = b.path("instrument.zig"),
            .target = host,
        }),
    });
    const generate = b.addRunArtifact(transformer);
    generate.addFileArg(b.path("badge.zui"));
    const output = generate.addOutputFileArg("badge.zig");

    // A long-lived compiler keeps its initial module path across watch updates.
    // The generator's output path changes with the input digest.
    const stage = b.addInstallFile(output, "badge.zig");
    b.step("generate", "Inspect the generated Zig in zig-out").dependOn(&stage.step);
    const badge = b.createModule(.{
        .root_source_file = .{ .relative = .{ .base = .install_prefix, .sub_path = "badge.zig" } },
        .target = host,
    });
    badge.addAnonymousImport("signals", .{
        .root_source_file = b.path("signals.zig"),
        .target = host,
    });

    const example = b.createModule(.{
        .root_source_file = b.path("example.zig"),
        .target = host,
    });
    example.addImport("badge", badge);
    const demo = b.addExecutable(.{ .name = "badge-demo", .root_module = example });
    demo.step.dependOn(&stage.step);
    const run = b.addRunArtifact(demo);
    run.has_side_effects = true;
    b.step("run", "Trace badge updates").dependOn(&run.step);

    const tests = b.addTest(.{ .root_module = example });
    tests.step.dependOn(&stage.step);
    const check = b.step("test", "Check the transform and generated component");
    check.dependOn(&b.addRunArtifact(tests).step);
    const compiler_tests = b.addTest(.{ .root_module = transformer.root_module });
    check.dependOn(&b.addRunArtifact(compiler_tests).step);
}
