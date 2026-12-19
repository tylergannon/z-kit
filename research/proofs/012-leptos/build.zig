const std = @import("std");
const B = std.Build;
fn module(b: *B, path: []const u8) *B.Module {
    return b.createModule(.{ .root_source_file = b.path(path), .target = b.graph.host });
}
pub fn build(b: *B) void {
    const tool = module(b, "../011-observed-writes/lower.zig");
    const gen = b.addRunArtifact(b.addExecutable(.{ .name = "instrument", .root_module = tool }));
    gen.addFileArg(b.path("inspect.ui.zig"));
    const output = gen.addOutputFileArg("inspect.zig");
    b.getInstallStep().dependOn(&b.addInstallFile(output, "inspect.zig").step);
    const domain = module(b, "domain.zig");
    const original = module(b, "inspect.ui.zig");
    const runtime = module(b, "../011-observed-writes/runtime.zig");
    const generated = b.createModule(.{ .root_source_file = output, .target = b.graph.host });
    for ([_]*B.Module{ original, runtime, generated }) |m| m.addImport("domain", domain);
    generated.addImport("runtime", runtime);
    const suite = module(b, "tests.zig");
    suite.addImport("original", original);
    suite.addImport("generated", generated);
    suite.addImport("runtime", runtime);
    suite.addImport("domain", domain);
    const tests = b.addRunArtifact(b.addTest(.{ .root_module = suite }));
    b.step("test", "Exercise retained and list-scoped subscriptions").dependOn(&tests.step);
}
