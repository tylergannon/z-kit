//! Mounts the save-status component in the Maps window.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const Embedded = @import("../zui_embed.zig").Embedded;
const component = @import("shell/SaveNotice.zui");
const App = @import("../state.zig").App;
const Saving = @import("../session/saving.zig").Saving;

pub const SaveNotice = struct {
    embedded: Embedded = .{},
    owner: ?g.Owner = null,
    display_path: ?[*:0]u8 = null,

    pub fn open(self: *SaveNotice, app: *App) !*c.GtkWidget {
        if (self.owner != null) return error.AlreadyMounted;
        const owner = try app.owner.child();
        self.owner = owner;
        errdefer self.close();
        // Convert a native filename to valid UTF-8 and keep it alive through Session.deinit.
        self.display_path = if (app.saving.path) |path| c.g_filename_display_name(path) else null;
        return self.embedded.open(app, component, .{
            .saving = try g.Memo(component.Saving).new(owner, app.saving.now.split()[0], project),
            .path = if (self.display_path) |path| std.mem.span(path) else "",
            .offline_forced = app.saving.offline_forced,
        });
    }

    pub fn close(self: *SaveNotice) void {
        self.embedded.close();
        if (self.owner) |owner| owner.deinit();
        if (self.display_path) |path| c.g_free(path);
        self.* = .{};
    }

    fn project(source: g.ReadSignal(Saving)) !component.Saving {
        return switch (try source.get()) {
            inline else => |status| @field(component.Saving, @tagName(status)),
        };
    }
};
