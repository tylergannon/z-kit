//! Per-open lifetime and Maps actions for the Preferences window.
const c = @import("c");
const g = @import("reactive_graph");
const prefs = @import("../prefs.zig");
const App = @import("../state.zig").App;
const ui = @import("../ui.zig");
const areas = @import("../offline/areas.zig");
const Embedded = @import("../zui_embed.zig").Embedded;
const View = @import("shell/PrefsDialog.zui");

pub const PrefsDialog = struct {
    app: *App,
    parent: *c.GtkWidget,
    owner: ?g.Owner = null,
    embedded: Embedded = .{},
    dark: g.RwSignal(bool) = undefined,
    timer: c.guint = 0,
    closing: c.guint = 0,
    manage_after_close: bool = false,

    pub fn init(app: *App, parent: *c.GtkWidget) PrefsDialog {
        return .{ .app = app, .parent = parent };
    }

    /// The shell keeps this at a stable address until close.
    pub fn open(self: *PrefsDialog) !void {
        if (self.closing != 0) self.close();
        if (self.owner != null) {
            const doc = &self.embedded.doc;
            const window = doc.getElementById("preferences") orelse return error.MissingPreferences;
            try doc.perform(window, .focus);
            return doc.commit();
        }

        const app = self.app;
        const p = &app.prefs;
        const owner = try app.owner.child();
        errdefer owner.deinit();
        self.dark = try .new(owner, (try app.looks.shown.getUntracked()).dark);
        _ = try g.watch(owner, self, touched, onTouched, false);

        const anchor = try self.embedded.open(app, View, .{
            .dark = self.dark.split()[0],
            .theme = try choice(owner, prefs.Theme, p.theme),
            .style = try choice(owner, prefs.MapStyle, p.style),
            .units = try choice(owner, prefs.Units, p.units),
            .wheel = try choice(owner, prefs.Wheel, p.wheel),
            .reduced_motion = p.reduced_motion.split()[0],
            .system_calm = p.system_calm.split()[0],
            .offline = p.offline_only.split()[0],
            .cap_mb = p.cache_cap_mb.split()[0],
            .min_mb = prefs.Prefs.min_cache_mb,
            .max_mb = prefs.Prefs.max_cache_mb,
            .has_store = app.cache.net != null,
            .availability = switch (app.areas.closed) {
                inline else => |value| @field(View.Availability, @tagName(value)),
            },
            .storage = try .new(owner, app, storage),
            .action = try .init(owner, self, act),
        });
        // The embedded root has no visible content. Its mapped parent gives
        // <window> the transient relationship and frame clock of Maps.
        ui.append(self.parent, anchor);
        self.owner = owner;
        if (app.cache.net) |net| ui.report(net.measure());
    }

    pub fn close(self: *PrefsDialog) void {
        const owner = self.owner orelse return;
        self.owner = null;
        if (self.closing != 0) _ = c.g_source_remove(self.closing);
        self.closing = 0;
        self.manage_after_close = false;
        if (self.timer != 0) _ = c.g_source_remove(self.timer);
        self.timer = 0;
        self.embedded.close();
        owner.deinit();
    }

    /// Follow the look the shell has actually painted, not a pending choice.
    pub fn dress(self: *PrefsDialog, dark: bool) void {
        if (self.owner != null) ui.report(prefs.Prefs.choose(self.dark, dark));
    }

    fn choice(owner: g.Owner, comptime E: type, signal: g.RwSignal(E)) !View.Choice {
        const names = comptime blk: {
            var list: []const u8 = "";
            for (0..@typeInfo(E).@"enum".field_names.len) |i| {
                const item: E = @fromBackingInt(@intCast(i));
                list = list ++ (if (i == 0) "" else "\n") ++ item.label();
            }
            break :blk list;
        };
        const Index = struct {
            fn read(value: g.ReadSignal(E)) !u32 {
                return @backingInt(try value.get());
            }
        };
        return .{ .names = names, .index = try .new(owner, signal.split()[0], Index.read) };
    }

    fn storage(app: *App) !View.Storage {
        const limit = try app.cache.limit.get();
        const used = try app.cache.used.get();
        const kept = try app.areas.totals.get();
        return .{
            .count = (try app.areas.list()).len,
            .empty = used == 0,
            .problem = try app.cache.problem.get(),
            .refused_mb = limit.refused_mb,
            .in_force_mb = limit.in_force_mb,
            .browsed = size(used),
            .kept = size(kept.areas),
        };
    }

    // Use the same units and rounding as the Offline Areas panel.
    fn size(bytes: u64) [32]u8 {
        var buf: [32]u8 = undefined;
        const words = areas.sizeText(&buf, bytes);
        var result: [32]u8 = @splat(0);
        @memcpy(result[0..words.len], words);
        return result;
    }

    fn pick(comptime E: type, signal: g.RwSignal(E), index: u32) !void {
        if (index < @typeInfo(E).@"enum".field_names.len)
            try prefs.Prefs.choose(signal, @as(E, @fromBackingInt(@intCast(index))));
    }

    fn act(self: *PrefsDialog, action: View.Action) !void {
        if (self.owner == null or self.closing != 0) return;
        const app = self.app;
        const p = &app.prefs;
        switch (action) {
            .theme => |index| try pick(prefs.Theme, p.theme, index),
            .style => |index| try pick(prefs.MapStyle, p.style, index),
            .units => |index| try pick(prefs.Units, p.units, index),
            .wheel => |index| try pick(prefs.Wheel, p.wheel, index),
            .motion => |calm| try prefs.Prefs.choose(p.reduced_motion, calm),
            .offline => |on| {
                // Stop network work before notifying any other observers.
                if (app.cache.net) |net| ui.report(net.setOffline(on));
                try prefs.Prefs.choose(p.offline_only, on);
            },
            .cap => |mb| try p.setCacheCap(mb),
            .clear => if (app.cache.net) |net| try net.clear(),
            .manage, .close => {
                // The Document and GTK host must survive their input dispatch.
                self.manage_after_close = action == .manage;
                self.closing = c.g_idle_add(onClosed, self);
            },
        }
    }

    fn onClosed(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *PrefsDialog = @ptrCast(@alignCast(data.?));
        self.closing = 0;
        const manage = self.manage_after_close;
        self.close();
        // The popover belongs to Maps. Opening it while Preferences still
        // owns the keyboard would dismiss it again when this window closes.
        if (manage) ui.report(self.app.areas.openPanel());
        return 0;
    }

    fn touched(self: *PrefsDialog) !u32 {
        return self.app.cache.touched.get();
    }

    /// Measure once per burst of tile arrivals, only while the dialog is open.
    fn onTouched(self: *PrefsDialog, _: u32, _: ?u32) !void {
        if (self.timer == 0) self.timer = c.g_timeout_add(1000, onMeasure, self);
    }

    fn onMeasure(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *PrefsDialog = @ptrCast(@alignCast(data.?));
        self.timer = 0;
        if (self.app.cache.net) |net| ui.report(net.measure());
        return 0;
    }
};

test "Preferences confirms the current cache usage and distinguishes switch and window toggles" {
    const t = @import("std").testing;
    const Probe = struct {
        last: ?View.Action = null,

        fn record(self: *@This(), action: View.Action) !void {
            self.last = action;
        }

        fn storage(used: g.RwSignal(u64)) !View.Storage {
            const bytes = try used.get();
            return .{
                .count = 1,
                .empty = bytes == 0,
                .problem = false,
                .refused_mb = null,
                .in_force_mb = 256,
                .browsed = PrefsDialog.size(bytes),
                .kept = PrefsDialog.size(640_000),
            };
        }
    };
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    var doc = @import("z_kit").native.Document.init(t.allocator);
    defer doc.deinit();
    doc.hooks = @import("zui_rt").hooks(&rt);
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    var p: prefs.Prefs = undefined;
    try p.init(owner);
    var probe: Probe = .{};
    const used = try g.RwSignal(u64).new(owner, 0);
    const root = try doc.createElement(.column);
    try doc.mount(root);
    try View.mount(owner, &doc, root, null, .{
        .dark = p.system_dark.split()[0],
        .theme = try PrefsDialog.choice(owner, prefs.Theme, p.theme),
        .style = try PrefsDialog.choice(owner, prefs.MapStyle, p.style),
        .units = try PrefsDialog.choice(owner, prefs.Units, p.units),
        .wheel = try PrefsDialog.choice(owner, prefs.Wheel, p.wheel),
        .reduced_motion = p.reduced_motion.split()[0],
        .system_calm = p.system_calm.split()[0],
        .offline = p.offline_only.split()[0],
        .cap_mb = p.cache_cap_mb.split()[0],
        .min_mb = prefs.Prefs.min_cache_mb,
        .max_mb = prefs.Prefs.max_cache_mb,
        .has_store = true,
        .availability = .open,
        .storage = try .new(owner, used, Probe.storage),
        .action = try .init(owner, &probe, Probe.record),
    });
    try doc.commit();

    const clear = doc.getElementById("clear").?;
    const keep = doc.getElementById("keep").?;
    const usage = (try doc.getFirstChild(doc.getElementById("usage").?)).?;
    try t.expect((try doc.getAttribute(clear, .disabled)).?);
    try used.set(12_400_000);
    try rt.executor.runUntilIdle();
    try doc.commit();
    try t.expect(!(try doc.getAttribute(clear, .disabled)).?);
    try doc.dispatch(try doc.inputFor(clear, .click));
    try t.expectEqualStrings("Remove the 12.4 MB of map you have only looked at? Your offline areas (640 KB) are not touched.", try doc.getText(usage));
    try doc.dispatch(try doc.inputFor(keep, .click));
    try t.expect((try doc.getAttribute(keep, .hidden)).?);
    try t.expect(probe.last == null);
    try doc.dispatch(try doc.inputFor(clear, .click));
    try doc.dispatch(try doc.inputFor(clear, .click));
    try t.expect(probe.last.? == .clear);

    const units = doc.getElementById("units").?;
    try t.expectEqualStrings("Kilometres\nMiles", (try doc.getAttribute(units, .choices)).?);
    try doc.dispatch(try doc.inputFor(units, .{ .change = .{ .index = 1 } }));
    try t.expectEqual(1, probe.last.?.units);

    const offline = doc.getElementById("offline").?;
    try doc.dispatch(try doc.inputFor(offline, .{ .toggle = true }));
    try doc.dispatch(try doc.inputFor(offline, .{ .toggle = false }));
    try t.expect(!probe.last.?.offline);
    const key = try doc.inputFor(offline, .{ .keydown = .{ .key = .character, .modifiers = .{ .ctrl = true }, .character = 'w' } });
    try t.expectEqual(.prevent, doc.answer(&key));
    try t.expect(probe.last.? == .close);
    probe.last = null;
    try doc.dispatch(try doc.inputFor(doc.getElementById("preferences").?, .{ .toggle = false }));
    try t.expect(probe.last.? == .close);
}
