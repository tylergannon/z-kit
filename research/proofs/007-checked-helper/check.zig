//! Research proof for one exact record and a closed helper grammar.
const std = @import("std");
const Ast = std.zig.Ast;
const Node = Ast.Node.Index;
const equal = std.mem.eql;
const prelude = "const Task = @import(\"list\").Task;";

fn field(tree: Ast, node: Node) bool {
    if (tree.nodeTag(node) != .field_access) return false;
    const base, const member = tree.nodeData(node).node_and_token;
    if (tree.nodeTag(base) != .identifier or !equal(u8, tree.getNodeSource(base), "task")) return false;
    const name = tree.tokenSlice(member);
    return equal(u8, name, "done") or equal(u8, name, "points");
}

// Whitelist the entire tree. Never search the text for suspicious names.
fn scalar(tree: Ast, node: Node) bool {
    return switch (tree.nodeTag(node)) {
        .identifier => equal(u8, tree.getNodeSource(node), "true") or equal(u8, tree.getNodeSource(node), "false"),
        .number_literal => true,
        .field_access => field(tree, node),
        .bool_not => scalar(tree, tree.nodeData(node).node),
        .add_sat, .sub_sat => blk: {
            const lhs, const rhs = tree.nodeData(node).node_and_node;
            break :blk scalar(tree, lhs) and scalar(tree, rhs);
        },
        else => false,
    };
}

fn validate(tree: Ast, decl: Node) !struct { []const u8, Node } {
    if (tree.nodeTag(decl) != .fn_decl) return error.UnexpectedDeclaration;
    const body = tree.nodeData(decl).node_and_node[1];
    const start = tree.firstToken(decl);
    const header = [_]?[]const u8{ "pub", "fn", null, "(", "task", ":", "*", "Task", ")", "void" };
    if (tree.firstToken(body) - start != header.len) return error.Signature;
    for (header, 0..) |want, i| {
        if (want) |token| {
            if (!equal(u8, token, tree.tokenSlice(start + @as(u32, @intCast(i))))) return error.Signature;
        }
    }
    const name = tree.tokenSlice(start + 2);
    if (name[0] == '@') return error.Signature;
    var buf: [2]Node = undefined;
    const statements = tree.blockStatements(&buf, body) orelse return error.ExpectedBlock;
    if (statements.len == 0) return error.Empty;
    for (statements) |statement| {
        if (tree.nodeTag(statement) != .assign) return error.OnlyAssignments;
        const to, const from = tree.nodeData(statement).node_and_node;
        if (!field(tree, to)) return error.OnlyTaskFields;
        if (!scalar(tree, from)) return error.OnlyScalarExpressions;
    }
    return .{ name, body };
}

fn lower(arena: std.mem.Allocator, source: [:0]const u8) ![]const u8 {
    var tree = try Ast.parse(arena, source, .{});
    defer tree.deinit(arena);
    if (tree.errors.len != 0) return error.InvalidSyntax;
    const decls = tree.rootDecls();
    if (decls.len < 2 or !equal(u8, tree.getNodeSource(decls[0]), prelude[0 .. prelude.len - 1]))
        return error.ExpectedTaskImport;

    var out: std.Io.Writer.Allocating = .init(arena);
    try out.writer.writeAll(prelude ++ "\n");
    for (decls[1..]) |decl| {
        const name, const body = try validate(tree, decl);
        // Copy the validated block from the same parse. Never pass an
        // address to the original function, or reopen the source at runtime.
        try out.writer.print(
            \\pub fn {s}(@"ui.input": Task) anyerror!Task {{
            \\    var task = @"ui.input";
            \\    {s}
            \\    return task;
            \\}}
            \\
        , .{ name, tree.getNodeSource(body) });
    }
    const emitted = try arena.dupeSentinel(u8, out.written(), 0);
    var parsed = try Ast.parse(arena, emitted, .{});
    defer parsed.deinit(arena);
    if (parsed.errors.len != 0) return error.InvalidOutput;
    var formatted: std.Io.Writer.Allocating = .init(arena);
    try parsed.render(arena, &formatted.writer, .{});
    return formatted.written();
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const dir = std.Io.Dir.cwd();
    const source = try dir.readFileAllocOptions(init.io, args[1], arena, .limited(1024 * 1024), .of(u8), 0);
    try dir.writeFile(init.io, .{ .sub_path = args[2], .data = try lower(arena, source) });
}

test "block all other operations including indirect escapes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const begin = prelude ++ "\npub fn edit(task: *Task) void {\n";
    const end = "\n}";
    const cases = [_]struct { stmt: []const u8, err: anyerror }{
        .{ .stmt = "retained = task;", .err = error.OnlyTaskFields },
        .{ .stmt = "other.done = task.done;", .err = error.OnlyTaskFields },
        .{ .stmt = "cache.flag = &task.done;", .err = error.OnlyTaskFields },
        .{ .stmt = "const alias = &task.points;", .err = error.OnlyAssignments },
        .{ .stmt = "save(task);", .err = error.OnlyAssignments },
        .{ .stmt = "defer save(&task.done);", .err = error.OnlyAssignments },
        .{ .stmt = "task.done = observe(task);", .err = error.OnlyScalarExpressions },
        .{ .stmt = "task.points = 1 +| leak(&task.done);", .err = error.OnlyScalarExpressions },
        .{ .stmt = "task.points = @intFromPtr(task);", .err = error.OnlyScalarExpressions },
        .{ .stmt = "task.done = global;", .err = error.OnlyScalarExpressions },
        .{ .stmt = "task.done = true; task.points = 0; save(task);", .err = error.OnlyAssignments },
    };
    for (cases) |case| {
        const source = try std.fmt.allocPrintSentinel(a, "{s}{s}{s}", .{ begin, case.stmt, end }, 0);
        try std.testing.expectError(case.err, lower(a, source));
    }
    try std.testing.expectError(error.Signature, lower(
        a,
        prelude ++ "\npub fn alias(task: *Task) *Task {return task;}",
    ));
    try std.testing.expectError(error.UnexpectedDeclaration, lower(
        a,
        prelude ++ "\nvar retained: ?*Task = null;",
    ));
}
