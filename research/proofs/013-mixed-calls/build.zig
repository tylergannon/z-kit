const std = @import("std");
const B = std.Build;

fn source(b: *B, path: []const u8) *B.Module {
    return b.createModule(.{ .target = b.graph.host, .root_source_file = b.path(path) });
}
pub fn build(b: *B) void {
    const tool = source(b, "lower.zig");
    const gen = b.addExecutable(.{ .name = "specialize", .root_module = tool });
    const d = source(b, "domain.zig");
    const access = source(b, "access.zig");
    const runtime = source(b, "../011-observed-writes/runtime.zig");
    runtime.addImport("domain", d);
    const raw = source(b, "mixed.ui.zig");
    raw.addImport("domain", d);
    raw.addImport("ui", source(b, "ui.zig"));
    const suite = source(b, "tests.zig");
    suite.addImport("raw", raw);
    suite.addImport("domain", d);
    suite.addImport("runtime", runtime);
    for ([_][]const u8{ "concrete", "generic" }) |mode| {
        const run = b.addRunArtifact(gen);
        run.addArg(mode);
        run.addFileArg(b.path("mixed.ui.zig"));
        const name = b.fmt("{s}.zig", .{mode});
        const out = run.addOutputFileArg(name);
        b.getInstallStep().dependOn(&b.addInstallFile(out, name).step);
        const m = b.createModule(.{ .target = b.graph.host, .root_source_file = out });
        m.addImport("domain", d);
        m.addImport("access", access);
        m.addImport("runtime", runtime);
        suite.addImport(mode, m);
    }
    const test_step = b.step("test", "Check both compilers against raw Zig");
    for ([_]*B.Module{ suite, tool }) |m| test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = m })).step);
}
