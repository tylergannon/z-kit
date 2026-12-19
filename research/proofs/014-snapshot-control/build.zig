const std = @import("std");
const B = std.Build;

const Graph = struct { d: *B.Module, runtime: *B.Module, raw: *B.Module, more: *B.Module, lowered: *B.Module, control: *B.Module };

// 013's source, 013's domain and 011's runtime are used where they stand.
fn graph(b: *B, lowered_file: B.LazyPath, domain: []const u8, fast: bool) Graph {
    const make = struct {
        fn f(owner: *B, file: B.LazyPath, opt: bool) *B.Module {
            return owner.createModule(.{ .target = owner.graph.host, .root_source_file = file, .optimize = if (opt) .fast else null });
        }
    }.f;
    const d = make(b, b.path(domain), fast);
    const marker = make(b, b.path("../013-mixed-calls/ui.zig"), fast);
    const runtime = make(b, b.path("../011-observed-writes/runtime.zig"), fast);
    runtime.addImport("domain", d);
    const raw = make(b, b.path("../013-mixed-calls/mixed.ui.zig"), fast);
    const more = make(b, b.path("beyond.ui.zig"), fast);
    for ([_]*B.Module{ raw, more }) |m| {
        m.addImport("domain", d);
        m.addImport("ui", marker);
    }
    const lowered = make(b, lowered_file, fast);
    lowered.addImport("domain", d);
    lowered.addImport("access", make(b, b.path("../013-mixed-calls/access.zig"), fast));
    lowered.addImport("runtime", runtime);
    const control = make(b, b.path("control.zig"), fast);
    control.addImport("domain", d);
    control.addImport("runtime", runtime);
    return .{ .d = d, .runtime = runtime, .raw = raw, .more = more, .lowered = lowered, .control = control };
}

fn wire(m: *B.Module, g: Graph) void {
    m.addImport("domain", g.d);
    m.addImport("runtime", g.runtime);
    m.addImport("raw", g.raw);
    m.addImport("beyond", g.more);
    m.addImport("lowered", g.lowered);
    m.addImport("control", g.control);
}

pub fn build(b: *B) void {
    const tool = b.createModule(.{ .target = b.graph.host, .root_source_file = b.path("../013-mixed-calls/lower.zig") });
    const run = b.addRunArtifact(b.addExecutable(.{ .name = "specialize", .root_module = tool }));
    run.addArg("generic");
    run.addFileArg(b.path("../013-mixed-calls/mixed.ui.zig"));
    const lowered = run.addOutputFileArg("generic.zig");

    const suite = b.createModule(.{ .target = b.graph.host, .root_source_file = b.path("tests.zig") });
    const plain = graph(b, lowered, "../013-mixed-calls/domain.zig", false);
    wire(suite, plain);
    for ([_][]const u8{ "stress_rows", "stress_paths", "stress_draft" }) |name| {
        const m = b.createModule(.{ .target = b.graph.host, .root_source_file = b.path(b.fmt("{s}.ui.zig", .{name})) });
        m.addImport("domain", plain.d);
        m.addImport("ui", plain.raw.import_table.get("ui").?);
        suite.addImport(name, m);
    }
    b.step("test", "Replay 013's tests against the control").dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = suite })).step);

    const timing = b.step("time", "Cost per event against row count and row size");
    var before: ?*B.Step = null;
    for ([_][]const u8{ "../013-mixed-calls/domain.zig", "wide.zig" }) |domain| {
        const bench = b.createModule(.{ .target = b.graph.host, .root_source_file = b.path("bench.zig"), .optimize = .fast });
        wire(bench, graph(b, lowered, domain, true));
        const go = b.addRunArtifact(b.addExecutable(.{ .name = "bench", .root_module = bench }));
        go.has_side_effects = true;
        if (before) |step| go.step.dependOn(step);
        before = &go.step;
        timing.dependOn(&go.step);
    }
}
