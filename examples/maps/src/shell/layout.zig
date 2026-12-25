//! Its own file so a new panel or switch of the window is added here and not in `state.zig`.
//!
//! Which parts of the window are on show, and how much room there is for them. No GTK.
const g = @import("reactive_graph");

pub const Layout = struct {
    readout: g.RwSignal(bool),
    overview: g.RwSignal(bool),
    compare: g.RwSignal(bool),
    /// The header shows the Offline Areas button even when there are no areas yet.
    regions: g.RwSignal(bool),
    /// The sidebar is open.
    sidebar: g.RwSignal(bool),
    /// How wide the window is, in window units; zero until it is on screen.
    /// A narrow window folds the sidebar away to keep the map and its controls in reach.
    width: g.RwSignal(u16),
    /// The window has room for the sidebar beside a usable map and whatever else is open.
    room: g.RwSignal(bool),
    /// The user opened the sidebar in a window too narrow for it; it shows anyway.
    forced: g.RwSignal(bool),

    pub fn init(owner: g.Owner) !Layout {
        return .{
            .readout = try .new(owner, false),
            .overview = try .new(owner, false),
            .compare = try .new(owner, false),
            .regions = try .new(owner, false),
            .sidebar = try .new(owner, true),
            .width = try .new(owner, 0),
            .room = try .new(owner, true),
            .forced = try .new(owner, false),
        };
    }

    /// Whether the sidebar is on show: switched on, and either fitting or insisted on.
    pub fn sidebarOn(layout: *const Layout) !bool {
        return try layout.sidebar.get() and (try layout.room.get() or try layout.forced.get());
    }
};
