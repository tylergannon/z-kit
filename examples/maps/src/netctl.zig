//! Carries the user's network and disk choices to the tile store.
//!
//! The store's calls can wait: going offline returns only once every transfer
//! under way has stopped, and the others take the store's lock. So none of them
//! runs on the window's thread. One job at a time goes to a worker; choices made
//! meanwhile are picked up when it comes back, so two quick flips of a switch
//! can never land in the wrong order.
const std = @import("std");
const g = @import("reactive_graph");
const wt = @import("world_tiles");
const state = @import("state.zig");

pub const Net = struct {
    app: *state.App,
    store: *wt.store.Store,
    /// What the store was last told.
    offline: bool,
    cap_mb: u32,
    busy: bool = false,
    want_clear: bool = false,
    want_measure: bool = true,

    const Order = struct {
        store: *wt.store.Store,
        offline: ?bool,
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

    fn changed(net: *Net, _: Wanted, _: ?Wanted) anyerror!void {
        try net.sync();
    }

    /// Empties the temporary map cache. Saved offline regions are not touched.
    pub fn clear(net: *Net) !void {
        net.want_clear = true;
        try net.sync();
    }

    /// Asks how much disk the cache holds now; `App.cache_used` gets the answer.
    pub fn measure(net: *Net) !void {
        net.want_measure = true;
        try net.sync();
    }

    fn sync(net: *Net) !void {
        if (net.busy) return;
        const want: Wanted = .{
            .offline = try net.app.prefs.offline_only.getUntracked(),
            .cap_mb = try net.app.prefs.cache_cap_mb.getUntracked(),
        };
        const order: Order = .{
            .store = net.store,
            .offline = if (want.offline != net.offline) want.offline else null,
            .cap_mb = if (want.cap_mb != net.cap_mb) want.cap_mb else null,
            .clear = net.want_clear,
        };
        if (order.offline == null and order.cap_mb == null and !order.clear and !net.want_measure) return;
        _ = try net.app.worker.submitScoped(net.app.owner, Order, u64, order, Landing{ .net = net, .order = order }, work, Landing.land);
        net.busy = true;
        net.want_clear = false;
        net.want_measure = false;
    }

    /// On a worker. Returns the bytes the temporary cache holds afterwards.
    fn work(_: g.Control, order: *const Order) anyerror!u64 {
        const store = order.store;
        if (order.offline) |offline| store.setOffline(offline);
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
            if (l.order.offline) |offline| net.offline = offline;
            if (l.order.cap_mb) |mb| net.cap_mb = mb;
            if (result) |bytes| {
                try state.Prefs.choose(net.app.cache_used, bytes);
            } else |err| std.log.warn("the map cache did not take a change: {t}", .{err});
            // The store has switched: views may ask again for what was refused.
            if (l.order.offline != null) try net.app.net_epoch.set(try net.app.net_epoch.getUntracked() +% 1);
            try net.sync();
        }
    };
};
