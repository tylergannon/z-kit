//! What the notice about saving is told.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const component = @import("shell/SaveNotice.zui");
const App = @import("../state.zig").App;
const Saving = @import("../session/saving.zig").Saving;

pub const SaveNotice = struct {
    display_path: ?[*:0]u8 = null,

    pub fn props(self: *SaveNotice, owner: g.Owner, app: *App) !component.Props {
        // A native filename as valid UTF-8, kept until `close`.
        self.display_path = if (app.saving.path) |path| c.g_filename_display_name(path) else null;
        return .{
            .saving = try .new(owner, app.saving.now.split()[0], project),
            .path = if (self.display_path) |path| std.mem.span(path) else "",
            .offline_forced = app.saving.offline_forced,
        };
    }

    pub fn close(self: *SaveNotice) void {
        if (self.display_path) |path| c.g_free(path);
        self.* = .{};
    }

    fn project(source: g.ReadSignal(Saving)) !component.Saving {
        return switch (try source.get()) {
            inline else => |status| @field(component.Saving, @tagName(status)),
        };
    }
};
