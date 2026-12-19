const std = @import("std");
const B = std.Build;
fn module(b: *B, name: []const u8) *B.Module {
    return b.createModule(.{ .root_source_file = b.path(name), .target = b.graph.host });
}
pub fn build(b: *B) void {
    const tool = module(b, "lower.zig");
    const gen = b.addRunArtifact(b.addExecutable(.{ .name = "instrument", .root_module = tool }));
    gen.addFileArg(b.path("board.ui.zig"));
    const output = gen.addOutputFileArg("board.zig");
    b.getInstallStep().dependOn(&b.addInstallFile(output, "board.zig").step);
    const d = module(b, "domain.zig");
    const original = module(b, "board.ui.zig");
    const runtime = module(b, "runtime.zig");
    const generated = b.createModule(.{ .root_source_file = output, .target = b.graph.host });
    for ([_]*B.Module{ original, runtime, generated }) |m| m.addImport("domain", d);
    generated.addImport("runtime", runtime);
    const scale = b.createModule(.{ .target = b.graph.host, .root_source_file = b.path("scale.zig"), .optimize = .fast });
    scale.addImport("original", original);
    scale.addImport("generated", generated);
    scale.addImport("runtime", runtime);
    const run = b.addRunArtifact(b.addExecutable(.{ .name = "scale", .root_module = scale }));
    run.has_side_effects = true;
    b.step("compare", "Check sparse and high-fanout writes").dependOn(&run.step);
    const suite = module(b, "tests.zig");
    suite.addImport("original", original);
    suite.addImport("generated", generated);
    suite.addImport("runtime", runtime);
    suite.addImport("domain", d);
    const test_step = b.step("test", "Verify diagnostics, invalidation and differential behavior");
    for ([_]*B.Module{ tool, suite }) |m| test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = m })).step);
}
