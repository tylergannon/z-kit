const std = @import("std");
const B = std.Build;
const Strategy = enum { handles, addresses };

fn module(b: *B, path: []const u8, mode: std.builtin.OptimizeMode) *B.Module {
    return b.createModule(.{ .target = b.graph.host, .optimize = mode, .root_source_file = b.path(path) });
}

pub fn build(b: *B) void {
    const mode = b.standardOptimizeOption(.{});
    const choice = b.option(Strategy, "reactivity", "Run just one implementation");
    const gate = b.step("test", "Run owned text and lifetime tests");
    const domain = module(b, "domain.zig", mode);
    const plain = module(b, "edits.zui.zig", mode);
    plain.addImport("domain", domain);
    for ([_]Strategy{ .handles, .addresses }) |strategy| {
        if (choice != null and choice.? != strategy) continue;
        const name = @tagName(strategy);
        const source = "../021-reactive-helpers/";
        const lower = module(b, b.fmt(source ++ "{s}/lower.zig", .{name}), .Debug);
        const driver = module(b, source ++ "driver.zig", .Debug);
        driver.addImport("lower", lower);
        const tool = b.addExecutable(.{ .name = b.fmt("lower-{s}", .{name}), .root_module = driver });
        const generate = b.addRunArtifact(tool);
        generate.addFileArg(b.path("edits.zui.zig"));
        const filename = b.fmt("{s}.zig", .{name});
        const out = generate.addOutputFileArg(filename);
        b.getInstallStep().dependOn(&b.addInstallFile(out, filename).step);
        const runtime = module(b, b.fmt(source ++ "{s}/runtime.zig", .{name}), mode);
        runtime.addImport("domain", domain);
        const app = b.createModule(.{ .target = b.graph.host, .optimize = mode, .root_source_file = out });
        app.addImport("domain", domain);
        app.addImport("runtime", runtime);
        const suite = module(b, "tests.zig", mode);
        suite.addImport("domain", domain);
        suite.addImport("app", app);
        suite.addImport("plain", plain);
        suite.addImport("lower", lower);
        gate.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = suite })).step);
    }
}
