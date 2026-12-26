//! Mounts a generated component as a GTK subtree in the Maps shell.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const native = @import("z_kit").native;
const zui = @import("zui_rt");
const Bridge = @import("bridge.zig").Bridge;
const App = @import("state.zig").App;
const ui = @import("ui.zig");

pub const Surface = extern struct {
    create: *const fn (?*anyopaque, native.sdk.Ref, [*:0]const u8, *?*anyopaque) callconv(.c) ?*c.GtkWidget,
    destroy: ?*const fn (?*anyopaque, ?*anyopaque) callconv(.c) void = null,
    context: ?*anyopaque = null,
};
pub const SurfaceBinding = struct { kind: [*:0]const u8, surface: Surface };

const Host = opaque {};
extern fn zv_gtk_register_surface(*Host, [*:0]const u8, Surface) void;
extern fn zv_gtk_new_embedded(u32, *const fn (?*anyopaque, u32, *const native.sdk.Input) callconv(.c) c_int, ?*anyopaque) ?*Host;
extern fn zv_gtk_root(*Host) ?*c.GtkWidget;
extern fn zv_gtk_free(*Host) void;
extern fn zv_gtk_apply(?*anyopaque, u32, [*]const native.sdk.Op, usize) c_int;

/// Keep this value and any borrowed props at stable addresses until close.
/// The shell closes remaining views on shutdown and construction rollback.
pub const Embedded = struct {
    bridge: ?*Bridge = null,
    doc: native.Document = undefined,
    owner: g.Owner = undefined,
    host: ?*Host = null,

    pub fn open(self: *Embedded, app: *App, comptime Component: type, props: Component.Props) !*c.GtkWidget {
        return self.openWithSurfaces(app.owner, Bridge.fromWorker(app.worker), Component, props, &.{});
    }

    /// Pass null only for static content that needs no later executor commits.
    pub fn openWithSurfaces(self: *Embedded, owner: g.Owner, bridge: ?*Bridge, comptime Component: type, props: Component.Props, surfaces: []const SurfaceBinding) !*c.GtkWidget {
        return self.openWithRoot(owner, bridge, .column, Component, props, surfaces);
    }

    /// Mount the component's children directly into the container the shell needs.
    pub fn openWithRoot(self: *Embedded, owner: g.Owner, bridge: ?*Bridge, root_kind: native.Element, comptime Component: type, props: Component.Props, surfaces: []const SurfaceBinding) !*c.GtkWidget {
        if (self.host != null) return error.AlreadyMounted;
        self.bridge = bridge;
        self.doc = .init(owner.rt.allocator);
        errdefer self.doc.deinit();
        self.doc.hooks = zui.hooksWithReport(owner.rt, ui.report);
        const host = zv_gtk_new_embedded(native.sdk.version, input, self) orelse return error.NoGtkDisplay;
        errdefer zv_gtk_free(host);
        for (surfaces) |binding| zv_gtk_register_surface(host, binding.kind, binding.surface);
        self.owner = try owner.child();
        errdefer self.owner.deinit();

        try self.doc.bind(.{ .context = host, .apply = zv_gtk_apply });
        const root = try self.doc.createElement(root_kind);
        try self.doc.mount(root);
        try Component.mount(try self.owner.child(), &self.doc, root, null, props);
        try self.doc.commit();
        const widget = zv_gtk_root(host) orelse return error.MissingEmbeddedRoot;
        if (bridge) |b| try b.addDocument(&self.doc, self.owner);
        errdefer if (bridge) |b| b.removeDocument(&self.doc);
        try self.owner.onCleanup(self, release);
        self.host = host;
        return widget;
    }

    pub fn close(self: *Embedded) void {
        if (self.host != null) self.owner.deinit();
    }

    // Child scopes (including every generated listener) have already closed.
    fn release(self: *Embedded) void {
        zv_gtk_free(self.host.?);
        self.doc.deinit();
        if (self.bridge) |b| b.removeDocument(&self.doc);
        self.* = .{};
    }

    fn input(raw: ?*anyopaque, version: u32, event: *const native.sdk.Input) callconv(.c) c_int {
        if (version != native.sdk.version) return @backingInt(native.sdk.Answer.stop);
        const self: *Embedded = @ptrCast(@alignCast(raw.?));
        // Dispatch settles the shared graph and flushes the event target.
        // Sibling documents may now have pending writes but no queued work.
        defer if (self.bridge) |bridge| bridge.commitDocuments() catch |err| std.log.err("Maps document commit failed: {t}", .{err});
        const result = self.doc.answer(event);
        if (result == .stop) {
            if (self.doc.failure) |err| std.log.err("Maps component input failed: {t}", .{err});
        }
        return @backingInt(result);
    }
};

test "input settles a sibling even when the executor has no work left for GLib" {
    const t = std.testing;
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    var bridge: Bridge = .{ .rt = &rt, .worker = undefined, .source = undefined };
    var view: Embedded = .{ .bridge = &bridge, .doc = .init(t.allocator) };
    defer view.doc.deinit();
    var sibling = native.Document.init(t.allocator);
    defer sibling.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    view.doc.hooks = zui.hooks(&rt);
    try bridge.addDocument(&view.doc, owner);
    try bridge.addDocument(&sibling, owner);
    const button = try view.doc.createElement(.button);
    try view.doc.mount(button);
    const Update = struct {
        value: g.RwSignal(bool),
        doc: *native.Document,
        node: native.Node,

        fn click(self: @This(), _: *native.Document, _: native.Event) !void {
            try self.value.set(true);
        }

        fn key(_: void, _: *native.Document, event: native.Event) !void {
            if (event.data.keydown.key == .escape) event.preventDefault();
        }

        fn render(self: @This()) !void {
            try self.doc.setAttribute(self.node, .hidden, try self.value.get());
        }
    };
    const label = try sibling.createElement(.label);
    try sibling.mount(label);
    const update = Update{ .value = try .new(owner, false), .doc = &sibling, .node = label };
    _ = try g.RenderEffect.new(owner, update, Update.render);
    try zui.listen(owner, &view.doc, button, .click, update, Update.click);
    try zui.listen(owner, &view.doc, button, .keydown, {}, Update.key);
    try bridge.commitDocuments();
    const escape = try view.doc.inputFor(button, .{ .keydown = .{ .key = .escape } });
    try t.expectEqual(@backingInt(native.sdk.Answer.prevent), Embedded.input(&view, native.sdk.version, &escape));
    const event = try view.doc.inputFor(button, .click);
    try t.expectEqual(@backingInt(native.sdk.Answer.proceed), Embedded.input(&view, native.sdk.version, &event));
    try t.expect((try sibling.getAttribute(label, .hidden)).?);
    try t.expect(!rt.executor.hasWork());
    try t.expectEqual(0, sibling.batch.ops.items.len);
}
