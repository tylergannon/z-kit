const ui = @import("z_kit").native;
const desktop = @import("desktop");
pub const Widget = opaque {};
pub extern fn zv_gtk_widget(*desktop.Host, ui.sdk.Ref) ?*Widget;
pub extern fn zv_gtk_tick() void;
pub extern fn zv_gtk_mapped(*Widget) bool;
pub extern fn zv_gtk_focused(*desktop.Host, *Widget) bool;
pub extern fn zv_gtk_select(*Widget, c_int, c_int) void;
pub extern fn zv_gtk_selection(*Widget, *c_int, *c_int) bool;
pub extern fn zv_gtk_caret(*Widget) c_int;
pub extern fn zv_gtk_text(*Widget) [*:0]const u8;
pub extern fn zv_gtk_first(*Widget) ?*Widget;
pub extern fn zv_gtk_next(*Widget) ?*Widget;
pub extern fn zv_gtk_sensitive(*Widget) bool;
pub extern fn zv_gtk_checked(*Widget) bool;
pub extern fn zv_gtk_watch(*?*Widget) void;
pub extern fn zv_gtk_unwatch(*?*Widget) void;

pub const Stats = extern struct {
    slots: usize,
    capacity: usize,
    live: usize,
    batches: usize,
    edits: usize,
    toggles: usize,
    suppressed: usize,
    clicks: usize,
    keys: usize,
    focuses: usize,
    blurs: usize,
};
pub extern fn zv_gtk_stats(*desktop.Host) Stats;
