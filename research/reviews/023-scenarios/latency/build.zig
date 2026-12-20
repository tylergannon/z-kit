const std = @import("std");
const B = std.Build;
const helpers = "../../../proofs/021-reactive-helpers/";
const owned = "../../../proofs/023-owned-text/";

fn module(b: *B, path: []const u8, mode: std.builtin.OptimizeMode) *B.Module {
    return b.createModule(.{ .target = b.graph.host, .optimize = mode, .root_source_file = b.path(path) });
}

pub fn build(b: *B) void {
    const mode = b.standardOptimizeOption(.{});
    const gate = b.step("test", "Check workloads with the testing allocator");
    const formulas = module(b, "formulas.zig", mode);
    b.installArtifact(b.addExecutable(.{ .name = "formulas", .root_module = formulas }));
    gate.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = formulas })).step);
    const domain = module(b, owned ++ "domain.zig", mode);
    const core = module(b, "../../../proofs/016-handles/store.zig", mode);
    const filter = "../authoring/filter.zui.zig";
    const plain = module(b, filter, mode);
    plain.addImport("domain", domain);
    for ([_][]const u8{ "handles", "addresses" }) |name| {
        const lower = module(b, b.fmt(helpers ++ "{s}/lower.zig", .{name}), .Debug);
        const driver = module(b, helpers ++ "driver.zig", .Debug);
        driver.addImport("lower", lower);
        const tool = b.addExecutable(.{ .name = b.fmt("lower-{s}", .{name}), .root_module = driver });
        const generate_view = b.addRunArtifact(tool);
        generate_view.addFileArg(b.path(filter));
        const view_out = generate_view.addOutputFileArg(b.fmt("filter-{s}.zig", .{name}));
        const view = b.createModule(.{ .target = b.graph.host, .optimize = mode, .root_source_file = view_out });
        const generate = b.addRunArtifact(tool);
        generate.addFileArg(b.path(owned ++ "edits.zui.zig"));
        const out = generate.addOutputFileArg(b.fmt("{s}.zig", .{name}));
        const runtime = module(b, b.fmt(helpers ++ "{s}/runtime.zig", .{name}), mode);
        runtime.addImport("domain", domain);
        const app = b.createModule(.{ .target = b.graph.host, .optimize = mode, .root_source_file = out });
        app.addImport("domain", domain);
        app.addImport("runtime", runtime);
        view.addImport("domain", domain);
        view.addImport("runtime", runtime);
        for ([_][]const u8{ "graph", "incremental" }) |program| {
            const graph = module(b, b.fmt("{s}.zig", .{program}), mode);
            graph.addImport("domain", domain);
            graph.addImport("core", core);
            graph.addImport("view", view);
            graph.addImport("plain", plain);
            b.installArtifact(b.addExecutable(.{ .name = b.fmt("{s}-{s}", .{ program, name }), .root_module = graph }));
            gate.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = graph })).step);
        }
        const host = module(b, owned ++ "host.zig", mode);
        host.addImport("domain", domain);
        host.addImport("app", app);
        const bench = module(b, "bench.zig", mode);
        bench.addImport("host", host);
        bench.addImport("domain", domain);
        b.installArtifact(b.addExecutable(.{ .name = name, .root_module = bench }));
        gate.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = bench })).step);
    }
}
