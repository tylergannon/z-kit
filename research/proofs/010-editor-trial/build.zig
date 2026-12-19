const std = @import("std");
const B = std.Build;

fn source(b: *B, path: []const u8) *B.Module {
    return b.createModule(.{ .root_source_file = b.path(path), .target = b.graph.host });
}

fn observed(b: *B, tool: *B.Step.Compile, input: []const u8, name: []const u8, domain: *B.Module) *B.Module {
    const run = b.addRunArtifact(tool);
    run.addFileArg(b.path(input));
    const file = b.fmt("{s}.zig", .{name});
    const output = run.addOutputFileArg(file);
    const stage = b.addInstallFile(output, file);
    b.getInstallStep().dependOn(&stage.step);
    const m = b.createModule(.{ .root_source_file = output, .target = b.graph.host });
    m.addImport("domain", domain);
    return m;
}

pub fn build(b: *B) void {
    const d = source(b, "domain.zig");
    const compiler = b.addExecutable(.{ .name = "observe", .root_module = source(b, "lower.zig") });
    const base = source(b, "base.zig");
    base.addImport("domain", d);
    const ext = source(b, "extended.zig");
    ext.addImport("domain", d);
    const compiled = observed(b, compiler, "extended.zig", "compiled", d);
    const baseline = observed(b, compiler, "base.zig", "baseline", d);
    const hint = observed(b, b.addExecutable(.{ .name = "writer-analysis", .root_module = source(b, "writes.zig") }), "domain.zig", "hint", d);
    const writer_tests = source(b, "writer_tests.zig");
    writer_tests.addImport("domain", d);
    writer_tests.addImport("hint", hint);
    const bench = b.createModule(.{ .root_source_file = b.path("bench.zig"), .target = b.graph.host, .optimize = .fast });
    bench.addImport("plain", ext);
    bench.addImport("compiled", compiled);
    bench.addImport("hint", hint);
    bench.addImport("domain", d);
    const timing = b.addRunArtifact(b.addExecutable(.{ .name = "measure", .root_module = bench }));
    timing.has_side_effects = true;
    b.step("compare", "Measure updates including domain work and publication").dependOn(&timing.step);
    const test_step = b.step("test", "Run the frozen domain and authoring trial");
    const graph = source(b, "graph.zig");
    const graph_views = source(b, "graph_views.zig");
    graph_views.addImport("domain", graph);
    const graph_lowered = observed(b, compiler, "graph_views.zig", "graph_observed", graph);
    const idx_tool = source(b, "indexed_lower.zig");
    const indexed = observed(b, b.addExecutable(.{ .name = "observe-index", .root_module = idx_tool }), "graph_views.zig", "graph_indexed", graph);
    const graph_check = source(b, "graph_integration.zig");
    graph_check.addImport("indexed", indexed);
    graph_check.addImport("instrumented", graph_lowered);
    const graph_tests = source(b, "graph_tests.zig");
    for ([_]*B.Module{ graph_check, graph_tests }) |m| {
        m.addImport("domain", graph);
        m.addImport("views", graph_views);
        test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = m })).step);
    }
    const suite = source(b, "tests.zig");
    suite.addImport("domain", d);
    suite.addImport("hint", hint);
    suite.addImport("plain", ext);
    suite.addImport("compiled", compiled);
    suite.addImport("base", base);
    suite.addImport("baseline", baseline);
    for ([_]*B.Module{ source(b, "domain_tests.zig"), source(b, "writes.zig"), idx_tool, writer_tests, suite }) |m| {
        const tests = b.addTest(.{ .root_module = m });
        test_step.dependOn(&b.addRunArtifact(tests).step);
    }
}
