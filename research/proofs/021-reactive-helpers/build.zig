const std = @import("std");
const B = std.Build;
const Strategy = enum { handles, addresses };

fn module(b: *B, path: []const u8, mode: std.builtin.OptimizeMode) *B.Module {
    return b.createModule(.{ .target = b.graph.host, .optimize = mode, .root_source_file = b.path(path) });
}

pub fn build(b: *B) void {
    const mode = b.standardOptimizeOption(.{});
    const choice = b.option(Strategy, "reactivity", "Run just one implementation");
    const gate = b.step("test", "Compare generated code to ordinary Zig");
    const bench = b.step("bench", "Time edits and reads with a counting observer (use -Doptimize=fast)");
    var previous: ?*B.Step = null;
    const domain = module(b, "domain.zig", mode);
    const plain = module(b, "tasks.zui.zig", mode);
    plain.addImport("domain", domain);
    for ([_]Strategy{ .handles, .addresses }) |strategy| {
        if (choice != null and choice.? != strategy) continue;
        const name = @tagName(strategy);
        const lower = module(b, b.fmt("{s}/lower.zig", .{name}), .Debug);
        const driver = module(b, "driver.zig", .Debug);
        driver.addImport("lower", lower);
        const tool = b.addExecutable(.{ .name = b.fmt("lower-{s}", .{name}), .root_module = driver });
        b.installArtifact(tool);
        const generate = b.addRunArtifact(tool);
        generate.addFileArg(b.path("tasks.zui.zig"));
        const filename = b.fmt("{s}.zig", .{name});
        const out = generate.addOutputFileArg(filename);
        b.getInstallStep().dependOn(&b.addInstallFile(out, filename).step);
        const runtime = module(b, b.fmt("{s}/runtime.zig", .{name}), mode);
        runtime.addImport("domain", domain);
        const app = b.createModule(.{ .target = b.graph.host, .optimize = mode, .root_source_file = out });
        app.addImport("domain", domain);
        app.addImport("runtime", runtime);
        const timing = module(b, "bench.zig", mode);
        timing.addImport("domain", domain);
        timing.addImport("app", app);
        const run = b.addRunArtifact(b.addExecutable(.{ .name = b.fmt("bench-{s}", .{name}), .root_module = timing }));
        run.addArg(name);
        if (previous) |step| run.step.dependOn(step);
        previous = &run.step;
        bench.dependOn(&run.step);

        const suite = module(b, "tests.zig", mode);
        suite.addImport("domain", domain);
        suite.addImport("app", app);
        suite.addImport("plain", plain);
        suite.addImport("lower", lower);
        for ([_]*B.Module{ suite, lower, runtime }) |m| {
            const test_bin = b.addTest(.{ .root_module = m });
            gate.dependOn(&b.addRunArtifact(test_bin).step);
        }
    }
}
