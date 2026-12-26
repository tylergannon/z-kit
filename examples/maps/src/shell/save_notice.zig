//! Mounts the save-status component in the Maps window.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const native = @import("z_kit").native;
const zui = @import("zui_rt");
const component = @import("shell/SaveNotice.zui");
const App = @import("../state.zig").App;

const Host = opaque {};
extern fn zv_gtk_new_embedded(u32, *const fn (?*anyopaque, u32, *const native.sdk.Input) callconv(.c) c_int, ?*anyopaque) ?*Host;
extern fn zv_gtk_root(*Host) ?*c.GtkWidget;
extern fn zv_gtk_free(*Host) void;
extern fn zv_gtk_apply(?*anyopaque, u32, [*]const native.sdk.Op, usize) c_int;

pub const SaveNotice = struct {
    app: *App = undefined,
    doc: native.Document = undefined,
    owner: g.Owner = undefined,
    host: ?*Host = null,
    display_path: ?[*:0]u8 = null,
    explanation: [1024]u8 = undefined,
    file: [1024]u8 = undefined,

    /// The host and the generated component borrow this view at a stable address.
    pub fn open(self: *SaveNotice, app: *App) !*c.GtkWidget {
        self.app = app;
        // GTK file names may contain bytes that cannot be used as Document text.
        self.display_path = if (app.saving.path) |path| c.g_filename_display_name(path) else null;
        errdefer if (self.display_path) |path| c.g_free(path);

        self.doc = .init(app.rt.allocator);
        errdefer self.doc.deinit();
        self.doc.hooks = zui.hooks(app.rt);
        const host = zv_gtk_new_embedded(native.sdk.version, input, &self.doc) orelse return error.NoGtkDisplay;
        errdefer zv_gtk_free(host);
        self.owner = try app.owner.child();
        errdefer self.owner.deinit();

        try self.doc.bind(.{ .context = host, .apply = zv_gtk_apply });
        const root = try self.doc.createElement(.column);
        try self.doc.mount(root);
        try component.mount(try self.owner.child(), &self.doc, root, null, .{ .context = self, .read = read });
        try self.doc.commit();
        const widget = zv_gtk_root(host) orelse return error.MissingSaveNoticeRoot;
        self.host = host;
        return widget;
    }

    pub fn close(self: *SaveNotice) void {
        const host = self.host orelse return;
        self.owner.deinit();
        zv_gtk_free(host);
        self.doc.deinit();
        if (self.display_path) |path| c.g_free(path);
        self.* = .{};
    }

    fn input(raw: ?*anyopaque, version: u32, event: *const native.sdk.Input) callconv(.c) c_int {
        const doc: *native.Document = @ptrCast(@alignCast(raw.?));
        if (version != native.sdk.version) return 1;
        doc.dispatch(event.*) catch |err| {
            std.log.err("Save Notice input failed: {t}", .{err});
            return 1;
        };
        return 0;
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
