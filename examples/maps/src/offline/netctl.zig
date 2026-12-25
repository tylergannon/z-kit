//! Its own file so the tile store's network and disk switches are thrown in one place, off the lock's thread.
//!
//! Carries the user's network and disk choices to the tile store.
//!
//! Offline is closed at once, in the switch's own handler on the window's thread: the store's switch only
//! flips its own flags and waits for nothing, so from the moment the user
//! asks, no new transfer is admitted, whatever the workers are busy with.
//!
//! The disk calls (the cache limit, emptying it, measuring it) take the
//! store's lock, so those go to a worker, one at a time; choices made
//! meanwhile are picked up when it comes back.
const std = @import("std");
const g = @import("reactive_graph");
const wt = @import("world_tiles");
const state = @import("../state.zig");

/// What the tile store has been told about its size. `in_force_mb` is zero
/// until a limit has been taken; `refused_mb` is a limit it would not take.
pub const CacheLimit = struct { in_force_mb: u32 = 0, refused_mb: ?u32 = null };

/// What the app holds of the tile store: its size, its trouble, its network.
pub const Cache = struct {
    /// Carries the offline switch and the cache limit to the tile store. Set by
    /// `main` when there is a store.
    net: ?*Net = null,
    /// Bytes of disk the temporary map cache holds, as last measured.
    used: g.RwSignal(u64),
    /// The cache's last change (its limit, or emptying it) failed.
    problem: g.RwSignal(bool),
    /// Counts each time a map view has had a picture arrive, which is when
    /// the cache on disk may have grown.
    touched: g.RwSignal(u32),
    /// The cache limit the store has in force, and one it refused, told together.
    limit: g.RwSignal(CacheLimit),
    /// Counts each time the tile store has finished going online or offline.
    epoch: g.RwSignal(u32),
    /// The search and routing services are still changing between online and offline.
    switching: g.RwSignal(bool),

    pub fn init(owner: g.Owner) !Cache {
        return .{
            .used = try .new(owner, 0),
            .problem = try .new(owner, false),
            .touched = try .new(owner, 0),
            .limit = try .new(owner, .{}),
            .epoch = try .new(owner, 0),
            .switching = try .new(owner, false),
        };
    }
};

pub const Net = struct {
    app: *state.App,
    store: *wt.store.Store,
    /// What the store was last told.
    offline: bool,
    /// The limit the store has taken. Zero until the first one is applied.
    cap_mb: u32,
    /// A limit the store refused: not sent again until the user picks another.
    cap_refused: ?u32 = null,
    /// The last disk call that was not a new limit (emptying, measuring) failed.
    failed: bool = false,
    busy: bool = false,
    want_clear: bool = false,
    want_measure: bool = true,

    const Order = struct {
        store: *wt.store.Store,
        cap_mb: ?u32,
        clear: bool,
    };

    /// `net` must stay at this address. The store starts in the state the
    /// restored preferences ask for; nothing is in flight yet, so that is instant.
    pub fn start(net: *Net, app: *state.App, store: *wt.store.Store) !void {
        const offline = try app.prefs.offline_only.getUntracked();
        store.setOffline(offline);
        net.* = .{ .app = app, .store = store, .offline = offline, .cap_mb = 0 };
        _ = try g.watch(app.owner, net, wanted, changed, true);
    }

    const Wanted = struct { offline: bool, cap_mb: u32 };

    fn wanted(net: *Net) anyerror!Wanted {
        return .{ .offline = try net.app.prefs.offline_only.get(), .cap_mb = try net.app.prefs.cache_cap_mb.get() };
    }

    /// Runs a turn after the preference changes. The switch in Preferences has
    /// by then already called `setOffline`; this catches any other writer.
    fn changed(net: *Net, want: Wanted, _: ?Wanted) anyerror!void {
        try net.setOffline(want.offline);
        try net.sync();
    }

    /// Closes or opens the network now, before returning. Called straight from
    /// the switch's handler, so no transfer is admitted between the user's
    /// click and the store hearing of it. Flags only: it waits for nothing.
    pub fn setOffline(net: *Net, offline: bool) !void {
        if (offline == net.offline) return;
        net.store.setOffline(offline);
        net.offline = offline;
        // Views may now ask again for what was refused, or stop asking.
        try net.app.cache.epoch.set(try net.app.cache.epoch.getUntracked() +% 1);
    }

    /// Empties the temporary map cache. Saved offline regions are not touched.
    pub fn clear(net: *Net) !void {
        net.want_clear = true;
        try net.sync();
    }

    /// Asks how much disk the cache holds now; `App.cache.used` gets the answer.
    pub fn measure(net: *Net) !void {
        net.want_measure = true;
        try net.sync();
    }

    /// Tells the app what the store has in force and what it refused, together.
    fn publish(net: *Net) !void {
        const limit: CacheLimit = .{ .in_force_mb = net.cap_mb, .refused_mb = net.cap_refused };
        if (!std.meta.eql(limit, try net.app.cache.limit.getUntracked())) try net.app.cache.limit.set(limit);
        try state.Prefs.choose(net.app.cache.problem, net.cap_refused != null or net.failed);
    }

    fn sync(net: *Net) !void {
        if (net.busy) return;
        const cap = try net.app.prefs.cache_cap_mb.getUntracked();
        if (cap == net.cap_mb and net.cap_refused != null) {
            // Back on the limit that is in force: nothing is being refused any more,
            // and the one that was may be asked for again later.
            net.cap_refused = null;
            try net.publish();
        }
        const order: Order = .{
            .store = net.store,
            .cap_mb = if (cap != net.cap_mb and cap != net.cap_refused) cap else null,
            .clear = net.want_clear,
        };
        if (order.cap_mb == null and !order.clear and !net.want_measure) return;
        _ = try net.app.worker.submitScoped(net.app.owner, Order, u64, order, Landing{ .net = net, .order = order }, work, Landing.land);
        net.busy = true;
        net.want_clear = false;
        net.want_measure = false;
    }

    /// On a worker. Returns the bytes the temporary cache holds afterwards.
    fn work(_: g.Control, order: *const Order) anyerror!u64 {
        const store = order.store;
        if (order.cap_mb) |mb| try store.setMaxBytes(@as(u64, mb) << 20);
        if (order.clear) try store.clearTemporaryCache();
        return store.diskUsageBytes();
    }

    const Landing = struct {
        net: *Net,
        order: Order,

        fn land(l: Landing, result: anyerror!u64) anyerror!void {
            const net = l.net;
            net.busy = false;
            if (result) |bytes| {
                // Only now is the limit known to be in force.
                if (l.order.cap_mb) |mb| {
                    net.cap_mb = mb;
                    net.cap_refused = null;
                }
                net.failed = false;
                try state.Prefs.choose(net.app.cache.used, bytes);
                // A limit the store refused stays refused, and stays said, until the
                // user picks one it takes or goes back to the one in force:
                // measuring the cache does not make it so.
                try net.publish();
            } else |err| {
                std.log.warn("the map cache did not take a change: {t}", .{err});
                // Said plainly in Preferences, and not sent again as it stands.
                if (l.order.cap_mb) |mb| {
                    net.cap_refused = mb;
                } else net.failed = true;
                try net.publish();
            }
            try net.sync();
        }
    };
};
