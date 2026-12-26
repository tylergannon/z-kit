//! The dropped pin card, measurement bar and Undo notice for point tools.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const state = @import("../state.zig");
const guides_ui = @import("../guides/guides_ui.zig");
const guides_mod = @import("../guides/guides.zig");
const ui = @import("../ui.zig");
const tools = @import("tools.zig");
const App = state.App;
const Window = @import("../shell/window.zig").Window;
const PinView = @import("points/PinCard.zui");
const MeasureView = @import("points/MeasureBar.zui");
const ToastView = @import("points/Toast.zui");

fn coordinates(buf: []u8, lat: f64, lon: f64) [:0]const u8 {
    return std.fmt.bufPrintSentinel(buf, "{d:.5}, {d:.5}", .{ lat, lon }, 0) catch "";
}

const AppAction = struct { app: *App };

/// The card for the dropped pin selected in either map.
pub const PinCard = struct {
    pub const width = 300;

    app: *App,
    window: *Window,

    pub fn props(self: *PinCard, owner: g.Owner) !PinView.Props {
        return .{
            .keeper = try guides_ui.keeperModel(owner, self.app, self, subject),
            .pin = try .new(owner, self.app, view),
            .edit = try .newWithCompare(owner, self.app, edit, samePin),
            .address = try .new(owner, self.app.tools.pin_here, address),
            .action = try .init(owner, PinAction{ .card = self }, act),
        };
    }

    fn subject(self: *PinCard) anyerror!guides_mod.Subject {
        const card = try self.app.tools.card.get() orelse return .none;
        return .{ .pin = card.id };
    }

    fn view(app: *App) !?PinView.View {
        const card = try app.tools.card.get() orelse return null;
        var pins = try app.tools.pins.read();
        defer pins.deinit();
        const pin = for (pins.value.list.slice()) |*pin| {
            if (pin.id == card.id) break pin;
        } else return null;
        const saving = try app.saving.now.get();
        const in_file = pin.id < (try app.saving.in_file.get()).pins;
        const uses = try app.guides.usesOf(.{ .kind = .pin, .id = pin.id });
        return .{
            .lat = pin.lat,
            .lon = pin.lon,
            .status = if (!pin.saved) .temporary else if (pin.brought) .brought else if (in_file or saving == .fine) .saved else if (saving.locks()) .locked else .pending,
            .moving = card.moving,
            .confirm = card.confirm,
            .home = uses.home,
            .work = uses.work,
            .guides = uses.guides,
        };
    }

    fn edit(app: *App) !PinView.Edit {
        const card = try app.tools.card.get() orelse return .{};
        var pins = try app.tools.pins.read();
        defer pins.deinit();
        const pin = for (pins.value.list.slice()) |*pin| {
            if (pin.id == card.id) break pin;
        } else return .{};
        var fields: PinView.Edit = .{ .id = pin.id };
        @memcpy(fields.name[0..pin.name.len], pin.name.text());
        @memcpy(fields.note[0..pin.note.len], pin.note.text());
        return fields;
    }

    // Preserve what the user is typing, including spaces that the model trims.
    // A different pin seeds its own name and note.
    fn samePin(old: PinView.Edit, new: PinView.Edit) bool {
        return old.id == new.id;
    }

    fn address(source: @FieldType(tools.Tools, "pin_here")) !PinView.Address {
        return switch (try source.get()) {
            .ready => |value| ready: {
                var words: [161]u8 = @splat(0);
                @memcpy(words[0..value.len], value.text());
                break :ready .{ .ready = words };
            },
            inline else => |_, tag| @unionInit(PinView.Address, @tagName(tag), {}),
        };
    }

    const PinAction = struct { card: *PinCard };

    fn act(context: PinAction, action: PinView.Action) !void {
        ui.report(context.card.apply(action));
    }

    fn apply(self: *PinCard, action: PinView.Action) !void {
        const model = &self.app.tools;
        const card = try model.card.getUntracked() orelse return;
        switch (action) {
            .close => try model.closeCard(),
            .name => |name| try model.rename(card.id, name),
            .note => |note| try model.setNote(card.id, note),
            .move => try model.setMoving(!card.moving),
            .remove => try model.askRemove(card.id),
            .retry => try model.retryAddress(),
            .save, .copy, .to, .from => {
                const pin = (try model.pinById(card.id)) orelse return;
                switch (action) {
                    .save => try model.setSaved(card.id, !pin.saved or pin.brought),
                    .copy => {
                        var buf: [64]u8 = undefined;
                        self.window.copy(coordinates(&buf, pin.lat, pin.lon).ptr);
                        try model.tell(.copied);
                    },
                    .to => try self.app.directions(.end, pin.lat, pin.lon, pin.title()),
                    .from => try self.app.directions(.start, pin.lat, pin.lon, pin.title()),
                    else => unreachable,
                }
            },
        }
    }
};

/// Shown over the map while measuring: the total, and the ways out.
pub const MeasureBar = struct {
    pub fn props(owner: g.Owner, app: *App) !MeasureView.Props {
        return .{
            .measure = try .new(owner, app, measure),
            .action = try .init(owner, AppAction{ .app = app }, act),
        };
    }

    fn measure(app: *App) !MeasureView.Measurement {
        const m = try app.tools.measure.get();
        var result: MeasureView.Measurement = .{ .on = m.on, .count = m.len };
        if (!m.on or m.len < 2) return result;
        const units = try app.prefs.units.get();
        _ = tools.length(result.total[0..47], m.total(), units);
        if (m.len > 2) _ = tools.length(result.last[0..47], m.leg(m.len - 1), units);
        return result;
    }

    fn act(context: AppAction, action: MeasureView.Action) !void {
        const app = context.app;
        ui.report(switch (action) {
            .undo => app.tools.undoPoint(),
            .clear => app.tools.clearMeasure(),
            .done => app.tools.endMeasure(),
        });
    }
};

/// A short word after something was done, at the foot of the map, with Undo.
pub const Toast = struct {
    app: *App,
    timer: c.guint = 0,

    pub fn props(self: *Toast, owner: g.Owner) !ToastView.Props {
        _ = try g.RenderEffect.new(owner, self, schedule);
        return .{
            .notice = try .new(owner, self.app.tools.toast.split()[0], notice),
            .undo = try .init(owner, AppAction{ .app = self.app }, undo),
        };
    }

    pub fn deinit(self: *Toast) void {
        self.cancelTimer();
    }

    fn notice(source: g.ReadSignal(?tools.Toast)) !?ToastView.Kind {
        const toast = try source.get() orelse return null;
        return switch (toast.kind) {
            inline else => |kind| @field(ToastView.Kind, @tagName(kind)),
        };
    }

    fn undo(context: AppAction, _: void) !void {
        ui.report(context.app.tools.undo());
    }

    fn cancelTimer(self: *Toast) void {
        if (self.timer != 0) _ = c.g_source_remove(self.timer);
        self.timer = 0;
    }

    fn schedule(self: *Toast) !void {
        const toast = try self.app.tools.toast.get();
        self.cancelTimer();
        const said = toast orelse return;
        const ms: c.guint = switch (said.kind) {
            .pin_removed, .search_near => 9000,
            .pins_full, .points_full, .pin_stays => 6000,
            .pin_restored, .copied => 2200,
        };
        self.timer = c.g_timeout_add(ms, expire, self);
    }

    fn expire(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Toast = @ptrCast(@alignCast(data.?));
        self.timer = 0;
        ui.report(self.app.tools.hush());
        return 0;
    }
};
