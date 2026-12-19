//! Research only. Run the compiler probe outside the product build.
const std = @import("std");

pub fn build(b: *std.Build) void {
    const run = b.addSystemCommand(&.{"python3"});
    run.addFileArg(b.path("measure.py"));
    run.addArg(b.graph.zig_exe);
    run.has_side_effects = true;
    const step = b.step("test", "Measure and validate semantic work per edit");
    step.dependOn(&run.step);
    const root = b.createModule(.{ .root_source_file = b.path("conditional.zig"), .target = b.graph.host });
    root.addAnonymousImport("signals", .{
        .root_source_file = b.path("../001-reactive-zig/signals.zig"),
        .target = b.graph.host,
    });
    const check = b.addTest(.{ .root_module = root });
    step.dependOn(&b.addRunArtifact(check).step);
}
