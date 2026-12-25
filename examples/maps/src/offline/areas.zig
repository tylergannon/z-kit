//! Offline areas: parts of the world map the user frames, names and keeps on
//! this computer.
//!
//! The tile store's manifest is the one record of which areas exist and how
//! far each has got. This file holds a copy of that list for the screen, taken
//! afresh at the end of every call made to the store, and nothing else about an
//! area except what only this run knows: whether a download is going right now
//! and why the last one stopped.
//!
//! Every call to the store runs on a worker. A download is a chain: one job
//! fetches one tile, and when it comes back the next is sent. Each area has its
//! own chain, so areas download side by side and pausing one leaves the rest alone.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const wt = @import("world_tiles");
const geo = @import("../geo.zig");
const state = @import("../state.zig");
const R = wt.regions;

pub const Info = R.Info;
pub const Bounds = R.Bounds;
/// Every area holds these zoom levels. Closer views are drawn from level 14.
pub const min_zoom = 0;
pub const max_zoom = 14;
pub const max_name_bytes = R.max_name_bytes;

/// What the workers share. Owned by `main`, declared before the worker, so it
/// is still there for a job that outlives the app's own state.
pub const Base = struct {
    store: *wt.store.Store,
    /// The cache folder, for asking how much room its disk has. May be empty.
    dir: [:0]const u8 = "",
    /// A wait before each tile, so a download can be watched in a test.
    delay_ms: u32 = 0,
    lock: std.Io.Mutex = .init,
    /// Counts the lists taken, in the order they were taken.
    stamp: u64 = 0,
    /// Areas the user said to delete or cancel, from the asking until the store
    /// has done it. Kept here and not with the app's state, so an order given
    /// just before the window closed is still carried out. The window's thread only.
    discards: std.AutoArrayHashMapUnmanaged(u64, Discard) = .empty,

    pub const Discard = enum { cancel, delete };

    /// After the worker has joined every job and before the store closes: what
    /// was asked to go and has not gone yet goes now. `gpa` is the app's own.
    pub fn finish(base: *Base, gpa: std.mem.Allocator) void {
        for (base.discards.keys(), base.discards.values()) |id, what| switch (what) {
            // Gone already, or whole already, is no fault at this point.
            .cancel => base.store.cancelRegion(id) catch {},
            .delete => base.store.deleteRegion(id) catch {},
        };
        base.discards.deinit(gpa);
        base.discards = .empty;
    }

    /// Bytes free on the cache folder's disk, if that can be told.
    fn freeBytes(base: *const Base) ?u64 {
        if (base.dir.len == 0) return null;
        const file = c.g_file_new_for_path(base.dir.ptr);
        defer c.g_object_unref(file);
        const info = c.g_file_query_filesystem_info(file, "filesystem::free", null, null) orelse return null;
        defer c.g_object_unref(info);
        if (c.g_file_info_has_attribute(info, "filesystem::free") == 0) return null;
        return c.g_file_info_get_attribute_uint64(info, "filesystem::free");
    }
};

/// Why there are no offline areas to show at all.
pub const Closed = enum {
    /// There is a store.
    open,
    /// No cache folder was asked for.
    none,
    /// Another Maps is running on the same cache folder.
    in_use,
    /// The folder could not be opened.
    broken,
};

/// Why an area's download stopped by itself.
pub const Fault = enum {
    /// Offline Only is on.
    offline,
    /// The map server did not answer, or asked us to slow down.
    no_server,
    /// The area turned out to be over the size one area may be.
    too_large,
    /// The disk or the cache folder refused.
    storage,

    fn of(err: anyerror) Fault {
        return switch (err) {
            error.Offline => .offline,
            error.RegionTooLarge => .too_large,
            error.RateLimited, error.Unavailable, error.Timeout, error.HttpStatus, error.NotFound, error.BadTemplate, error.Truncated, error.StreamTooLong, error.InvalidTile => .no_server,
            else => .storage,
        };
    }

    pub fn words(f: Fault) [:0]const u8 {
        return switch (f) {
            .offline => "Offline Only is on. Switch it off in Preferences, then Resume.",
            .no_server => "The map server could not be reached. What was saved is kept.",
            .too_large => "This area came to more than 50 MB. Delete it and frame a smaller one.",
            .storage => "The disk did not take the map. Check there is room, then try again.",
        };
    }
};

pub const Phase = enum { downloading, paused, ready, failed };

/// Something the user asked for that could not be done, said in the panel until the next ask.
pub const Said = enum {
    none,
    save_failed,
    save_too_big,
    rename_failed,
    delete_failed,
    cancel_failed,
    update_failed,
    list_failed,

    pub fn words(s: Said) [:0]const u8 {
        return switch (s) {
            .none => "",
            .save_failed => "The area could not be saved. Nothing was downloaded.",
            .save_too_big => "That frame is over the limit for one area. Nothing was downloaded.",
            .rename_failed => "The name could not be changed.",
            .delete_failed => "The area could not be deleted.",
            .cancel_failed => "The download could not be cancelled.",
            .update_failed => "The update could not be started.",
            .list_failed => "The list of offline areas could not be read.",
        };
    }
};

/// The frame on the map and what downloading it would take, before anything is fetched.
pub const Preview = struct {
    /// Where the frame is drawn, in window pixels of the main map.
    rect: geo.Rect,
    /// Null where the frame holds no ground a map can be made of.
    bounds: ?Bounds = null,
    tiles: u32 = 0,
    bytes: u64 = 0,
    /// Within the limit for one area.
    allowed: bool = false,
};

pub const Totals = struct {
    /// Bytes all offline areas hold together. A tile two areas share counts once.
    areas: u64 = 0,
    /// Bytes free on the disk, where that can be told.
    free: ?u64 = null,
};

const Name = struct {
    bytes: [max_name_bytes]u8 = @splat(0),
    len: usize = 0,

    fn from(text: []const u8) Name {
        var out: Name = .{};
        // Whole characters only: a name cut in the middle of one is not a name.
        var len = @min(text.len, max_name_bytes);
        while (len != 0 and len < text.len and text[len] & 0xC0 == 0x80) len -= 1;
        @memcpy(out.bytes[0..len], text[0..len]);
        out.len = len;
        return out;
    }

    fn slice(n: *const Name) []const u8 {
        return n.bytes[0..n.len];
    }
};

const Op = union(enum) {
    list,
    save: struct { name: Name, spec: R.Spec },
    rename: struct { id: u64, name: Name },
    delete: u64,
    cancel: u64,
    update: u64,
    /// One tile of one area.
    step: struct { id: u64, generation: u64 },
};

const Order = struct { base: *Base, op: Op };

const Result = struct {
    gpa: std.mem.Allocator,
    infos: []Info,
    stamp: u64,
    areas_bytes: u64,
    free: ?u64,
    /// What the store said to the op itself. The list above is good either way.
    refused: ?anyerror = null,
    saved: ?u64 = null,
    progress: ?R.Progress = null,

    pub fn deinit(r: *Result) void {
        r.gpa.free(r.infos);
        r.infos = &.{};
    }
};

/// What is to happen to an area once its running tile has come back.
const Then = enum { nothing, resume_, update, cancel, delete };

const Chain = struct {
    /// Which run of this area's chain this is: a tile that comes back for an earlier run is not acted on.
    ticket: u32,
    token: ?g.CancelToken = null,
    generation: u64,
    /// Asked to stop; the tile in hand has yet to come back.
    stopping: bool = false,
    then: Then = .nothing,
    fault: ?Fault = null,
};

pub const Areas = struct {
    app: *state.App,
    gpa: std.mem.Allocator,
    base: ?*Base = null,
    closed: Closed = .none,
    /// The store's list as last told, newest list wins. Read through `list`.
    infos: []Info = &.{},
    applied: u64 = 0,
    chains: std.AutoArrayHashMapUnmanaged(u64, Chain) = .empty,
    /// Areas the user paused and has not set going since. A save or an update
    /// that comes back late does not start one of these behind the user's back.
    held: std.AutoArrayHashMapUnmanaged(u64, void) = .empty,
    tickets: u32 = 0,
    /// Lists asked for and not yet back.
    listing: u32 = 0,
    /// Changes whenever the list or any chain does.
    rev: g.RwSignal(u32),
    /// The list has been read at least once.
    loaded: g.RwSignal(bool),
    totals: g.RwSignal(Totals),
    said: g.RwSignal(Said),
    /// The user is choosing a frame on the main map.
    framing: g.RwSignal(bool),
    /// An area is being saved from the frame.
    saving: g.RwSignal(bool),
    /// The frame and what it would take. Null while not framing.
    preview: g.Memo(?Preview),
    /// The panel is open: the map shows each area's outline.
    panel_open: g.RwSignal(bool),
    /// Counts each ask, from elsewhere in the app, for the panel to be opened.
    asked: g.RwSignal(u32),

    /// `areas` must stay at this address.
    pub fn init(areas: *Areas, app: *state.App, owner: g.Owner) !void {
        areas.* = .{
            .app = app,
            .gpa = owner.rt.allocator,
            .rev = try .new(owner, 0),
            .loaded = try .new(owner, false),
            .totals = try .new(owner, .{}),
            .said = try .new(owner, .none),
            .framing = try .new(owner, false),
            .saving = try .new(owner, false),
            .preview = undefined,
            .panel_open = try .new(owner, false),
            .asked = try .new(owner, 0),
        };
        areas.preview = try .new(owner, areas, computePreview);
    }

    /// After the app's owner has closed, which has called back every job.
    pub fn deinit(areas: *Areas) void {
        areas.gpa.free(areas.infos);
        areas.chains.deinit(areas.gpa);
        areas.held.deinit(areas.gpa);
        areas.infos = &.{};
    }

    /// Once, from `main`, when there is a store. Reads the list.
    pub fn attach(areas: *Areas, base: *Base) !void {
        areas.base = base;
        areas.closed = .open;
        try areas.refresh();
    }

    // ---- reading (tracked) ----

    pub fn list(areas: *Areas) ![]const Info {
        _ = try areas.rev.get();
        return areas.infos;
    }

    pub fn find(areas: *const Areas, id: u64) ?*const Info {
        for (areas.infos) |*info| if (info.id == id) return info;
        return null;
    }

    pub fn phase(areas: *const Areas, info: *const Info) Phase {
        const whole = info.progress.complete() and !info.updating;
        if (areas.chains.getPtr(info.id)) |chain| {
            if (chain.token != null and !chain.stopping) return .downloading;
            if (chain.then == .resume_ or chain.then == .update) return .downloading;
            // A fault from before the store made the area whole is history.
            if (!whole) if (chain.fault) |fault| return if (fault == .offline) .paused else .failed;
        }
        if (whole) return .ready;
        return if (info.state == .failed) .failed else .paused;
    }

    pub fn faultOf(areas: *const Areas, id: u64) ?Fault {
        return if (areas.chains.getPtr(id)) |chain| chain.fault else null;
    }

    /// How many areas are downloading right now.
    pub fn busy(areas: *Areas) !u32 {
        _ = try areas.rev.get();
        var n: u32 = 0;
        for (areas.infos) |*info| n += @intFromBool(areas.phase(info) == .downloading);
        return n;
    }

    /// Whether the ground at this spot is inside an area that is ready, or has an earlier copy.
    pub fn holds(areas: *const Areas, at: geo.World.LatLon) bool {
        for (areas.infos) |*info| {
            if (info.updated_at == 0) continue;
            if (inside(info.spec.bounds, at)) return true;
        }
        return false;
    }

    // ---- what event handlers may ask ----

    pub fn refresh(areas: *Areas) !void {
        try areas.send(.list, 0);
    }

    /// Opens the list of areas, wherever its button is.
    pub fn openPanel(areas: *Areas) !void {
        try areas.asked.set(try areas.asked.getUntracked() +% 1);
    }

    pub fn startFraming(areas: *Areas) !void {
        if (areas.base == null) return;
        try areas.said.set(.none);
        try areas.framing.set(true);
        // How much room the disk has may have changed since the list was read.
        try areas.refresh();
    }

    pub fn stopFraming(areas: *Areas) !void {
        try areas.framing.set(false);
    }

    /// Saves the frame as an area and starts fetching it. An empty name gets one made from where it is.
    pub fn save(areas: *Areas, typed: []const u8) !void {
        if (try areas.saving.getUntracked()) return;
        const preview = try areas.preview.getUntracked() orelse return;
        const bounds = preview.bounds orelse return;
        if (!preview.allowed) return areas.said.set(.save_too_big);
        var buf: [64]u8 = undefined;
        const trimmed = std.mem.trim(u8, typed, " \t");
        const name = if (trimmed.len != 0) trimmed else nameFor(&buf, bounds);
        try areas.send(.{ .save = .{ .name = .from(name), .spec = .{ .bounds = bounds, .min_zoom = min_zoom, .max_zoom = max_zoom } } }, 0);
        try areas.saving.set(true);
    }

    /// Resume, Retry: carry on fetching what is missing.
    pub fn download(areas: *Areas, id: u64) !void {
        try areas.ask(id, .resume_);
    }

    /// Stops after the tile in hand. Everything fetched so far is kept.
    pub fn pause(areas: *Areas, id: u64) !void {
        try areas.held.put(areas.gpa, id, {});
        const chain = areas.chains.getPtr(id) orelse return;
        chain.then = .nothing;
        if (chain.token) |token| {
            chain.stopping = true;
            token.cancel();
        }
        try areas.bump();
    }

    /// Throws away a first download that is not finished, or only the unfinished update of a ready area.
    pub fn cancel(areas: *Areas, id: u64) !void {
        try areas.ask(id, .cancel);
    }

    /// Fetches the area afresh. The copy already here stays in use until the new one is whole.
    pub fn update(areas: *Areas, id: u64) !void {
        try areas.ask(id, .update);
    }

    pub fn remove(areas: *Areas, id: u64) !void {
        try areas.ask(id, .delete);
    }

    pub fn rename(areas: *Areas, id: u64, typed: []const u8) !void {
        const name = std.mem.trim(u8, typed, " \t");
        const info = areas.find(id) orelse return;
        if (name.len == 0 or std.mem.eql(u8, name, info.name())) return;
        try areas.send(.{ .rename = .{ .id = id, .name = .from(name) } }, 0);
    }

    /// Flies the map in front to where the whole area shows.
    pub fn goTo(areas: *Areas, id: u64) !void {
        const info = areas.find(id) orelse return;
        const app = areas.app;
        const pane = try app.panes[try app.active_pane.getUntracked()].getUntracked() orelse try app.panes[0].getUntracked() orelse return;
        const fit = fitting(app.map.world, info.spec.bounds, try pane.size.getUntracked());
        try app.camera.jumpTo(fit.lat, fit.lon, fit.level);
    }

    // ---- the chains ----

    fn ask(areas: *Areas, id: u64, then: Then) !void {
        const base = areas.base orelse return;
        try areas.said.set(.none);
        switch (then) {
            .nothing => {},
            .resume_, .update => _ = areas.held.swapRemove(id),
            // Remembered until the store has done it, however the app's own state fares meanwhile.
            .cancel => try base.discards.put(areas.gpa, id, .cancel),
            .delete => try base.discards.put(areas.gpa, id, .delete),
        }
        if (areas.chains.getPtr(id)) |chain| {
            if (chain.token) |token| {
                // A tile is on its way: stop it, and do this when it has come back.
                if (then == .resume_ and !chain.stopping) return;
                chain.then = then;
                chain.stopping = true;
                token.cancel();
                return areas.bump();
            }
        }
        try areas.perform(id, then);
        try areas.bump();
    }

    /// With no tile of this area in flight.
    fn perform(areas: *Areas, id: u64, then: Then) !void {
        switch (then) {
            .nothing => {},
            .resume_ => {
                const info = areas.find(id) orelse return;
                if (info.progress.complete() and !info.updating) return;
                try areas.run(id, info.progress.generation);
            },
            .update => {
                _ = areas.chains.swapRemove(id);
                try areas.send(.{ .update = id }, 0);
            },
            .cancel => {
                _ = areas.chains.swapRemove(id);
                try areas.send(.{ .cancel = id }, 0);
            },
            .delete => {
                _ = areas.chains.swapRemove(id);
                try areas.send(.{ .delete = id }, 0);
            },
        }
    }

    /// Starts this area's chain from its first missing tile.
    fn run(areas: *Areas, id: u64, generation: u64) !void {
        areas.tickets +%= 1;
        const slot = try areas.chains.getOrPut(areas.gpa, id);
        slot.value_ptr.* = .{ .ticket = areas.tickets, .generation = generation };
        errdefer _ = areas.chains.swapRemove(id);
        try areas.step(id, slot.value_ptr);
    }

    fn step(areas: *Areas, id: u64, chain: *Chain) !void {
        const base = areas.base.?;
        const op: Op = .{ .step = .{ .id = id, .generation = chain.generation } };
        chain.token = null;
        chain.token = try areas.app.worker.submitScoped(areas.app.owner, Order, Result, .{ .base = base, .op = op }, Landing{ .areas = areas, .op = op, .ticket = chain.ticket }, work, Landing.land);
    }

    fn send(areas: *Areas, op: Op, ticket: u32) !void {
        const base = areas.base orelse return;
        _ = try areas.app.worker.submitScoped(areas.app.owner, Order, Result, .{ .base = base, .op = op }, Landing{ .areas = areas, .op = op, .ticket = ticket }, work, Landing.land);
        if (op == .list) areas.listing += 1;
    }

    fn bump(areas: *Areas) !void {
        try areas.rev.set(try areas.rev.getUntracked() +% 1);
    }

    /// On a worker.
    fn work(control: g.Control, order: *const Order) anyerror!Result {
        const base = order.base;
        const store = base.store;
        var out: Result = .{ .gpa = control.gpa, .infos = &.{}, .stamp = 0, .areas_bytes = 0, .free = null };
        switch (order.op) {
            .list => {},
            .save => |s| {
                if (store.saveRegion(s.name.slice(), s.spec)) |id| {
                    out.saved = id;
                } else |err| out.refused = err;
            },
            .rename => |r| store.renameRegion(r.id, r.name.slice()) catch |err| {
                out.refused = err;
            },
            .delete => |id| store.deleteRegion(id) catch |err| {
                out.refused = err;
            },
            .cancel => |id| store.cancelRegion(id) catch |err| {
                out.refused = err;
            },
            .update => |id| store.updateRegion(id) catch |err| {
                out.refused = err;
            },
            .step => |s| {
                var waited: u32 = 0;
                while (waited < base.delay_ms) : (waited += 10) {
                    try control.check();
                    control.io.sleep(.fromMilliseconds(10), .awake) catch {};
                }
                if (store.downloadRegion(s.id, .{ .max_tiles = 1, .expected_generation = s.generation, .cancel = control.flag })) |progress| {
                    out.progress = progress;
                } else |err| out.refused = err;
            },
        }
        {
            // The list and its number are taken together, so of two lists the
            // one with the higher number is the later look at the store.
            base.lock.lockUncancelable(control.io);
            defer base.lock.unlock(control.io);
            out.infos = try store.listRegions(control.gpa);
            base.stamp += 1;
            out.stamp = base.stamp;
        }
        errdefer out.deinit();
        out.areas_bytes = try store.protectedUsageBytes();
        out.free = base.freeBytes();
        return out;
    }

    const Landing = struct {
        areas: *Areas,
        op: Op,
        ticket: u32,

        fn land(l: Landing, result: anyerror!Result) anyerror!void {
            const areas = l.areas;
            if (l.op == .list) areas.listing -= 1;
            if (l.op == .save) try areas.saving.set(false);
            var r = result catch |err| {
                // Nothing came back: called off, or the list itself could not be read.
                switch (l.op) {
                    .step => |s| try areas.stopped(s.id, l.ticket, err),
                    else => if (err != error.Canceled) try areas.said.set(.list_failed),
                }
                return areas.bump();
            };
            defer r.deinit();
            // The store has answered: the order to discard is no longer owed.
            switch (l.op) {
                .cancel, .delete => |id| _ = areas.base.?.discards.swapRemove(id),
                else => {},
            }
            try areas.take(&r);
            switch (l.op) {
                .list => {},
                .save => if (r.saved) |id| {
                    try areas.framing.set(false);
                    try areas.begin(id);
                } else try areas.said.set(if (r.refused.? == error.RegionTooLarge or r.refused.? == error.TooManyTiles) .save_too_big else .save_failed),
                .rename => if (r.refused != null) try areas.said.set(.rename_failed),
                // Gone already is what was asked for.
                .delete => if (r.refused) |err| if (err != error.RegionNotFound) try areas.said.set(.delete_failed),
                .cancel => if (r.refused) |err| if (err != error.RegionNotFound and err != error.RegionComplete) try areas.said.set(.cancel_failed),
                .update => |id| if (r.refused == null) {
                    try areas.begin(id);
                } else try areas.said.set(.update_failed),
                .step => |s| if (r.refused) |err| try areas.stopped(s.id, l.ticket, err) else try areas.fetched(s.id, l.ticket, r.progress.?),
            }
            try areas.bump();
        }
    };

    /// A save or an update has come back: its download starts, unless the user
    /// has meanwhile seen the area in a newer list and paused it or set it going.
    fn begin(areas: *Areas, id: u64) !void {
        if (areas.held.contains(id) or areas.chains.contains(id)) return;
        if (areas.find(id)) |info| try areas.run(id, info.progress.generation);
    }

    /// Keeps the newer of this list and the one held.
    fn take(areas: *Areas, r: *Result) !void {
        if (r.stamp <= areas.applied) return;
        areas.applied = r.stamp;
        std.mem.swap([]Info, &areas.infos, &r.infos);
        // A chain whose area is gone has nothing to say.
        var i: usize = 0;
        while (i < areas.chains.count()) {
            const id = areas.chains.keys()[i];
            const chain = &areas.chains.values()[i];
            // Nor has one that only remembers a fault, once the store says the area is whole.
            const whole = if (areas.find(id)) |info| info.progress.complete() and !info.updating else true;
            if (whole and chain.token == null) {
                areas.chains.swapRemoveAt(i);
            } else i += 1;
        }
        i = 0;
        while (i < areas.held.count()) {
            if (areas.find(areas.held.keys()[i]) == null) areas.held.swapRemoveAt(i) else i += 1;
        }
        const totals: Totals = .{ .areas = r.areas_bytes, .free = r.free };
        if (!std.meta.eql(totals, try areas.totals.getUntracked())) try areas.totals.set(totals);
        if (!try areas.loaded.getUntracked()) try areas.loaded.set(true);
    }

    /// The chain's own tile, and no other, moves it on.
    fn mine(areas: *Areas, id: u64, ticket: u32) ?*Chain {
        const chain = areas.chains.getPtr(id) orelse return null;
        return if (chain.ticket == ticket) chain else null;
    }

    /// One tile of this area is saved.
    fn fetched(areas: *Areas, id: u64, ticket: u32, progress: R.Progress) !void {
        const chain = areas.mine(id, ticket) orelse return;
        chain.token = null;
        // A chain asked to stop never gets here: its tile is called back as cancelled, to `stopped`.
        if (progress.complete()) {
            _ = areas.chains.swapRemove(id);
            return;
        }
        areas.step(id, chain) catch |err| {
            chain.fault = .of(err);
            return;
        };
    }

    /// This area's tile came back without being saved.
    fn stopped(areas: *Areas, id: u64, ticket: u32, err: anyerror) !void {
        const chain = areas.mine(id, ticket) orelse return;
        chain.token = null;
        if (chain.stopping or err == error.Canceled) return areas.settle(id, chain);
        switch (err) {
            // The area was renewed, cancelled or deleted under this chain: the list
            // that came back with this answer already says what it is now.
            error.StaleGeneration, error.RegionNotFound => _ = areas.chains.swapRemove(id),
            else => chain.fault = .of(err),
        }
    }

    /// The chain was asked to stop and has: do what was waiting for that.
    fn settle(areas: *Areas, id: u64, chain: *Chain) !void {
        const then = chain.then;
        _ = areas.chains.swapRemove(id);
        // What the stopped tile left in the store, read before anything is decided from it.
        if (then == .nothing or then == .resume_) try areas.refresh();
        try areas.perform(id, then);
    }

    fn computePreview(areas: *Areas) anyerror!?Preview {
        if (!try areas.framing.get()) return null;
        const app = areas.app;
        const pane = try app.panes[0].get() orelse return null;
        const size = try pane.size.get();
        const cam = try pane.camera.get();
        const rect = frameOn(size);
        var out: Preview = .{ .rect = rect };
        const bounds = boundsOf(app.map.world, cam, size, rect) orelse return out;
        const plan = R.estimate(.{ .bounds = bounds, .min_zoom = min_zoom, .max_zoom = max_zoom }) catch return out;
        out.bounds = bounds;
        out.tiles = plan.total_tiles;
        out.bytes = plan.estimated_bytes;
        out.allowed = plan.allowed;
        return out;
    }
};

// ---- geometry and words, on their own so they can be tested ----

/// Room the frame card takes at the side of a wide map, or at the foot of a narrow one.
pub const card_width = 340;
pub const narrow_below = 780;

/// Where the frame sits in a map of this size: clear of the card, with a margin all round.
pub fn frameOn(size: geo.Size) geo.Rect {
    const margin = std.math.clamp(@min(size.w, size.h) * 0.08, 20, 72);
    var rect: geo.Rect = .{ .x0 = margin, .y0 = margin, .x1 = size.w - margin, .y1 = size.h - margin };
    if (size.w >= narrow_below) {
        rect.x1 = size.w - card_width - 24 - margin;
    } else {
        rect.y1 = size.h - @min(size.h * 0.6, 470) - margin;
    }
    // A window too small for both still gets a frame of some size.
    rect.x1 = @max(rect.x1, rect.x0 + 40);
    rect.y1 = @max(rect.y1, rect.y0 + 40);
    return rect;
}

/// The ground inside a rectangle of the window. West greater than east means it crosses the date line.
pub fn boundsOf(world: geo.World, cam: geo.Camera, size: geo.Size, rect: geo.Rect) ?Bounds {
    const nw = cam.toSpot(size, .{ .x = rect.x0, .y = rect.y0 });
    const se = cam.toSpot(size, .{ .x = rect.x1, .y = rect.y1 });
    const top = world.latLon(nw);
    const bottom = world.latLon(se);
    const limit = geo.World.max_lat;
    var out: Bounds = .{
        .west = top.lon,
        .east = bottom.lon,
        .north = std.math.clamp(top.lat, -limit, limit),
        .south = std.math.clamp(bottom.lat, -limit, limit),
    };
    if (se.x - nw.x >= world.width()) {
        // Wider than the planet: all of it, once.
        out.west = -180;
        out.east = 180;
    } else if (out.east == -180) out.east = 180;
    if (!(out.south < out.north) or out.west == out.east) return null;
    return out;
}

/// Where these bounds lie in a window, as the copy of them nearest the camera.
/// Clamped a little way outside the window, so an edge that is off it stays off it.
pub fn onScreen(world: geo.World, cam: geo.Camera, view: geo.Size, b: Bounds) geo.Rect {
    const span = spanOf(b);
    const middle = world.fromLatLon(.{ .lat = 0, .lon = b.west + span / 2 });
    const cx = world.nearest(cam.x, middle.x);
    const half = span / 360.0 * world.width() / 2;
    const top = world.fromLatLon(.{ .lat = b.north, .lon = 0 }).y;
    const bottom = world.fromLatLon(.{ .lat = b.south, .lon = 0 }).y;
    const zoom: f64 = cam.zoom;
    const reach = 64.0;
    return .{
        .x0 = @floatCast(std.math.clamp((cx - half - cam.x) * zoom + view.w / 2, -reach, view.w + reach)),
        .x1 = @floatCast(std.math.clamp((cx + half - cam.x) * zoom + view.w / 2, -reach, view.w + reach)),
        .y0 = @floatCast(std.math.clamp((top - cam.y) * zoom + view.h / 2, -reach, view.h + reach)),
        .y1 = @floatCast(std.math.clamp((bottom - cam.y) * zoom + view.h / 2, -reach, view.h + reach)),
    };
}

pub fn inside(b: Bounds, at: geo.World.LatLon) bool {
    if (at.lat > b.north or at.lat < b.south) return false;
    return if (b.west <= b.east) at.lon >= b.west and at.lon <= b.east else at.lon >= b.west or at.lon <= b.east;
}

/// Degrees of longitude the bounds span, going east from their west edge.
pub fn spanOf(b: Bounds) f64 {
    const span = @mod(b.east - b.west, 360.0);
    return if (span == 0) 360 else span;
}

pub const Fit = struct { lat: f64, lon: f64, level: f32 };

/// The view of a map this size that shows the whole of these bounds, with a little air.
pub fn fitting(world: geo.World, b: Bounds, size: geo.Size) Fit {
    const span = spanOf(b);
    const lon = @mod(b.west + span / 2 + 180.0, 360.0) - 180.0;
    const top = world.unit(world.fromLatLon(.{ .lat = b.north, .lon = 0 })).y;
    const bottom = world.unit(world.fromLatLon(.{ .lat = b.south, .lon = 0 })).y;
    const mid = world.latLon(world.fromUnit(.{ .x = 0.5, .y = (top + bottom) / 2 }));
    const room_w = @max(120, @as(f64, size.w) * 0.8);
    const room_h = @max(120, @as(f64, size.h) * 0.8);
    const across = @max(1e-9, span / 360.0) * 512.0;
    const down = @max(1e-9, bottom - top) * 512.0;
    const level = @log2(@min(room_w / across, room_h / down));
    return .{ .lat = mid.lat, .lon = lon, .level = @floatCast(std.math.clamp(level, geo.World.min_level, geo.World.max_level)) };
}

/// A name for an area the user did not name: where its middle is.
pub fn nameFor(buf: []u8, b: Bounds) []const u8 {
    const lat = (b.north + b.south) / 2;
    const lon = @mod(b.west + spanOf(b) / 2 + 180.0, 360.0) - 180.0;
    return std.fmt.bufPrint(buf, "Area near {d:.2}\u{00B0}{s} {d:.2}\u{00B0}{s}", .{ @abs(lat), if (lat < 0) "S" else "N", @abs(lon), if (lon < 0) "W" else "E" }) catch "Area";
}

/// "1,234": a count the eye can take in.
pub fn countText(buf: []u8, n: u64) []const u8 {
    var digits: [24]u8 = undefined;
    const plain = std.fmt.bufPrint(&digits, "{d}", .{n}) catch unreachable;
    var len: usize = 0;
    for (plain, 0..) |digit, i| {
        if (i != 0 and (plain.len - i) % 3 == 0) {
            buf[len] = ',';
            len += 1;
        }
        buf[len] = digit;
        len += 1;
    }
    return buf[0..len];
}

/// A size as it was measured: "640 KB", "12.4 MB", "1.3 GB".
pub fn sizeText(buf: []u8, bytes: u64) []const u8 {
    const kb = @as(f64, @floatFromInt(bytes)) / 1000.0;
    if (bytes == 0) return "0 KB";
    if (kb < 1000) return std.fmt.bufPrint(buf, "{d:.0} KB", .{@max(1, kb)}) catch "";
    if (kb < 1_000_000) return std.fmt.bufPrint(buf, "{d:.1} MB", .{kb / 1000}) catch "";
    return std.fmt.bufPrint(buf, "{d:.1} GB", .{kb / 1_000_000}) catch "";
}

/// A size that is only a guess, said as one: to the nearest megabyte, and never as none.
pub fn rough(buf: []u8, bytes: u64) []const u8 {
    const mb = (bytes + 500_000) / 1_000_000;
    if (mb == 0) return "under 1 MB";
    if (mb < 1000) return std.fmt.bufPrint(buf, "~{d} MB", .{mb}) catch "";
    return std.fmt.bufPrint(buf, "~{d:.1} GB", .{@as(f64, @floatFromInt(mb)) / 1000}) catch "";
}

// ---- tests ----

const t = std.testing;
const tile_fixtures = @import("tile_fixtures");
const testing = @import("../testing.zig");

test "the frame keeps clear of its card, and its ground crosses the date line as west greater than east" {
    const world: geo.World = .init(45.52, -122.68);
    const wide = frameOn(.{ .w = 1280, .h = 800 });
    try t.expect(wide.x1 <= 1280 - card_width - 24);
    try t.expect(wide.x0 > 0 and wide.y0 > 0 and wide.y1 < 800);
    const narrow = frameOn(.{ .w = 640, .h = 820 });
    try t.expect(narrow.x1 > 560 and narrow.y1 <= 820 - 400);
    const tiny = frameOn(.{ .w = 60, .h = 60 });
    try t.expect(tiny.x1 > tiny.x0 and tiny.y1 > tiny.y0);

    // Over Tokyo: an ordinary box that holds the camera's own spot.
    const tokyo = world.fromLatLon(.{ .lat = 35.68, .lon = 139.77 });
    const size_: geo.Size = .{ .w = 1280, .h = 800 };
    const cam: geo.Camera = .{ .x = tokyo.x, .y = tokyo.y, .zoom = world.zoomOf(12) };
    const b = boundsOf(world, cam, size_, wide).?;
    try t.expect(b.west < b.east and b.south < b.north);
    try t.expect(b.west > 139 and b.east < 140.5);
    // The frame is left of the window's middle, so the camera's spot may be at its edge, but the frame's middle is inside.
    const mid = world.latLon(cam.toSpot(size_, wide.center()));
    try t.expect(inside(b, .{ .lat = mid.lat, .lon = mid.lon }));

    // Over the date line.
    const fiji = world.fromLatLon(.{ .lat = -17, .lon = 179.9 });
    const over = boundsOf(world, .{ .x = fiji.x, .y = fiji.y, .zoom = world.zoomOf(8) }, size_, wide).?;
    try t.expect(over.west > over.east);
    try t.expect(inside(over, .{ .lat = -17, .lon = 179.95 }));
    try t.expect(inside(over, .{ .lat = -17, .lon = -179.95 }));
    try t.expect(!inside(over, .{ .lat = -17, .lon = 0 }));
    const plan = try R.estimate(.{ .bounds = over, .min_zoom = min_zoom, .max_zoom = max_zoom });
    try t.expect(plan.total_tiles > 15);

    // The whole planet in a window: every longitude once, and far over the limit.
    const all = boundsOf(world, .{ .x = 0, .y = 0, .zoom = world.zoomOf(1) }, .{ .w = 2400, .h = 900 }, .{ .x0 = 10, .y0 = 10, .x1 = 2390, .y1 = 890 }).?;
    try t.expectEqual(-180, all.west);
    try t.expectEqual(180, all.east);
    try t.expect(!(try R.estimate(.{ .bounds = all, .min_zoom = min_zoom, .max_zoom = max_zoom })).allowed);

    // An area is outlined where its ground is: the frame it was made from.
    const drawn = onScreen(world, cam, size_, b);
    try t.expectApproxEqAbs(wide.x0, drawn.x0, 0.6);
    try t.expectApproxEqAbs(wide.x1, drawn.x1, 0.6);
    try t.expectApproxEqAbs(wide.y0, drawn.y0, 0.6);
    try t.expectApproxEqAbs(wide.y1, drawn.y1, 0.6);
    const fiji_cam: geo.Camera = .{ .x = fiji.x, .y = fiji.y, .zoom = world.zoomOf(8) };
    const across = onScreen(world, fiji_cam, size_, over);
    try t.expectApproxEqAbs(wide.x0, across.x0, 0.6);
    try t.expectApproxEqAbs(wide.x1, across.x1, 0.6);

    // Going to an area shows all of it.
    const fit = fitting(world, over, size_);
    try t.expect(inside(over, .{ .lat = fit.lat, .lon = fit.lon }));
    const back = boundsOf(world, blk: {
        const at = world.fromLatLon(.{ .lat = fit.lat, .lon = fit.lon });
        break :blk .{ .x = at.x, .y = at.y, .zoom = world.zoomOf(fit.level) };
    }, size_, .{ .x0 = 0, .y0 = 0, .x1 = 1280, .y1 = 800 }).?;
    try t.expect(spanOf(back) >= spanOf(over));
    try t.expect(back.north >= over.north and back.south <= over.south);
}

test "sizes and counts are said as what they are" {
    var buf: [48]u8 = undefined;
    try t.expectEqualStrings("3,000", countText(&buf, 3000));
    try t.expectEqualStrings("999", countText(&buf, 999));
    try t.expectEqualStrings("1,234,567", countText(&buf, 1234567));
    try t.expectEqualStrings("12.4 MB", sizeText(&buf, 12_400_000));
    try t.expectEqualStrings("640 KB", sizeText(&buf, 640_000));
    try t.expectEqualStrings("0 KB", sizeText(&buf, 0));
    // A guess never claims a decimal, and never claims nothing.
    try t.expectEqualStrings("~12 MB", rough(&buf, 12_400_000));
    try t.expectEqualStrings("under 1 MB", rough(&buf, 300_000));
    try t.expectEqualStrings("~2.4 GB", rough(&buf, 2_400_000_000));
    try t.expectEqualStrings("Area near 17.00\u{00B0}S 180.00\u{00B0}W", nameFor(&buf, .{ .west = 179, .east = -179, .south = -18, .north = -16 }));
    // A long name is cut between characters.
    var long: [180]u8 = undefined;
    for (0..60) |i| @memcpy(long[i * 3 ..][0..3], "\u{6771}");
    const name: Name = .from(&long);
    try t.expectEqual(159, name.len);
    try t.expect(std.unicode.utf8ValidateSlice(name.slice()));
}

const mapdata = @import("../portland/mapdata.zig");
const route = @import("../trips/route.zig");

/// The app over a tile store in a folder of its own. The store is opened
/// offline, so nothing here can reach the network: a tile is either already in
/// the folder, put there by `seed`, or it cannot be had.
const Rig = struct {
    tmp: std.testing.TmpDir,
    map: mapdata.Map,
    box: route.Box = .{},
    host: testing.Host = undefined,
    store: wt.store.Store = undefined,
    base: Base = undefined,
    app: state.App = undefined,
    main: state.Pane = undefined,
    opened: bool = false,
    closed: bool = false,

    const view: geo.Size = .{ .w = 1200, .h = 800 };

    /// `rig` must stay at this address. Seed tiles, then `open`.
    fn start(rig: *Rig) !void {
        rig.* = .{ .tmp = t.tmpDir(.{}), .map = try mapdata.Map.load(t.allocator, mapdata.Map.embedded) };
        rig.host.init();
    }

    fn open(rig: *Rig) !void {
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const len = try rig.tmp.dir.realPath(rig.host.threaded.io(), &buf);
        rig.store = try .init(t.allocator, rig.host.threaded.io(), .{ .cache_dir = buf[0..len], .offline_only = true });
        rig.base = .{ .store = &rig.store };
        try rig.app.init(&rig.host.rt, &rig.map, &rig.host.worker, &rig.box, .{});
        try rig.main.init(&rig.app, 0, state.App.home);
        try rig.main.resize(view);
        try rig.app.areas.attach(&rig.base);
        rig.opened = true;
        try rig.host.settle();
    }

    /// As the app closes: its state, then every job joined, then what the store is still owed.
    fn close(rig: *Rig) !void {
        rig.closed = true;
        if (rig.opened) {
            rig.main.deinit();
            rig.app.deinit();
            try t.expectEqual(0, rig.host.rt.stats.owners);
        }
        // Every job joined, as in `main`, while the store can still be spoken to.
        rig.host.worker.deinit();
        if (rig.opened) rig.base.finish(t.allocator);
    }

    fn stop(rig: *Rig) !void {
        if (!rig.closed) try rig.close();
        rig.host.deinit();
        if (rig.opened) rig.store.deinit();
        rig.box.deinit();
        rig.map.deinit();
        rig.tmp.cleanup();
    }

    fn camera(rig: *Rig, lat: f64, lon: f64, level: f64) geo.Camera {
        const world = rig.map.world;
        const at = world.fromLatLon(.{ .lat = lat, .lon = lon });
        return .{ .x = at.x, .y = at.y, .zoom = world.zoomOf(level) };
    }

    /// The ground the frame would hold with the main map looking there.
    fn frame(rig: *Rig, lat: f64, lon: f64, level: f64) Bounds {
        return boundsOf(rig.map.world, rig.camera(lat, lon, level), view, frameOn(view)).?;
    }

    /// Puts every tile of these bounds in the folder as map already looked at, but for `leave_out` of them.
    fn seed(rig: *Rig, bounds: Bounds, leave_out: usize) !usize {
        const io = rig.host.threaded.io();
        var dir = try rig.tmp.dir.createDirPathOpen(io, "temporary", .{});
        defer dir.close(io);
        const coords = try R.tiles(t.allocator, .{ .bounds = bounds, .min_zoom = min_zoom, .max_zoom = max_zoom });
        defer t.allocator.free(coords);
        for (coords[0 .. coords.len - leave_out]) |coord| {
            var name: [48]u8 = undefined;
            try dir.writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&name, "{d}-{d}-{d}.pbf", .{ coord.z, coord.x, coord.y }), .data = @embedFile("planet.pbf") });
        }
        return coords.len;
    }

    /// Frames the ground there and saves it under this name. Does not wait for the download.
    fn saveAt(rig: *Rig, lat: f64, lon: f64, level: f64, name: []const u8) !void {
        const areas = &rig.app.areas;
        try rig.main.steer(rig.camera(lat, lon, level));
        try areas.startFraming();
        try rig.host.turn();
        try areas.save(name);
    }

    fn named(rig: *Rig, name: []const u8) ?*const Info {
        for (rig.app.areas.infos) |*info| if (std.mem.eql(u8, info.name(), name)) return info;
        return null;
    }

    /// Turns the loop until this area is in this phase.
    fn until(rig: *Rig, name: []const u8, want: Phase) !void {
        for (0..20000) |_| {
            try rig.host.turn();
            if (rig.named(name)) |info| if (rig.app.areas.phase(info) == want) return;
            rig.host.ms(1);
        }
        return error.Timeout;
    }
};

test "a framed area is shown for what it takes, saved, fetched tile by tile and listed as ready" {
    var rig: Rig = undefined;
    try rig.start();
    defer rig.stop() catch @panic("the rig did not close");
    const total = try rig.seed(rig.frame(35.68, 139.77, 14), 0);
    try rig.open();
    const areas = &rig.app.areas;
    try t.expect(try areas.loaded.get());
    try t.expectEqual(0, (try areas.list()).len);

    // Nothing is framed until asked; then the preview is the frame's own count, before anything is saved.
    try t.expectEqual(null, try areas.preview.get());
    try rig.main.steer(rig.camera(35.68, 139.77, 14));
    try areas.startFraming();
    try rig.host.settle();
    const preview = (try areas.preview.get()).?;
    try t.expectEqual(total, preview.tiles);
    try t.expect(preview.allowed and preview.bytes != 0);
    try t.expectEqual(0, (try areas.list()).len);

    // Zoomed out over the whole country the same frame is refused, and Download does nothing.
    try rig.main.steer(rig.camera(36, 138, 5));
    const big = (try areas.preview.get()).?;
    try t.expect(!big.allowed and big.tiles > R.max_tiles);
    try areas.save("Japan");
    // Refused here, on what the preview already said: the store is not even asked.
    try t.expectEqual(0, rig.host.worker.count);
    try rig.host.settle();
    try t.expectEqual(.save_too_big, try areas.said.get());
    try t.expectEqual(0, (try areas.list()).len);
    try t.expect(try areas.framing.get());

    try rig.main.steer(rig.camera(35.68, 139.77, 14));
    try areas.save("  Tokyo Station  ");
    try rig.host.settle();
    try t.expect(!try areas.framing.get());
    const list = try areas.list();
    try t.expectEqual(1, list.len);
    try t.expectEqualStrings("Tokyo Station", list[0].name());
    try t.expectEqual(.ready, areas.phase(&list[0]));
    try t.expectEqual(total, list[0].progress.done_tiles);
    try t.expect(list[0].updated_at != 0 and list[0].progress.bytes != 0);
    try t.expect((try areas.totals.get()).areas != 0);
    try t.expectEqual(0, try areas.busy());
    try t.expect(areas.holds(.{ .lat = 35.68, .lon = 139.76 }));
    try t.expect(!areas.holds(.{ .lat = 48.85, .lon = 2.35 }));
    try t.expectEqual(0, areas.chains.count());

    // A name left empty is made from where the area is.
    try rig.saveAt(35.68, 139.77, 14, "");
    try rig.host.settle();
    try t.expectEqual(2, (try areas.list()).len);
    try t.expect(std.mem.startsWith(u8, (try areas.list())[1].name(), "Area near 35.6"));

    // Renamed, and deleted: the list is the store's.
    const id = (try areas.list())[1].id;
    try areas.rename(id, "Marunouchi");
    try rig.host.settle();
    try t.expectEqualStrings("Marunouchi", rig.app.areas.find(id).?.name());
    try areas.remove(id);
    try rig.host.settle();
    try t.expectEqual(1, (try areas.list()).len);
    // The tiles both held stay with the one that is left.
    try t.expectEqual(.ready, areas.phase(&(try areas.list())[0]));
    try t.expect(rig.store.covers(14, 14552, 6451));
}

test "areas download side by side; one is paused and resumed without touching the other" {
    var rig: Rig = undefined;
    try rig.start();
    defer rig.stop() catch @panic("the rig did not close");
    _ = try rig.seed(rig.frame(35.68, 139.77, 13), 0);
    _ = try rig.seed(rig.frame(48.85, 2.35, 13), 0);
    try rig.open();
    const areas = &rig.app.areas;
    rig.base.delay_ms = 10;

    try rig.saveAt(35.68, 139.77, 13, "Tokyo");
    try rig.until("Tokyo", .downloading);
    try rig.saveAt(48.85, 2.35, 13, "Paris");
    try rig.until("Paris", .downloading);
    try t.expectEqual(.downloading, areas.phase(rig.named("Tokyo").?));
    try t.expectEqual(2, try areas.busy());

    // Paused: it stops where it is and keeps what it has.
    const tokyo = rig.named("Tokyo").?.id;
    try areas.pause(tokyo);
    try t.expectEqual(.paused, areas.phase(rig.named("Tokyo").?));
    try rig.until("Paris", .ready);
    try rig.host.settle();
    const held = rig.named("Tokyo").?.progress;
    try t.expectEqual(.paused, areas.phase(rig.named("Tokyo").?));
    try t.expect(held.done_tiles < held.total_tiles);
    try t.expectEqual(0, areas.chains.count());
    try t.expectEqual(0, try areas.busy());

    // Pause then Resume at once, before the tile in hand is back: it carries on, once.
    try areas.download(tokyo);
    try rig.until("Tokyo", .downloading);
    try areas.pause(tokyo);
    try areas.download(tokyo);
    try t.expectEqual(.downloading, areas.phase(rig.named("Tokyo").?));
    rig.base.delay_ms = 0;
    try rig.until("Tokyo", .ready);
    try rig.host.settle();
    try t.expect(rig.named("Tokyo").?.progress.done_tiles >= held.done_tiles);
    try t.expectEqual(0, areas.chains.count());

    // An answer that is not this run's own moves nothing: not a tile for an earlier run of the chain,
    // and not a list older than the one already shown.
    rig.base.delay_ms = 10;
    try areas.update(tokyo);
    try rig.until("Tokyo", .paused);
    try rig.host.settle();
    const chain = areas.chains.getPtr(tokyo).?;
    try t.expectEqual(.offline, chain.fault.?);
    const before = chain.*;
    try areas.fetched(tokyo, chain.ticket -% 1, .{ .id = tokyo, .generation = 0, .total_tiles = 1, .done_tiles = 1 });
    try areas.stopped(tokyo, chain.ticket -% 1, error.Timeout);
    try t.expectEqual(before, areas.chains.get(tokyo).?);
    var stale: Result = .{ .gpa = t.allocator, .infos = try t.allocator.alloc(Info, 0), .stamp = areas.applied, .areas_bytes = 1, .free = null };
    defer stale.deinit();
    try areas.take(&stale);
    try t.expectEqual(2, areas.infos.len);
    try t.expect((try areas.totals.get()).areas != 1);
    try areas.cancel(tokyo);
    try rig.host.settle();
    try t.expectEqual(.ready, areas.phase(rig.named("Tokyo").?));

    // Deleted while it downloads again from nothing: gone, and nothing of it comes back.
    rig.base.delay_ms = 10;
    try rig.saveAt(35.60, 139.70, 13, "Shinagawa");
    try rig.until("Shinagawa", .downloading);
    try areas.remove(rig.named("Shinagawa").?.id);
    try rig.host.settle();
    try t.expectEqual(null, rig.named("Shinagawa"));
    try t.expectEqual(2, (try areas.list()).len);
    try t.expectEqual(0, areas.chains.count());
}

test "a tile that cannot be had stops that area and says why; cancelling throws the part away; an update keeps the copy in use" {
    var rig: Rig = undefined;
    try rig.start();
    defer rig.stop() catch @panic("the rig did not close");
    // Tokyo is all there; Paris is short of its last three tiles.
    _ = try rig.seed(rig.frame(35.68, 139.77, 14), 0);
    const paris_total = try rig.seed(rig.frame(48.85, 2.35, 14), 3);
    try rig.open();
    const areas = &rig.app.areas;

    // Tokyo first, and ready. The tiles of the wider world that Paris shares with it are then Tokyo's to keep.
    try rig.saveAt(35.68, 139.77, 14, "Tokyo");
    try rig.host.settle();
    const tokyo = rig.named("Tokyo").?.id;
    try t.expectEqual(.ready, areas.phase(rig.named("Tokyo").?));

    try rig.saveAt(48.85, 2.35, 14, "Paris");
    try rig.host.settle();
    const paris = rig.named("Paris").?;
    // The store is offline: the missing tile is not asked for, and the area waits, saying so.
    try t.expectEqual(.paused, areas.phase(paris));
    try t.expectEqual(.offline, areas.faultOf(paris.id).?);
    try t.expectEqual(paris_total - 3, paris.progress.done_tiles);
    try t.expectEqual(0, paris.updated_at);
    try t.expect(!areas.holds(.{ .lat = 48.85, .lon = 2.34 }));
    // Resume tries again and stops at the same place: nothing is lost, nothing is made up.
    try areas.download(paris.id);
    try rig.host.settle();
    try t.expectEqual(paris_total - 3, rig.named("Paris").?.progress.done_tiles);
    try t.expectEqual(.offline, areas.faultOf(rig.named("Paris").?.id).?);
    // Cancel: a first download that never finished is taken off the list.
    try areas.cancel(rig.named("Paris").?.id);
    try rig.host.settle();
    try t.expectEqual(null, rig.named("Paris"));
    try t.expectEqual(0, areas.chains.count());
    try t.expectEqual(.none, try areas.said.get());

    try t.expectEqual(.ready, areas.phase(rig.named("Tokyo").?));

    // An update is a new download; offline it cannot start, and the copy in use stays.
    const since = rig.named("Tokyo").?.updated_at;
    try areas.update(tokyo);
    try rig.host.settle();
    const renewing = rig.named("Tokyo").?;
    try t.expect(renewing.updating);
    try t.expectEqual(.paused, areas.phase(renewing));
    try t.expectEqual(.offline, areas.faultOf(tokyo).?);
    try t.expectEqual(since, renewing.updated_at);
    try t.expect(areas.holds(.{ .lat = 35.68, .lon = 139.76 }));
    try t.expect(rig.store.covers(14, 14552, 6451));
    // Cancel Update: only the unfinished update goes.
    try areas.cancel(tokyo);
    try rig.host.settle();
    try t.expect(!rig.named("Tokyo").?.updating);
    try t.expectEqual(.ready, areas.phase(rig.named("Tokyo").?));
    try t.expectEqual(since, rig.named("Tokyo").?.updated_at);
    try t.expect(rig.store.covers(14, 14552, 6451));
}

test "with no map folder there is nothing to frame and nothing is asked" {
    var rig: Rig = undefined;
    try rig.start();
    defer rig.stop() catch @panic("the rig did not close");
    try rig.app.init(&rig.host.rt, &rig.map, &rig.host.worker, &rig.box, .{});
    defer {
        rig.app.deinit();
        rig.opened = false;
    }
    const areas = &rig.app.areas;
    areas.closed = .in_use;
    try areas.startFraming();
    try areas.refresh();
    try areas.download(1);
    try rig.host.settle();
    try t.expect(!try areas.framing.get());
    try t.expect(!try areas.loaded.get());
    try t.expectEqual(0, rig.host.worker.count);
}

test "offline, a name is found on the downloaded maps, said as such; with no area downloaded nothing is searched" {
    var rig: Rig = undefined;
    try rig.start();
    defer rig.stop() catch @panic("the rig did not close");
    // A frame over the west of Paris, with the real map of the tile the Eiffel Tower stands in.
    const bounds = rig.frame(48.858, 2.305, 14);
    _ = try rig.seed(bounds, 0);
    try t.expect(inside(bounds, .{ .lat = 48.8583, .lon = 2.2945 }));
    try rig.tmp.dir.writeFile(rig.host.threaded.io(), .{ .sub_path = "temporary/14-8296-5636.pbf", .data = tile_fixtures.bytes("paris.pbf") });
    try rig.open();
    const world = &rig.app.world;
    try rig.app.prefs.offline_only.set(true);
    try rig.host.settle();

    // Offline with nothing downloaded: as before, the search says it needs a connection.
    try world.typed("eiffel");
    try t.expectEqual(.offline, try world.status.get());
    try world.ask();
    try rig.host.settle();
    try t.expectEqual(.offline, try world.status.get());
    try world.typed("");

    // An area that was framed but has not one tile in yet is no map to search.
    try rig.saveAt(35.68, 139.76, 14, "Not here yet");
    try rig.host.settle();
    try t.expect(rig.named("Not here yet").?.updated_at == 0);
    try world.typed("eiffel");
    try t.expectEqual(.offline, try world.status.get());
    try world.typed("");

    try rig.saveAt(48.858, 2.305, 14, "Paris West");
    try rig.host.settle();
    try t.expectEqual(.ready, rig.app.areas.phase(rig.named("Paris West").?));

    // Now the same words are looked for among the names on that map, on a worker, and the answer says where it is from.
    try world.typed("eiffel");
    try t.expectEqual(.waiting, try world.status.get());
    try world.ask();
    try t.expect((try world.asked.get()).?.local);
    try rig.host.settle();
    try t.expectEqual(.ok, try world.status.get());
    const rows = try world.rows.get();
    try t.expect(rows.local and rows.len != 0);
    const first = rows.items[0];
    try t.expect(std.ascii.findIgnoreCase(first.name.text(), "eiffel") != null);
    // One name standing on the map several times over close by is one row: nobody could choose between them.
    for (rows.list(), 0..) |*a, i| for (rows.list()[i + 1 ..]) |*b| {
        try t.expect(!std.ascii.eqlIgnoreCase(a.name.text(), b.name.text()) or @import("../places/world.zig").metres(a.lat, a.lon, b.lat, b.lon) > 250);
    };
    try t.expect(first.osm == null);
    try t.expect(inside(bounds, .{ .lat = first.lat, .lon = first.lon }));

    // A street is a street, about there; a name that is nowhere on the map is said to be nowhere.
    try world.typed("avenue");
    try world.ask();
    try rig.host.settle();
    const streets = try world.rows.get();
    try t.expect(streets.local and streets.len != 0);
    var street = false;
    for (streets.list()) |place| street = street or std.mem.eql(u8, place.kind.text(), "Street, about here");
    try t.expect(street);
    try world.typed("zzyzx quux");
    try world.ask();
    try rig.host.settle();
    try t.expectEqual(.empty, try world.status.get());

    // A question still in the air when the next is typed is called off: one answer, the last one's.
    try world.typed("avenue");
    try world.ask();
    try world.typed("eiffel");
    try world.ask();
    try rig.host.settle();
    try t.expect(std.ascii.findIgnoreCase((try world.rows.get()).items[0].name.text(), "eiffel") != null);

    // Not offline, but the search service cannot be reached: the same question
    // is put to the downloaded maps instead, once, and the answer says so.
    const Down = struct {
        var calls: std.atomic.Value(u32) = .init(0);
        fn find(_: g.Control, _: *const @import("../places/world.zig").SearchInput) anyerror!@import("../places/world.zig").Found {
            _ = calls.fetchAdd(1, .seq_cst);
            return error.Unavailable;
        }
    };
    try world.typed("");
    try rig.app.prefs.offline_only.set(false);
    world.backend = .{ .find = Down.find };
    try rig.host.settle();
    try world.typed("eiffel");
    try world.ask();
    try rig.host.settle();
    try t.expectEqual(1, Down.calls.load(.seq_cst));
    try t.expectEqual(.ok, try world.status.get());
    try t.expect((try world.rows.get()).local);
    try t.expect((try world.asked.get()).?.local);
    // A name the downloaded maps do not have either: said once, and the service is not asked again by itself.
    try world.typed("zzyzx quux");
    try world.ask();
    try rig.host.settle();
    try t.expectEqual(.empty, try world.status.get());
    try t.expectEqual(2, Down.calls.load(.seq_cst));
    // The service only slow to answer: the downloaded maps answer in its place the same way.
    const Slow = struct {
        fn find(_: g.Control, _: *const @import("../places/world.zig").SearchInput) anyerror!@import("../places/world.zig").Found {
            return error.Timeout;
        }
    };
    try world.typed("");
    world.backend = .{ .find = Slow.find };
    try world.typed("eiffel");
    try world.ask();
    try rig.host.settle();
    try t.expectEqual(.ok, try world.status.get());
    try t.expect((try world.rows.get()).local);

    // The area those rows were read from is deleted: they go with it, service or no
    // service, and the words are left for the user to ask again.
    try rig.app.areas.remove(rig.named("Paris West").?.id);
    try rig.host.settle();
    try t.expect(rig.named("Not here yet") != null);
    try t.expectEqual(0, (try world.rows.get()).len);
    try t.expectEqual(null, try world.asked.get());
    try t.expectEqualStrings("eiffel", (try world.text.get()).text());

    // Offline with nothing left to search, the search says what it needs.
    try rig.app.prefs.offline_only.set(true);
    try rig.host.settle();
    try t.expectEqual(.offline, try world.status.get());
}

test "what the user said last stands: a save that lands late does not undo a pause, and a fault is forgotten once the area is whole" {
    var rig: Rig = undefined;
    try rig.start();
    defer rig.stop() catch @panic("the rig did not close");
    const bounds = rig.frame(35.68, 139.77, 14);
    _ = try rig.seed(bounds, 0);
    try rig.open();
    const areas = &rig.app.areas;

    // The save is done in the store, but its answer is held back on the way to the window.
    const op: Op = .{ .save = .{ .name = .from("Late"), .spec = .{ .bounds = bounds, .min_zoom = min_zoom, .max_zoom = max_zoom } } };
    var flag: std.atomic.Value(bool) = .init(false);
    try areas.saving.set(true);
    const late = try Areas.work(.{ .flag = &flag, .io = rig.host.threaded.io(), .gpa = t.allocator }, &.{ .base = &rig.base, .op = op });
    const id = late.saved.?;
    // A newer list shows the row meanwhile. The user sets it going, then pauses it.
    try areas.refresh();
    try rig.host.settle();
    rig.base.delay_ms = 25;
    try areas.download(id);
    try areas.pause(id);
    try rig.host.settle();
    try t.expectEqual(.paused, areas.phase(areas.find(id).?));
    const paused_at = areas.find(id).?.progress.done_tiles;
    rig.base.delay_ms = 0;
    // Now the held answer arrives. The pause stands.
    try Areas.Landing.land(.{ .areas = areas, .op = op, .ticket = 0 }, late);
    try rig.host.settle();
    try t.expectEqual(.paused, areas.phase(areas.find(id).?));
    try t.expectEqual(paused_at, areas.find(id).?.progress.done_tiles);
    try t.expectEqual(0, areas.chains.count());
    // Resume is the user's word too, and is obeyed.
    try areas.download(id);
    try rig.until("Late", .ready);
    try rig.host.settle();

    // A save that lands with nobody having touched the area starts its download, as before.
    try rig.saveAt(35.68, 139.77, 14, "Prompt");
    try rig.until("Prompt", .ready);
    try rig.host.settle();

    // A fault remembered from before the store made the area whole (mended by
    // browsing, say) does not keep a whole area looking stopped, nor outlive the next list.
    areas.tickets +%= 1;
    try areas.chains.put(areas.gpa, id, .{ .ticket = areas.tickets, .generation = areas.find(id).?.progress.generation, .fault = .offline });
    try t.expectEqual(.ready, areas.phase(areas.find(id).?));
    try areas.refresh();
    try rig.host.settle();
    try t.expectEqual(0, areas.chains.count());
}

test "an area deleted or cancelled just as the app closes is gone at the next start, not back as a paused download" {
    for ([_]Base.Discard{ .delete, .cancel }) |what| {
        var rig: Rig = undefined;
        try rig.start();
        defer rig.stop() catch @panic("the rig did not close");
        _ = try rig.seed(rig.frame(35.68, 139.77, 14), 0);
        try rig.open();
        const areas = &rig.app.areas;
        rig.base.delay_ms = 30;
        try rig.saveAt(35.68, 139.77, 14, "Going");
        try rig.until("Going", .downloading);
        const id = rig.named("Going").?.id;
        // A tile is on its way when the user says so, and the window closes in the same breath.
        try t.expect(areas.chains.getPtr(id).?.token != null);
        switch (what) {
            .delete => try areas.remove(id),
            .cancel => try areas.cancel(id),
        }
        try t.expectEqual(what, rig.base.discards.get(id).?);
        try rig.close();
        const left = try rig.store.listRegions(t.allocator);
        defer t.allocator.free(left);
        try t.expectEqual(0, left.len);
        try t.expectEqual(0, try rig.store.protectedUsageBytes());
    }
}
