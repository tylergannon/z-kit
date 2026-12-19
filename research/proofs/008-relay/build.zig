//! Relay is an isolated research consumer. Both compilers are host tools.
const std = @import("std");
const Build = std.Build;

const Generated = struct { module: *Build.Module, install: *Build.Step };

fn generate(b: *Build, tool: []const u8, source: []const u8, name: []const u8) Generated {
    const exe = b.addExecutable(.{
        .name = b.fmt("generate-{s}", .{name}),
        .root_module = module(b, tool),
    });
    const run = b.addRunArtifact(exe);
    run.addFileArg(b.path(source));
    const path = b.fmt("generated/{s}.zig", .{name});
    const install = b.addInstallFile(run.addOutputFileArg("result.zig"), path);
    return .{
        .module = b.createModule(.{
            .root_source_file = .{ .relative = .{ .base = .install_prefix, .sub_path = path } },
            .target = b.graph.host,
        }),
        .install = &install.step,
    };
}

fn module(b: *Build, path: []const u8) *Build.Module {
    return b.createModule(.{ .root_source_file = b.path(path), .target = b.graph.host });
}

pub fn build(b: *Build) void {
    const values = generate(b, "../007-checked-helper/check.zig", "actions.zig", "values");
    const ui = generate(b, "../006-compiled-list/lower.zig", "relay.zui", "component");
    const generated = b.step("generate", "Inspect the compiler output in zig-out/generated");
    generated.dependOn(values.install);
    generated.dependOn(ui.install);

    const list = module(b, "../004-list-identity/model.zig");
    values.module.addImport("list", list);
    const base = module(b, "../006-compiled-list/bridge.zig");
    base.addImport("list", list);
    base.addImport("replacement", module(b, "../003-mutator-escape/proof.zig"));
    const bridge = module(b, "bridge.zig");
    bridge.addImport("base", base);
    bridge.addImport("values", values.module);
    ui.module.addImport("bridge", bridge);
    const frame = module(b, "frame.zig");
    const app = module(b, "app.zig");
    app.addImport("frame", frame);
    app.addImport("list", list);
    app.addImport("ui", ui.module);

    const trace_mod = module(b, "trace.zig");
    trace_mod.addImport("app", app);
    const trace = b.addExecutable(.{ .name = "relay-trace", .root_module = trace_mod });
    trace.step.dependOn(generated);
    const show = b.addRunArtifact(trace);
    show.addArg("--trace");
    show.addPassthruArgs();
    show.has_side_effects = true;
    b.step("trace", "Run the recording host on an action string").dependOn(&show.step);

    const test_step = b.step("test", "Run the component tests and independent oracle");
    const suite = module(b, "tests.zig");
    suite.addImport("app", app);
    suite.addImport("frame", frame);
    suite.addImport("values", values.module);
    suite.addImport("list", list);
    const tests = b.addTest(.{ .root_module = suite });
    tests.step.dependOn(generated);
    test_step.dependOn(&b.addRunArtifact(tests).step);
    const oracle = b.addSystemCommand(&.{"python3"});
    oracle.addFileArg(b.path("oracle.py"));
    oracle.addArtifactArg(trace);
    oracle.has_side_effects = true;
    test_step.dependOn(&oracle.step);

    const native = module(b, "main.zig");
    native.addImport("app", app);
    native.addImport("frame", frame);
    const surface = module(b, "surface.zig");
    surface.addImport("frame", frame);
    native.addImport("surface", surface);
    suite.addImport("surface", surface);
    native.link_libc = true;
    native.linkSystemLibrary("sdl3", .{ .use_pkg_config = .force });
    native.linkSystemLibrary("cairo", .{ .use_pkg_config = .force });
    native.linkSystemLibrary("m", .{});
    native.addCSourceFiles(.{ .files = &.{ "host.c", "paint.c" }, .flags = &.{ "-std=c11", "-Wall", "-Wextra", "-Werror" } });
    const exe = b.addExecutable(.{ .name = "relay", .root_module = native });
    exe.step.dependOn(generated);
    b.installArtifact(exe);
    const smoke = b.addSystemCommand(&.{"python3"});
    smoke.addFileArg(b.path("smoke.py"));
    smoke.addArtifactArg(exe);
    smoke.has_side_effects = true;
    b.step("smoke", "Replay SDL input and verify the native pixels").dependOn(&smoke.step);
    const run = b.addRunArtifact(exe);
    run.has_side_effects = true;
    run.addPassthruArgs();
    b.step("run", "Open Relay in a native window").dependOn(&run.step);
}
