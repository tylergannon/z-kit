const std = @import("std");
const B = std.Build;
const helpers = "../../../proofs/021-reactive-helpers/";

fn module(b: *B, path: []const u8, mode: std.builtin.OptimizeMode) *B.Module {
    return b.createModule(.{ .target = b.graph.host, .optimize = mode, .root_source_file = b.path(path) });
}

pub fn build(b: *B) void {
    const mode = b.standardOptimizeOption(.{});
    const gate = b.step("test", "Check both update strategies against a full scan");
    const domain = module(b, helpers ++ "domain.zig", mode);
    for ([_][]const u8{ "handles", "addresses" }) |name| {
        const lower = module(b, b.fmt(helpers ++ "{s}/lower.zig", .{name}), .Debug);
        const driver = module(b, helpers ++ "driver.zig", .Debug);
        driver.addImport("lower", lower);
        const tool = b.addExecutable(.{ .name = b.fmt("lower-{s}", .{name}), .root_module = driver });
        const generate = b.addRunArtifact(tool);
        generate.addFileArg(b.path(helpers ++ "tasks.zui.zig"));
        const out = generate.addOutputFileArg(b.fmt("{s}.zig", .{name}));
        const runtime = module(b, b.fmt(helpers ++ "{s}/runtime.zig", .{name}), mode);
        runtime.addImport("domain", domain);
        const app = b.createModule(.{ .target = b.graph.host, .optimize = mode, .root_source_file = out });
        app.addImport("domain", domain);
        app.addImport("runtime", runtime);
        const plain = module(b, helpers ++ "tasks.zui.zig", mode);
        plain.addImport("domain", domain);
        const bench = module(b, "bench.zig", mode);
        bench.addImport("app", app);
        bench.addImport("plain", plain);
        bench.addImport("domain", domain);
        b.installArtifact(b.addExecutable(.{ .name = name, .root_module = bench }));
        gate.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = bench })).step);
    }
}
