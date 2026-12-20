const std = @import("std");
const t = std.testing;
const sdk = @import("sdk");
const ui = @import("renderer.zig");
const App = @import("examples.zig").App;
const Id = ui.Id;

const Reference = struct {
    app: *App,

    pub fn click(d: Reference, id: Id) !void {
        try d.app.send(.{ .target = id, .name = "click", .value = "" });
    }
    pub fn typeText(d: Reference, id: Id, bytes: []const u8, pos: usize) !void {
        const old = if (d.app.r.getAttribute(id, "value")) |v| v.string else "";
        const value = try std.mem.concat(d.app.r.a, u8, &.{ old[0..pos], bytes, old[pos..] });
        defer d.app.r.a.free(value);
        try d.app.send(.{ .target = id, .name = "edit", .value = value });
    }
    pub fn text(d: Reference, id: Id, expected: []const u8) !void {
        const r = d.app.r;
        try t.expectEqualStrings(expected, r.getText(id) orelse r.getAttribute(id, "value").?.string);
    }
    pub fn sensitive(d: Reference, id: Id, expected: bool) !void {
        try t.expectEqual(expected, d.app.r.getAttribute(id, "sensitive").?.boolean);
    }
    pub fn visible(d: Reference, id: Id, expected: bool) !void {
        var top = id;
        while (d.app.r.getParent(top)) |p| top = p;
        try t.expectEqual(expected, top == d.app.root);
    }
    pub fn identity(_: Reference, id: Id) Id {
        return id;
    }
    pub fn adjacent(d: Reference, id: Id, next: Id) !void {
        try t.expectEqual(next, d.app.r.getNextSibling(id).?);
    }
    pub fn children(d: Reference, id: Id, expected: []const Id) !void {
        var child = d.app.r.getFirstChild(id);
        for (expected) |key| {
            try t.expectEqual(key, child.?);
            child = d.app.r.getNextSibling(key);
        }
        try t.expect(child == null);
    }
};

fn run(a: std.mem.Allocator) !void {
    var r = ui.Renderer.init(a, null);
    defer r.deinit();
    var app: App = undefined;
    try app.mount(&r);
    try @import("scenario.zig").exercise(&app, Reference{ .app = &app });
}

test "all five examples on the reference renderer" {
    try run(t.allocator);
}

test "failed allocations release pending batches, nodes, attributes and listeners" {
    try t.checkAllAllocationFailures(t.allocator, run, .{});
}

test "fragment drains in order, including markers, and all links survive moves" {
    var r = ui.Renderer.init(t.allocator, null);
    defer r.deinit();
    const root = try r.createElement("column");
    const a = try r.createText("a");
    const b = try r.createText("b");
    const c = try r.createText("c");
    const marker = try r.createComment("if");
    const frag = try r.createFragment();
    try t.expectEqual(ui.Kind.fragment, r.getNodeType(frag));
    try t.expectEqual(ui.Kind.element, r.getNodeType(root));
    try t.expectEqual(ui.Kind.text, r.getNodeType(c));
    try t.expectEqual(ui.Kind.comment, r.getNodeType(marker));
    try t.expectEqualStrings("if", r.getText(marker).?);
    try t.expect(r.getText(root) == null);
    try r.insert(root, c, null);
    try r.insert(frag, a, null);
    try r.insert(frag, marker, null);
    try r.insert(frag, b, null);
    try r.insert(root, frag, c);
    try t.expect(r.getFirstChild(frag) == null and r.getLastChild(frag) == null);
    try t.expectEqual(a, r.getFirstChild(root).?);
    try t.expectEqual(c, r.getLastChild(root).?);
    try t.expectEqual(marker, r.getNextSibling(a).?);
    try t.expectEqual(root, r.getParent(marker).?);
    try t.expectEqual(b, r.getNextSibling(marker).?);
    try t.expectEqual(c, r.getNextSibling(b).?);
    try r.insert(root, c, marker);
    try r.insert(root, c, c);
    try r.insert(root, a, null);
    try t.expectEqual(c, r.getFirstChild(root).?);
    try t.expectEqual(marker, r.getNextSibling(c).?);
    try t.expectEqual(a, r.getNextSibling(b).?);
    try t.expect(r.getNextSibling(a) == null);
    try r.remove(marker);
    try r.remove(marker);
    try t.expectEqual(b, r.getNextSibling(c).?);
    try t.expect(r.getParent(marker) == null and r.getNextSibling(marker) == null);
    try r.insert(frag, a, null);
    try t.expectEqual(b, r.getLastChild(root).?);
    try t.expectEqual(frag, r.getParent(a).?);
    try r.insert(root, frag, b);
    try t.expectEqual(a, r.getNextSibling(c).?);
    try t.expectEqual(b, r.getNextSibling(a).?);
}

test "reject a foreign anchor, leaf parent or cycle before changing links" {
    var r = ui.Renderer.init(t.allocator, null);
    defer r.deinit();
    const p = try r.createFragment();
    const child = try r.createElement("row");
    const leaf = try r.createText("a");
    try r.insert(p, child, null);
    try t.expectError(error.Cycle, r.insert(child, p, null));
    try t.expectError(error.Cycle, r.insert(child, child, null));
    try t.expectError(error.InvalidAnchor, r.insert(p, child, leaf));
    try t.expectError(error.ExpectedParent, r.insert(leaf, child, null));
    try t.expectEqual(p, r.getParent(child).?);
    try t.expectEqual(child, r.getFirstChild(p).?);
    try t.expect(r.getParent(leaf) == null);
}

test "attribute names, text and values are owned, null and absence are distinct" {
    var r = ui.Renderer.init(t.allocator, null);
    defer r.deinit();
    const e = try r.createElement("custom");
    var buf = "abc".*;
    const label = try r.createText(&buf);
    try r.setAttribute(e, &buf, .{ .string = &buf });
    buf[0] = 'z';
    try t.expectEqualStrings("abc", r.getText(label).?);
    try t.expectEqualStrings("abc", r.getAttribute(e, "abc").?.string);
    try r.setAttribute(e, "abc", .{ .integer = 5 });
    try t.expectEqual(5, r.getAttribute(e, "abc").?.integer);
    try r.setAttribute(e, "abc", .null_value);
    try t.expect(r.getAttribute(e, "abc").? == .null_value and r.hasAttribute(e, "abc"));
    try r.removeAttribute(e, "abc");
    try r.removeAttribute(e, "abc");
    try t.expect(r.getAttribute(e, "abc") == null and !r.hasAttribute(e, "abc"));
    try r.setText(label, r.getText(label).?[1..]);
    try t.expectEqualStrings("bc", r.getText(label).?);
    try t.expectError(error.InvalidString, r.setText(label, "bad\x00text"));
    try t.expectError(error.InvalidString, r.setText(label, "\xff"));
    try t.expectEqualStrings("bc", r.getText(label).?);
}

const Listener = struct {
    r: *ui.Renderer,
    calls: usize = 0,

    fn once(ctx: *anyopaque, e: ui.Event) !void {
        const l: *Listener = @ptrCast(@alignCast(ctx));
        l.calls += 1;
        try l.r.removeEventListener(e.target, e.name, .{ .ctx = l, .call = once }, .{});
        try l.r.addEventListener(e.target, e.name, .{ .ctx = l, .call = later }, .{});
        for (0..32) |_| _ = try l.r.createFragment();
    }
    fn later(ctx: *anyopaque, _: ui.Event) !void {
        const l: *Listener = @ptrCast(@alignCast(ctx));
        l.calls += 10;
    }
};

test "listeners retain identity, handle mutation and unregister cleanly" {
    var r = ui.Renderer.init(t.allocator, null);
    defer r.deinit();
    const e = try r.createElement("button");
    var a: Listener = .{ .r = &r };
    var b: Listener = .{ .r = &r };
    const first: ui.Handler = .{ .ctx = &a, .call = Listener.once };
    const second: ui.Handler = .{ .ctx = &b, .call = Listener.later };
    try t.expectError(error.UnsupportedOptions, r.addEventListener(e, "click", first, .{ .capture = true }));
    try r.addEventListener(e, "click", first, .{});
    try r.addEventListener(e, "click", first, .{});
    try r.addEventListener(e, "click", second, .{});
    const click: ui.Event = .{ .target = e, .name = "click", .value = "" };
    try r.dispatch(click);
    try t.expectEqual(1, a.calls);
    try t.expectEqual(10, b.calls);
    try r.removeEventListener(e, "click", second, .{});
    try r.dispatch(click);
    try t.expectEqual(11, a.calls);
    try t.expectEqual(10, b.calls);
    try t.expectError(error.UnknownTarget, r.dispatch(.{ .target = 0, .name = "", .value = "" }));
}

const Recorder = struct {
    calls: usize = 0,
    fn batch(ctx: ?*anyopaque, ptr: [*c]const sdk.ZvOp, len: usize) callconv(.c) c_int {
        const self: *Recorder = @ptrCast(@alignCast(ctx.?));
        self.calls += 1;
        const ops = ptr[0..len];
        const valid = switch (self.calls) {
            1 => len == 7 and ops[0].kind == sdk.ZV_ELEMENT and ops[3].kind == sdk.ZV_INSERT and
                ops[4].after == 2 and std.mem.eql(u8, std.mem.span(ops[5].text), "old") and
                std.mem.eql(u8, std.mem.span(ops[6].text), "new"),
            2 => len == 1 and ops[0].kind == sdk.ZV_INSERT and ops[0].node == 4 and
                ops[0].parent == 1 and ops[0].after == 0,
            else => false,
        };
        return @intFromBool(valid);
    }
};

test "host gets immutable strings and one insert for a move, with no marker widgets" {
    var recorder: Recorder = .{};
    var r = ui.Renderer.init(t.allocator, .{ .ctx = &recorder, .apply_ops = Recorder.batch });
    defer r.deinit();
    const p = try r.createElement("column");
    const a = try r.createText("a");
    const marker = try r.createComment("each");
    const b = try r.createText("b");
    try r.insert(p, a, null);
    try r.insert(p, marker, null);
    try r.insert(p, b, null);
    var buf = "old".*;
    try r.setText(a, &buf);
    @memcpy(&buf, "new");
    try r.setText(a, &buf);
    try t.expectEqual(0, recorder.calls);
    try r.commit();
    try r.insert(p, b, a);
    try r.commit();
    try t.expectEqual(2, recorder.calls);
}
