//! Experimental AST lowering for a deliberately small component language.
//! All intermediate text lives in the invocation's arena.
const std = @import("std");
const Ast = std.zig.Ast;
const Node = Ast.Node.Index;
const LowerError = error{ OutOfMemory, UnsupportedAccess, UnsupportedExpression };

const Lower = struct {
    tree: Ast,
    arena: std.mem.Allocator,

    // A path names a location. Its index expressions are themselves reads.
    fn location(self: Lower, node: Node) LowerError![]const u8 {
        const data = self.tree.nodeData(node);
        switch (self.tree.nodeTag(node)) {
            .identifier => {
                if (!std.mem.eql(u8, self.tree.getNodeSource(node), "model")) return error.UnsupportedAccess;
                return "model.value";
            },
            .field_access => {
                const base, const name = data.node_and_token;
                return std.fmt.allocPrint(self.arena, "{s}.{s}", .{
                    try self.location(base), self.tree.tokenSlice(name),
                });
            },
            .array_access => {
                const base, const index = data.node_and_node;
                return std.fmt.allocPrint(self.arena, "{s}[{s}]", .{
                    try self.location(base), try self.expression(index),
                });
            },
            else => return error.UnsupportedAccess,
        }
    }

    fn expression(self: Lower, node: Node) LowerError![]const u8 {
        const tree = self.tree;
        switch (tree.nodeTag(node)) {
            .identifier, .number_literal, .string_literal => {
                const source = tree.getNodeSource(node);
                if (std.mem.eql(u8, source, "model")) return error.UnsupportedAccess;
                return source;
            },
            .field_access, .array_access => return std.fmt.allocPrint(self.arena, "model.read(&{s})", .{try self.location(node)}),
            .bool_not => return std.fmt.allocPrint(self.arena, "!{s}", .{try self.expression(tree.nodeData(node).node)}),
            .@"if" => {
                const branch = tree.fullIf(node).?;
                if (branch.payload_token != null or branch.error_token != null) return error.UnsupportedExpression;
                const other = branch.ast.else_expr.unwrap() orelse return error.UnsupportedExpression;
                return std.fmt.allocPrint(self.arena, "(if ({s}) {s} else {s})", .{
                    try self.expression(branch.ast.cond_expr),
                    try self.expression(branch.ast.then_expr),
                    try self.expression(other),
                });
            },
            else => return error.UnsupportedExpression,
        }
    }

    fn statement(self: Lower, node: Node) ![]const u8 {
        switch (self.tree.nodeTag(node)) {
            .assign => {
                const target, const value = self.tree.nodeData(node).node_and_node;
                return std.fmt.allocPrint(self.arena, "model.write(&{s}, {s})", .{
                    try self.location(target), try self.expression(value),
                });
            },
            .@"return" => {
                const result = self.tree.nodeData(node).opt_node.unwrap() orelse return error.UnsupportedReturn;
                return std.fmt.allocPrint(self.arena, "return {s}", .{try self.expression(result)});
            },
            else => return error.UnsupportedStatement,
        }
    }
};

fn transform(arena: std.mem.Allocator, source: [:0]const u8) ![]const u8 {
    var tree = try Ast.parse(arena, source, .{});
    defer tree.deinit(arena);
    if (tree.errors.len != 0) return error.InvalidSyntax;
    const lower: Lower = .{ .tree = tree, .arena = arena };
    var edits: Ast.Render.Fixups = .{};
    defer edits.deinit(arena);
    var found_state = false;
    for (tree.rootDecls()) |decl| {
        if (tree.fullVarDecl(decl)) |variable| {
            const init = variable.ast.init_node.unwrap() orelse continue;
            var args: [2]Node = undefined;
            const params = tree.builtinCallParams(&args, init) orelse continue;
            if (!std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(init)), "@state")) continue;
            if (found_state or params.len != 1) return error.ExpectedOneState;
            found_state = true;
            const replacement = try std.fmt.allocPrint(arena, "@import(\"signals\").SignalStore({s})", .{
                tree.getNodeSource(params[0]),
            });
            try edits.replace_nodes_with_string.put(arena, init, replacement);
            continue;
        }
        if (tree.nodeTag(decl) != .fn_decl) return error.UnsupportedDeclaration;
        const body = tree.nodeData(decl).node_and_node[1];
        var scratch: [2]Node = undefined;
        const statements = tree.blockStatements(&scratch, body) orelse return error.ExpectedBlock;
        for (statements) |node| {
            try edits.replace_nodes_with_string.put(arena, node, try lower.statement(node));
        }
    }
    if (!found_state) return error.ExpectedOneState;
    var out: std.Io.Writer.Allocating = .init(arena);
    try tree.render(arena, &out.writer, edits);
    return out.written();
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const dir = std.Io.Dir.cwd();
    const input = try dir.readFileAllocOptions(init.io, args[1], arena, .limited(1024 * 1024), .of(u8), 0);
    const generated = try transform(arena, input);
    try dir.writeFile(init.io, .{ .sub_path = args[2], .data = generated });
}

test "lower a different field path and instrument reads inside the target index" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const code = try transform(arena.allocator(),
        \\const State = @state(Board);
        \\fn set(model: *State) void {
        \\    model.rows[model.cursor].active = !model.enabled;
        \\}
    );
    try std.testing.expect(std.mem.indexOf(u8, code, "model.write(&model.value.rows[model.read(&model.value.cursor)].active, !model.read(&model.value.enabled))") != null);
}

test "reject escaped pointers instead of silently missing future writes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectError(error.UnsupportedExpression, transform(arena.allocator(),
        \\const State = @state(Board);
        \\fn escape(model: *State) *bool {
        \\    return &model.enabled;
        \\}
    ));
}
