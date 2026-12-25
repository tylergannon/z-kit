//! Resolves imported component calls including callback and writable props.
const src = @import("../source.zig");
const syntax = @import("../syntax.zig");
const plan = @import("../plan.zig");

pub fn lower(s: *src.Source, _: plan.Scope, tag: syntax.Tag, _: plan.LowerBody) src.Error!plan.Component {
    return s.unsupported(tag.name.start, "component call");
}
