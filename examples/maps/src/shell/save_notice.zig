//! Mounts the save-status component in the Maps window.
const std = @import("std");
const c = @import("c");
const Embedded = @import("../zui_embed.zig").Embedded;
const component = @import("shell/SaveNotice.zui");
const App = @import("../state.zig").App;

pub const SaveNotice = struct {
    app: *App = undefined,
    embedded: Embedded = .{},
    display_path: ?[*:0]u8 = null,
    explanation: [1024]u8 = undefined,
    file: [1024]u8 = undefined,

    /// The host and the generated component borrow this view at a stable address.
    pub fn open(self: *SaveNotice, app: *App) !*c.GtkWidget {
        if (self.embedded.host != null) return error.AlreadyMounted;
        self.app = app;
        // GTK file names may contain bytes that cannot be used as Document text.
        self.display_path = if (app.saving.path) |path| c.g_filename_display_name(path) else null;
        errdefer self.close();
        return self.embedded.open(app, component, .{ .context = self, .read = read });
    }

    pub fn close(self: *SaveNotice) void {
        self.embedded.close();
        if (self.display_path) |path| c.g_free(path);
        self.* = .{};
    }

    fn read(raw: *anyopaque) anyerror!component.Content {
        const self: *SaveNotice = @ptrCast(@alignCast(raw));
        const saving = try self.app.saving.now.get();
        if (saving == .fine) return .{};
        const title = if (saving.locks())
            "Changes to saved places and settings won\u{2019}t be kept in this window. Trips are still saved."
        else
            "Your last change has not been saved yet.";
        const file_is = "The file that holds your saved places and settings ";
        const untouched = " It has been left exactly as it is.";
        const explanation = try std.fmt.bufPrint(&self.explanation, "{s}{s}", .{
            switch (saving) {
                .fine => unreachable,
                .not_written => file_is ++ "could not be written. Maps will try again the next time something changes.",
                .unreadable => file_is ++ "is there but could not be opened." ++ untouched,
                .damaged => file_is ++ "is damaged or incomplete." ++ untouched ++ " What could be read from it is shown.",
                .newer => file_is ++ "was written by a newer version of Maps." ++ untouched,
                .no_copy => "Your saved places are in an older format, and a safety copy could not be made before updating the file." ++ untouched,
                .changed_elsewhere => "Another window of Maps changed the file that holds your saved places and settings. It has been left as that window wrote it. Close this window and open Maps again to carry on from there.",
            },
            if (self.app.saving.offline_forced) " Offline Only is on because that setting could not be read; you can switch it off in Preferences." else "",
        });
        const path = if (self.display_path) |display| std.mem.span(display) else "";
        if (path.len == 0) return .{ .title = title, .explanation = explanation };
        const next = "To save again: close Maps, repair the file or move it aside, and open Maps again.";
        const file = switch (saving) {
            .no_copy => std.fmt.bufPrint(&self.file, "File: {s}\nThe copy would be: {s}.pre-w4.bak\nTo save again: close Maps, make room for that copy, and open Maps again.", .{ path, path }),
            .unreadable, .damaged, .newer => std.fmt.bufPrint(&self.file, "File: {s}\n" ++ next, .{path}),
            else => std.fmt.bufPrint(&self.file, "File: {s}", .{path}),
        } catch "";
        return .{ .title = title, .explanation = explanation, .file = file };
    }
};
