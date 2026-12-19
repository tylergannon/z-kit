const std = @import("std");
const B = std.Build;

const Graph = struct { d: *B.Module, runtime: *B.Module, keyed: *B.Module, views: *B.Module, handlers: *B.Module };

// 011's runtime is compiled where it stands, against this trial's domain.
fn graph(b: *B, fast: bool) Graph {
    const make = struct {
        fn f(owner: *B, path: []const u8, opt: bool) *B.Module {
            return owner.createModule(.{ .target = owner.graph.host, .root_source_file = owner.path(path), .optimize = if (opt) .fast else null });
        }
    }.f;
    const d = make(b, "domain.zig", fast);
    const runtime = make(b, "../011-observed-writes/runtime.zig", fast);
    const keyed = make(b, "keyed.zig", fast);
    const views = make(b, "views.zig", fast);
    const handlers = make(b, "list.ui.zig", fast);
    for ([_]*B.Module{ runtime, keyed, views, handlers }) |m| m.addImport("domain", d);
    for ([_]*B.Module{ keyed, views }) |m| m.addImport("runtime", runtime);
    views.addImport("keyed", keyed);
    return .{ .d = d, .runtime = runtime, .keyed = keyed, .views = views, .handlers = handlers };
}

fn wire(m: *B.Module, g: Graph) void {
    m.addImport("domain", g.d);
    m.addImport("runtime", g.runtime);
    m.addImport("keyed", g.keyed);
    m.addImport("views", g.views);
    m.addImport("handlers", g.handlers);
}

pub fn build(b: *B) void {
    const suite = b.createModule(.{ .target = b.graph.host, .root_source_file = b.path("tests.zig") });
    wire(suite, graph(b, false));
    b.step("test", "Add, remove and reorder against plain Zig").dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = suite })).step);

    const bench = b.createModule(.{ .target = b.graph.host, .root_source_file = b.path("bench.zig"), .optimize = .fast });
    wire(bench, graph(b, true));
    const go = b.addRunArtifact(b.addExecutable(.{ .name = "bench", .root_module = bench }));
    go.has_side_effects = true;
    b.step("time", "Cost per list change against list length").dependOn(&go.step);
}
