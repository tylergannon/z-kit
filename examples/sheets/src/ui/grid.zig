//! Owns the sheet widget tree when grid presentation changes.
const c = @import("c");
const g = @import("reactive_graph");
const Grid = @import("../model/grid.zig").Grid;
const History = @import("../model/history.zig").History;
const Engine = @import("../recalc/engine.zig").Engine;
const Viewport = @import("viewport.zig").Viewport;
const Editor = @import("editor.zig").Editor;

pub const GridView = struct {
    owner: g.Owner,
    grid: *Grid,
    history: *History,
    engine: *Engine,
    viewport: Viewport = .{},
    editor: Editor = .{},

    pub fn init(owner: g.Owner, grid: *Grid, history: *History, engine: *Engine) !GridView {
        return .{ .owner = try owner.child(), .grid = grid, .history = history, .engine = engine };
    }

    pub fn deinit(self: *GridView) void {
        self.owner.deinit();
    }

    /// The window owns all child widgets until destruction.
    pub fn mount(_: *GridView, window: *c.GtkWindow) void {
        const area = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0);
        c.gtk_widget_add_css_class(area, "sheet-grid");
        c.gtk_window_set_child(window, area);
    }
};
