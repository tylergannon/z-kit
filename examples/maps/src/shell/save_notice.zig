//! Owns the band that says saved places and settings are not being written to disk.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const state = @import("../state.zig");
const ui = @import("../ui.zig");
const App = state.App;

/// A band across the top of the window that says, for as long as it is so,
/// that saved places and settings are not being written to disk: why, that
/// the file was not touched, and where the file is. Trips have their own
/// files and are kept all the same, so it does not say "nothing". A Save that seems to work while
/// nothing is kept would be worse than no Save.
pub const SaveNotice = struct {
    app: *App,
    root: *c.GtkWidget,
    title: *c.GtkWidget,
    why: *c.GtkWidget,
    file: *c.GtkWidget,

    pub fn build(self: *SaveNotice, app: *App) void {
        self.* = .{
            .app = app,
            .root = ui.box(c.GTK_ORIENTATION_VERTICAL, 2),
            .title = ui.label("", "save-notice-title"),
            .why = ui.label("", null),
            .file = ui.label("", "save-notice-file"),
        };
        ui.addClass(self.root, "save-notice");
        c.gtk_widget_set_visible(self.root, 0);
        for ([_]*c.GtkWidget{ self.title, self.why, self.file }) |line| {
            c.gtk_label_set_wrap(@ptrCast(line), 1);
            c.gtk_label_set_wrap_mode(@ptrCast(line), c.PANGO_WRAP_WORD_CHAR);
            c.gtk_label_set_selectable(@ptrCast(line), 1);
            c.gtk_widget_set_can_focus(line, 0);
            ui.append(self.root, line);
        }
    }

    pub fn watch(self: *SaveNotice) !void {
        _ = try g.RenderEffect.new(self.app.owner, self, show);
    }

    fn show(self: *SaveNotice) anyerror!void {
        const saving = try self.app.saving.now.get();
        c.gtk_widget_set_visible(self.root, @intFromBool(saving != .fine));
        if (saving == .fine) return;
        ui.setText(self.title, if (saving.locks())
            "Changes to saved places and settings won\u{2019}t be kept in this window. Trips are still saved."
        else
            "Your last change has not been saved yet.");
        const file_is = "The file that holds your saved places and settings ";
        const untouched = " It has been left exactly as it is.";
        ui.setTextFmt(self.why, "{s}{s}", .{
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
        const path: []const u8 = if (self.app.saving.path) |file| std.mem.span(file) else "";
        c.gtk_widget_set_visible(self.file, @intFromBool(path.len != 0));
        // What to do about it, where there is something to do.
        const next = "To save again: close Maps, repair the file or move it aside, and open Maps again.";
        switch (saving) {
            .no_copy => ui.setTextFmt(self.file, "File: {s}\nThe copy would be: {s}.pre-w4.bak\nTo save again: close Maps, make room for that copy, and open Maps again.", .{ path, path }),
            .unreadable, .damaged, .newer => ui.setTextFmt(self.file, "File: {s}\n" ++ next, .{path}),
            else => ui.setTextFmt(self.file, "File: {s}", .{path}),
        }
    }
};
