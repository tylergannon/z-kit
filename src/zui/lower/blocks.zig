//! Owns branch and row scopes handed to recursive body lowering.
const src = @import("../source.zig");
const syntax = @import("../syntax.zig");
const plan = @import("../plan.zig");

pub fn conditional(s: *src.Source, site: plan.Site, _: plan.Scope, _: []const syntax.Arm, _: plan.LowerBody) src.Error![]const plan.Arm {
    return s.unsupported(site.span.start, "if block");
}
pub fn each(s: *src.Source, site: plan.Site, _: plan.Scope, _: syntax.Each, _: plan.LowerBody) src.Error!plan.Each {
    return s.unsupported(site.span.start, "keyed each block");
}
pub fn snippet(s: *src.Source, site: plan.Site, _: plan.Scope, _: syntax.Snippet, _: plan.LowerBody) src.Error!plan.Snippet {
    return s.unsupported(site.span.start, "snippet");
}
pub fn render(s: *src.Source, _: plan.Scope, span: src.Span) src.Error!plan.Expr {
    return s.unsupported(span.start, "render");
}
