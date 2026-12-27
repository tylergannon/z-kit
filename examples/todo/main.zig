const std = @import("std");
const ui = @import("z_kit").native;
const App = @import("todo").App;
pub const Row = @import("todo").Row;

pub const Host = opaque {};
pub extern fn zv_gtk_new(u32, *const fn (?*anyopaque, u32, *const ui.sdk.Input) callconv(.c) c_int, ?*anyopaque, [*:0]const u8, c_int, c_int) ?*Host;
pub extern fn zv_gtk_style([*:0]const u8) void;
pub extern fn zv_gtk_present(*Host) void;
pub extern fn zv_gtk_run(*Host) void;
pub extern fn zv_gtk_free(*Host) void;
pub extern fn zv_gtk_apply(?*anyopaque, u32, [*]const ui.sdk.Op, usize) c_int;

pub const Session = struct {
    doc: ui.Document,
    app: App = .{},
    failed: bool = false,

    pub fn input(context: ?*anyopaque, version: u32, event: *const ui.sdk.Input) callconv(.c) c_int {
        const self: *Session = @ptrCast(@alignCast(context.?));
        if (version != ui.sdk.version) {
            self.failed = true;
            std.log.err("unsupported GTK input ABI {d}", .{version});
            return 1;
        }
        const answer = self.doc.answer(event);
        if (answer == .stop) {
            self.failed = true;
            std.log.err("todo input failed: {?t}", .{self.doc.failure});
        }
        return @backingInt(answer);
    }

    /// One failed action is no reason to lose the list.
    fn report(_: ?*anyopaque, err: anyerror) void {
        std.log.err("todo action failed: {t}", .{err});
    }

    pub fn open(self: *Session) !*Host {
        const host = zv_gtk_new(ui.sdk.version, input, self, "Z-Kit Todo", 680, 480) orelse {
            std.log.err("could not open a GTK display", .{});
            return error.NoGtkDisplay;
        };
        errdefer zv_gtk_free(host);
        zv_gtk_style(".todo { padding: 18px; }");
        self.doc.hooks.report = report;
        try self.doc.bind(.{ .context = host, .apply = zv_gtk_apply });
        try self.app.mount(&self.doc);
        try self.doc.commit();
        return host;
    }
};

pub fn main() !void {
    var debug: std.heap.DebugAllocator(.{}) = .init;
    defer _ = debug.deinit();
    var session: Session = .{ .doc = .init(debug.allocator()) };
    defer session.doc.deinit();
    const host = try session.open();
    defer zv_gtk_free(host);
    zv_gtk_present(host);
    zv_gtk_run(host);
    if (session.failed) return error.TodoFailed;
}
