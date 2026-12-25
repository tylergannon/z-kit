//! Emits branch, row and snippet functions against the shared body writer.
const src = @import("../source.zig");
const plan = @import("../plan.zig");
const out = @import("writer.zig");

pub fn conditional(w: *out.Writer, _: out.Pass, site: plan.Site, _: []const plan.Arm, _: []const u8, _: []const u8, _: out.Body) src.Error!void {
    return w.unsupported(site, "if block");
}
pub fn each(w: *out.Writer, _: out.Pass, site: plan.Site, _: plan.Each, _: []const u8, _: []const u8, _: out.Body) src.Error!void {
    return w.unsupported(site, "keyed each block");
}
pub fn snippet(w: *out.Writer, _: out.Pass, site: plan.Site, _: plan.Snippet, _: out.Body) src.Error!void {
    return w.unsupported(site, "snippet");
}
pub fn render(w: *out.Writer, _: out.Pass, site: plan.Site, _: plan.Expr, _: []const u8, _: []const u8) src.Error!void {
    return w.unsupported(site, "render");
}
