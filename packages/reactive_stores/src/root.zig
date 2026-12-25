//! Exposes the UI-thread store API on reactive_graph with a fixed test roster.
//! Projections are copyable descriptions, never retained interior pointers.
//! See README.md for lifetime conventions.
pub const Vec = @import("vec.zig").Vec;
pub const ReadGuard = @import("store_field.zig").ReadGuard;
pub const WriteGuard = @import("store_field.zig").WriteGuard;
const view = @import("view.zig");
pub const Store = view.Store;
pub const ArcStore = view.ArcStore;
pub const Field = view.Field;
pub const ArcField = view.ArcField;
pub const Subfield = view.Subfield;
pub const AtIndex = view.AtIndex;
pub const AtKeyed = view.AtKeyed;

test {
    _ = @import("tests/projection.zig");
    _ = @import("tests/keyed.zig");
    _ = @import("tests/attachment.zig");
    _ = @import("tests/patch.zig");
    _ = @import("tests/guards.zig");
}
