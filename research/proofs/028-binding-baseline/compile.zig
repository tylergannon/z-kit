//! Full-recomputation control. The Zig compiler checks the script and
//! expressions. This tool only defines a small, line-oriented template.
const std = @import("std");

fn lower(arena: std.mem.Allocator, input: []const u8) ![]const u8 {
    const trim = " \t\r";
    var lines = std.mem.splitScalar(u8, input, '\n');
    const first = lines.next() orelse return error.ExpectedScript;
    if (!std.mem.eql(u8, std.mem.trim(u8, first, trim), "<script lang=\"zig\">"))
        return error.ExpectedScript;

    var out = std.Io.Writer.Allocating.init(arena);
    const w = &out.writer;
    while (lines.next()) |line| {
        if (std.mem.eql(u8, std.mem.trim(u8, line, trim), "</script>")) break;
        try w.print("{s}\n", .{line});
    } else return error.UnclosedScript;

    var n: usize = 0;
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, trim);
        if (line.len == 0) continue;
        if (line[0] != '{' or line[line.len - 1] != '}') return error.ExpectedBinding;
        const expr = std.mem.trim(u8, line[1 .. line.len - 1], trim);
        if (expr.len == 0) return error.EmptyBinding;
        try w.print("fn effect_{d}(model: *const Model) usize {{ return {s}; }}\n", .{ n, expr });
        n += 1;
    }
    if (n == 0) return error.MissingBindings;

    try w.print("pub const Values = [{d}]usize;\n", .{n});
    try w.writeAll(
        \\pub const State = struct {
        \\    model: Model,
        \\    previous: ?Values = null,
        \\};
        \\pub fn mount(initial: Model) State {
        \\    return .{ .model = initial };
        \\}
        \\pub fn flush(state: *State) ?Values {
        \\    const next: Values = .{
        \\
    );
    for (0..n) |i| try w.print("        effect_{d}(&state.model),\n", .{i});
    try w.writeAll(
        \\    };
        \\    if (state.previous) |old| {
        \\        if (@import("std").mem.eql(usize, &old, &next)) return null;
        \\    }
        \\    state.previous = next;
        \\    return next;
        \\}
        \\
    );
    return out.written();
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 3) return error.ExpectedInputAndOutput;
    const cwd = std.Io.Dir.cwd();
    const src = try cwd.readFileAlloc(init.io, args[1], arena, .limited(1024 * 1024));
    try cwd.writeFile(init.io, .{ .sub_path = args[2], .data = try lower(arena, src) });
}

test "reject incomplete templates" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const open = "<script lang=\"zig\">\n";
    const script = open ++ "</script>\n";
    try std.testing.expectError(error.UnclosedScript, lower(a, open));
    try std.testing.expectError(error.MissingBindings, lower(a, script));
    try std.testing.expectError(error.EmptyBinding, lower(a, script ++ "{ }"));
    try std.testing.expectError(error.ExpectedBinding, lower(a, script ++ "{model.value"));
}
