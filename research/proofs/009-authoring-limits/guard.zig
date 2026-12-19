const std = @import("std");
const Ast = std.zig.Ast;
const Node = Ast.Node.Index;
const testing = std.testing;

// Run after parsing and finding the module's @state declaration. Report the
// function name so the author can move the binding to module scope.
// The parameter type match is by spelling and assumes no shadowing.
pub fn nestedStateFunction(tree: Ast, state_name: []const u8) ?Ast.TokenIndex {
    const roots = tree.rootDecls();
    for (tree.nodes.items(.tag), 0..) |tag, i| {
        if (tag != .fn_decl) continue;
        const node: Node = @fromBackingInt(@intCast(i));
        var scratch: [1]Node = undefined;
        const proto = tree.fullFnProto(&scratch, node).?;
        for (proto.ast.params) |param| {
            const pointer = tree.fullPtrType(param) orelse continue;
            if (pointer.size != .one) continue;
            const child = pointer.ast.child_type;
            if (tree.nodeTag(child) != .identifier) continue;
            if (!std.mem.eql(u8, tree.getNodeSource(child), state_name)) continue;
            if (std.mem.findScalar(Node, roots, node) == null) {
                return proto.name_token orelse proto.ast.fn_token;
            }
            break;
        }
    }
    return null;
}

test "guard flags Badge.text in the original component" {
    var tree = try Ast.parse(testing.allocator, @embedFile("case.zui"), .{});
    defer tree.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 0), tree.errors.len);
    const name = nestedStateFunction(tree, "State") orelse return error.ExpectedDiagnostic;
    try testing.expectEqualStrings("text", tree.tokenSlice(name));
}

test "guard allows a module-scope binding and a nested scalar helper" {
    var tree = try Ast.parse(testing.allocator,
        \\const Model = struct { done: bool = false };
        \\const State = @state(Model);
        \\fn badge(model: *State) []const u8 {
        \\    return if (model.done) "done" else "open";
        \\}
        \\const Labels = struct {
        \\    fn text(done: bool) []const u8 {
        \\        return if (done) "done" else "open";
        \\    }
        \\};
    , .{});
    defer tree.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 0), tree.errors.len);
    try testing.expectEqual(@as(?Ast.TokenIndex, null), nestedStateFunction(tree, "State"));
}

test "one ordinary type alias defeats a parameter spelling guard" {
    var tree = try Ast.parse(testing.allocator, @embedFile("alias.zui"), .{});
    defer tree.deinit(testing.allocator);
    try testing.expectEqual(0, tree.errors.len);
    try testing.expect(nestedStateFunction(tree, "State") == null);
    const alias = @import("alias");
    var model: alias.State = .{};
    const scope = model.mount();
    defer model.dispose(scope);
    try testing.expectEqualStrings("open", model.flush(scope, alias.Badge.text).?);
    alias.toggle(&model);
    try testing.expect(model.value.value.flags.done);
    try testing.expect(model.flush(scope, alias.Badge.text) == null);
    try testing.expectEqualStrings("open", alias.Badge.text(&model));
}
