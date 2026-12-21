const std = @import("std");
const B = std.Build;
const helpers = "../021-reactive-helpers/";

fn source(b: *B, path: B.LazyPath) *B.Module {
    return b.createModule(.{ .root_source_file = path, .target = b.graph.host });
}

// Opt in per build input. Ordinary dependencies stay in Zig's build graph.
fn input(b: *B, path: []const u8, name: []const u8, compiler: *B.Module) *B.Module {
    const driver = if (std.mem.endsWith(u8, path, ".zui.zig")) module: {
        const tool = source(b, b.path(helpers ++ "driver.zig"));
        tool.addImport("lower", compiler);
        break :module tool;
    } else if (std.mem.endsWith(u8, path, ".zui"))
        compiler
    else
        return source(b, b.path(path));

    const tool = b.addExecutable(.{ .name = b.fmt("lower-{s}", .{std.fs.path.stem(name)}), .root_module = driver });
    const generate = b.addRunArtifact(tool);
    generate.addFileArg(b.path(path));
    const output = generate.addOutputFileArg(name);
    b.getInstallStep().dependOn(&b.addInstallFile(output, name).step);
    return source(b, output);
}

pub fn build(b: *B) void {
    const compiler = source(b, b.path("compile.zig"));
    const gate = b.step("test", "Check components and transformed Zig modules");
    const tests = source(b, b.path("tests.zig"));
    tests.addImport("component", input(b, "Counts.zui", "Counts.zig", compiler));
    for ([_]*B.Module{ compiler, tests }) |m| {
        gate.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = m })).step);
    }

    // Reuse Q021's real transforms and differential tests. The component
    // remains a full-recomputation control, independent of either backend.
    const path = helpers ++ "tasks.zui.zig";
    const plain = source(b, b.path(path));
    const domain = input(b, helpers ++ "domain.zig", "domain.zig", compiler);
    plain.addImport("domain", domain);
    inline for (.{ "handles", "addresses" }) |strategy| {
        const lower = source(b, b.path(helpers ++ strategy ++ "/lower.zig"));
        const runtime = source(b, b.path(helpers ++ strategy ++ "/runtime.zig"));
        runtime.addImport("domain", domain);
        const app = input(b, path, "tasks-" ++ strategy ++ ".zig", lower);
        app.addImport("domain", domain);
        app.addImport("runtime", runtime);
        const suite = source(b, b.path(helpers ++ "tests.zig"));
        suite.addImport("domain", domain);
        suite.addImport("plain", plain);
        suite.addImport("app", app);
        suite.addImport("lower", lower);
        gate.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = suite })).step);
    }
}
