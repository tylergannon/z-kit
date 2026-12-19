//! Narrow expression grammar. Emit only validated identifiers and literals.
const std = @import("std");
const Ast = std.zig.Ast;
const Node = Ast.Node.Index;
const same = std.mem.eql;

fn field(tree: Ast, node: Node) !struct { Node, []const u8 } {
    if (tree.nodeTag(node) != .field_access) return error.ExpectedField;
    const base, const name = tree.nodeData(node).node_and_token;
    const text = tree.tokenSlice(name);
    if (text[0] == '@') return error.QuotedName;
    return .{ base, text };
}

fn member(tree: Ast, node: Node, namespace: []const u8) ![]const u8 {
    const base, const name = try field(tree, node);
    if (tree.nodeTag(base) != .identifier or !same(u8, tree.getNodeSource(base), namespace))
        return error.UnknownRoot;
    return name;
}

const Selection = enum { position, identity };

// A repeated row is specialized at mount. Its position is independent of
// both selections. Only the identifier "row" is reserved for this form.
fn isRow(tree: Ast, node: Node) !bool {
    if (tree.nodeTag(node) != .array_access) return false;
    const list, const index = tree.nodeData(node).node_and_node;
    if (tree.nodeTag(index) != .identifier or !same(u8, tree.getNodeSource(index), "row")) return false;
    if (!same(u8, try member(tree, list, "model"), "tasks")) return error.UnknownList;
    return true;
}

fn selection(tree: Ast, node: Node) !Selection {
    if (tree.nodeTag(node) != .array_access) return error.ExpectedIndexedTask;
    const list, const index = tree.nodeData(node).node_and_node;
    if (!same(u8, try member(tree, list, "model"), "tasks")) return error.UnknownList;
    const name = try member(tree, index, "model");
    if (same(u8, name, "sel_pos")) return .position;
    if (same(u8, name, "sel_id")) return .identity;
    return error.UnknownSelection;
}

fn literal(tree: Ast, node: Node) ![]const u8 {
    if (tree.nodeTag(node) != .string_literal) return error.ExpectedLiteral;
    return tree.getNodeSource(node);
}

fn lower(arena: std.mem.Allocator, filename: []const u8, source: [:0]const u8) ![]const u8 {
    var tree = try Ast.parse(arena, source, .{});
    defer tree.deinit(arena);
    if (tree.errors.len != 0) return error.InvalidSyntax;
    var output: std.Io.Writer.Allocating = .init(arena);
    const w = &output.writer;
    // Quoted internal names cannot collide with the plain input identifiers.
    try w.writeAll(
        \\const @"ui.bridge" = @import("bridge");
        \\const @"ui.list" = @"ui.bridge".list;
        \\
    );
    for (tree.rootDecls()) |node| {
        const d = tree.fullVarDecl(node) orelse return error.ExpectedBinding;
        const token = d.ast.mut_token;
        const name = tree.tokenSlice(token + 1);
        if (tree.tokenTag(token) != .keyword_const or d.firstToken() != token or
            d.ast.type_node.unwrap() != null or d.ast.align_node.unwrap() != null or
            d.ast.addrspace_node.unwrap() != null or d.ast.section_node.unwrap() != null or
            name[0] == '@') return error.ExpectedBinding;
        const expr = d.ast.init_node.unwrap() orelse return error.ExpectedBinding;
        if (tree.nodeTag(expr) == .field_access) {
            const path, const leaf = try field(tree, expr);
            if (!try isRow(tree, path) or !same(u8, leaf, "points")) return error.ExpectedRowPoints;
            try w.print("pub const {s} = @\"ui.bridge\".rowBinding(\"points\", null, null);\n", .{name});
        } else if (tree.fullIf(expr)) |branch| {
            if (branch.payload_token != null or branch.error_token != null) return error.ExpectedBinding;
            const path, const leaf = try field(tree, branch.ast.cond_expr);
            const yes = try literal(tree, branch.ast.then_expr);
            const no = try literal(tree, branch.ast.else_expr.unwrap() orelse return error.ExpectedElse);
            if (try isRow(tree, path)) {
                if (!same(u8, leaf, "done")) return error.ExpectedRowFlag;
                try w.print("pub const {s} = @\"ui.bridge\".rowBinding(\"done\", {s}, {s});\n", .{ name, yes, no });
                continue;
            }
            const lookup = switch (try selection(tree, path)) {
                .identity => "try @\"ui.r\".selId()",
                .position => "try @\"ui.r\".idAt(try @\"ui.r\".selPos())",
            };
            try w.print(
                \\pub fn {s}(@"ui.r": *@"ui.list".Reader) error{{OutOfMemory}}!@"ui.list".Text {{
                \\    const @"ui.key" = ({s}) orelse return "missing";
                \\    const @"ui.flag" = (try @"ui.r".field(@"ui.key", "{s}")) orelse return "missing";
                \\    return if (@"ui.flag") {s} else {s};
                \\}}
                \\
            , .{ name, lookup, leaf, yes, no });
        } else {
            var buf: [2]Node = undefined;
            const args = tree.builtinCallParams(&buf, expr) orelse return error.ExpectedEdit;
            if (args.len != 2 or !same(u8, tree.tokenSlice(tree.nodeMainToken(expr)), "@edit"))
                return error.ExpectedEdit;
            const lookup = switch (try selection(tree, args[0])) {
                .identity => "@\"ui.m\".sel_id",
                .position => "@\"ui.m\".idAt(@\"ui.m\".sel_pos)",
            };
            const helper = try member(tree, args[1], "domain");
            const loc = tree.tokenLocation(0, tree.firstToken(args[1]));
            try w.print("comptime {{ @\"ui.bridge\".check(@\"ui.bridge\".domain.{s}, \"{f}:{d}:{d}: domain.{s}\"); }}\n", .{
                helper, std.zig.fmtString(filename), loc.line + 1, loc.column + 1, helper,
            });
            try w.print(
                \\pub fn {s}(@"ui.m": *@"ui.list".Model) !void {{
                \\    const @"ui.key" = {s} orelse return error.Missing;
                \\    try @"ui.bridge".apply(@"ui.m", @"ui.key", @"ui.bridge".domain.{s});
                \\}}
                \\
            , .{ name, lookup, helper });
        }
    }
    return output.written();
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const dir = std.Io.Dir.cwd();
    const source = try dir.readFileAllocOptions(init.io, args[1], arena, .limited(1024 * 1024), .of(u8), 0);
    const output = try lower(arena, std.Io.Dir.path.basename(args[1]), source);
    try dir.writeFile(init.io, .{ .sub_path = args[2], .data = output });
}

test "reject addresses, arbitrary calls and unknown selectors before Zig analysis" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectError(error.ExpectedIndexedTask, lower(a, "input",
        \\const leak = @edit(&model.tasks[model.sel_id], domain.finish);
    ));
    try std.testing.expectError(error.ExpectedEdit, lower(a, "input",
        \\const leak = domain.mutating(&model.tasks[model.sel_pos]);
    ));
    try std.testing.expectError(error.UnknownSelection, lower(a, "input",
        \\const edit = @edit(model.tasks[model.unknown], domain.finish);
    ));
    try std.testing.expectError(error.ExpectedRowPoints, lower(a, "input",
        \\const points = model.tasks[getIndex()].points;
    ));
    try std.testing.expectError(error.UnknownList, lower(a, "input",
        \\const points = model.alias[row].points;
    ));
}
