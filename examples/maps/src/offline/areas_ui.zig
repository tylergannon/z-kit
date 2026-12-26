//! Adapts the Maps area model to the typed views of the areas list and the frame card.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const areas_mod = @import("areas.zig");
const state = @import("../state.zig");
const ui = @import("../ui.zig");
const Window = @import("../shell/window.zig").Window;
const ButtonView = @import("offline/AreasButton.zui");
const PanelView = @import("offline/OfflinePanel.zui");
const Row = @import("offline/OfflineRow.zui");
const Frame = @import("offline/FrameCard.zui");

comptime {
    std.debug.assert(areas_mod.max_name_bytes == @sizeOf(@FieldType(Frame.Name, "buffer")));
}

/// The Offline Areas button in the header and the list that opens from it.
pub const Panel = struct {
    app: *state.App,
    model: *areas_mod.Areas,
    window: *Window,
    records: Row.Records = .empty,

    pub fn init(app: *state.App, window: *Window) Panel {
        return .{ .app = app, .model = &app.areas, .window = window };
    }

    pub fn props(self: *Panel, owner: g.Owner) !ButtonView.Props {
        const app = self.app;
        try owner.onCleanup(self, dropRecords);
        _ = try g.watch(owner, self, asked, open, false);
        _ = try g.watch(owner, self, isOpen, onOpen, false);
        return .{
            .shown = try .new(owner, self, buttonShown),
            .open = self.model.panel_open,
            .busy = try .new(owner, self.model, areas_mod.Areas.busy),
            .panel = .{
                .availability = switch (app.areas.closed) {
                    inline else => |v| @field(PanelView.Availability, @tagName(v)),
                },
                .loaded = app.areas.loaded.split()[0],
                .records = try .new(owner, self, snapshot),
                .usage = try .new(owner, self, usage),
                .refusal = try .new(owner, self, refusal),
                .offline_only = app.prefs.offline_only.split()[0],
                .action = try .init(owner, .{self}, act),
            },
        };
    }

    fn dropRecords(self: *Panel) void {
        self.records.deinit(self.app.rt.allocator);
    }

    // Each keyed component keeps just its id and a Memo. No slice into a
    // worker result survives replacement of the store's manifest.
    fn snapshot(self: *Panel) !Row.Snapshot {
        const list = try self.model.list();
        const revision = try self.model.rev.getUntracked();
        try self.records.ensureTotalCapacity(self.app.rt.allocator, list.len);
        self.records.clearRetainingCapacity();
        for (list) |*info| {
            const progress = info.progress;
            const phase = self.model.phase(info);
            var a: Row.Area = .{
                .phase = switch (phase) {
                    inline else => |v| @field(Row.Phase, @tagName(v)),
                },
                .updating = info.updating,
                .fault = if (self.model.faultOf(info.id)) |fault| fault.words() else null,
                .fraction = if (progress.total_tiles == 0) 0 else @as(f64, @floatFromInt(progress.done_tiles)) / @as(f64, @floatFromInt(progress.total_tiles)),
            };
            a.title.len = info.title_len;
            @memcpy(a.title.buffer[0..a.title.len], info.name());
            var when: [64]u8 = undefined;
            var buf: [32]u8 = undefined;
            _ = try std.fmt.bufPrint(&a.size, "{s}", .{areas_mod.sizeText(&buf, progress.bytes)});
            _ = try std.fmt.bufPrint(&a.detail, "{s} on disk · {s} · zoom {d}–{d}", .{
                std.mem.sliceTo(&a.size, 0), day(&when, info.updated_at), info.spec.min_zoom, info.spec.max_zoom,
            });
            _ = areas_mod.countText(&a.done, progress.done_tiles);
            _ = areas_mod.countText(&a.total, progress.total_tiles);
            self.records.putAssumeCapacityNoClobber(info.id, a);
        }
        return .{ .items = &self.records, .revision = revision };
    }

    fn usage(self: *Panel) !PanelView.Usage {
        const totals = try self.model.totals.get();
        var value: PanelView.Usage = .{};
        var buf: [32]u8 = undefined;
        _ = try std.fmt.bufPrint(&value.areas, "{s}", .{areas_mod.sizeText(&buf, totals.areas)});
        _ = try std.fmt.bufPrint(&value.browsed, "{s}", .{areas_mod.sizeText(&buf, try self.app.cache.used.get())});
        if (totals.free) |free| _ = try std.fmt.bufPrint(&value.free, "{s}", .{areas_mod.sizeText(&buf, free)});
        return value;
    }

    fn refusal(self: *Panel) ![]const u8 {
        return (try self.model.said.get()).words();
    }

    fn act(context: struct { *Panel }, action: Row.Action) !void {
        const self = context[0];
        const model = self.model;
        ui.report(switch (action) {
            .add => blk: {
                try model.panel_open.set(false);
                break :blk model.startFraming();
            },
            .go => |id| model.goTo(id),
            .pause => |id| model.pause(id),
            .download => |id| model.download(id),
            .update => |id| model.update(id),
            .cancel => |id| model.cancel(id),
            .delete => |id| model.remove(id),
            .focus_name => |entry| {
                try self.window.doc.perform(entry, .focus);
                return self.window.doc.perform(entry, .select_all);
            },
            .rename => |change| model.rename(change.id, change.name.slice()),
        });
    }

    fn asked(self: *Panel) anyerror!u32 {
        return self.model.asked.get();
    }

    /// Preferences asked for the list, or a map's notice did.
    fn open(self: *Panel, _: u32, _: ?u32) anyerror!void {
        try self.model.panel_open.set(true);
    }

    /// The button is there when asked for in the menu, and whenever there is an area to look after.
    fn buttonShown(self: *Panel) anyerror!bool {
        const wanted = try self.app.layout.regions.get();
        const any = (try self.model.list()).len != 0;
        return wanted or any or try self.model.panel_open.get();
    }

    fn isOpen(self: *Panel) anyerror!bool {
        return self.model.panel_open.get();
    }

    fn onOpen(self: *Panel, now: bool, _: ?bool) anyerror!void {
        if (!now) return;
        ui.report(self.model.refresh());
        if (self.app.cache.net) |net| ui.report(net.measure());
    }

    /// The day an area was last downloaded whole, in this computer's own time.
    fn day(buf: []u8, unix: i64) []const u8 {
        if (unix == 0) return "Not whole yet";
        const when = c.g_date_time_new_from_unix_local(unix) orelse return "Updated";
        defer c.g_date_time_unref(when);
        const text = c.g_date_time_format(when, "%-e %b %Y") orelse return "Updated";
        defer c.g_free(text);
        return std.fmt.bufPrint(buf, "Updated {s}", .{std.mem.span(text)}) catch "Updated";
    }
};

/// The card for framing a new area over the main map. It is there while there is a preview.
pub const FrameCard = struct {
    app: *state.App,
    window: *Window,
    draft: g.RwSignal(Frame.Name) = undefined,

    pub fn props(self: *FrameCard, owner: g.Owner) !Frame.Props {
        self.draft = try .new(owner, .{});
        return .{
            .preview = try .new(owner, self, preview),
            .saving = self.app.areas.saving.split()[0],
            .offline_only = self.app.prefs.offline_only.split()[0],
            .draft = self.draft,
            .action = try .init(owner, .{self}, act),
            .width = areas_mod.card_width,
        };
    }

    pub fn shown(app: *state.App) !bool {
        return (try app.areas.preview.get()) != null;
    }

    /// A deferred effect, so that the card is in the document by then.
    pub fn watch(self: *FrameCard, owner: g.Owner, on: g.Memo(bool)) !void {
        _ = try g.Effect.new(owner, .{ self, on }, start);
    }

    fn start(context: struct { *FrameCard, g.Memo(bool) }) !void {
        const self, const on = context;
        if (!try on.get()) return;
        try self.draft.set(.{});
        try self.window.perform("area-name", .focus);
    }

    fn wide(self: *FrameCard) !bool {
        const pane = try self.app.panes[0].get() orelse return true;
        return (try pane.size.get()).w >= areas_mod.narrow_below;
    }

    fn preview(self: *FrameCard) !Frame.Preview {
        const model = &self.app.areas;
        const frame = try model.preview.get() orelse return .{};
        const totals = try model.totals.get();
        var p: Frame.Preview = .{
            .ground = frame.bounds != null,
            .allowed = frame.allowed,
            .space = if (totals.free) |free| free >= frame.bytes else true,
            .low = !try self.wide(),
            .refusal = (try model.said.get()).words(),
        };
        var n: [16]u8 = undefined;
        var r: [24]u8 = undefined;
        var f: [32]u8 = undefined;
        _ = try std.fmt.bufPrint(&p.estimate, "Roughly {s} ({s} tiles)", .{ areas_mod.rough(&r, frame.bytes), areas_mod.countText(&n, frame.tiles) });
        if (totals.free) |free| {
            _ = try std.fmt.bufPrint(&p.disk, "Free on this disk: {s}", .{areas_mod.sizeText(&f, free)});
        } else {
            _ = try std.fmt.bufPrint(&p.disk, "Free room on this disk could not be told.", .{});
        }
        return p;
    }

    fn act(context: struct { *FrameCard }, action: Frame.Action) !void {
        const self = context[0];
        ui.report(switch (action) {
            .cancel => self.app.areas.stopFraming(),
            .download => |name| self.app.areas.save(name.slice()),
        });
    }
};
