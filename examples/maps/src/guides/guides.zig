//! Guides, Home and Work: lists the user makes of places they keep, and the
//! two places they go back to most.
//!
//! A guide does not hold places. It holds entries, and an entry points at
//! something kept elsewhere by that thing's own number: a dropped pin
//! (`tools.Pins`) or a kept place of the world (`world.Book`). So a pin renamed
//! once reads the same on its card, on the map, under Saved, as Home and in
//! every guide, while the note written beside it in one guide is that guide's
//! alone. Home and Work point the same way.
//!
//! What is pointed at stays kept for as long as something points at it:
//! taking the star off a place leaves it in its guides, and a pin in a guide
//! stays a saved pin. A place nothing points at any more, and without a
//! star, is let go.
//!
//! Every guide and every entry has a number given once and never again, and
//! the store is keyed by them at both levels, so a row or an editor bound to
//! one stays with it through any reordering and lets go when it is removed.
const std = @import("std");
const g = @import("reactive_graph");
const s = @import("reactive_stores");
const state = @import("../state.zig");
const world_mod = @import("../places/world.zig");
const tools_mod = @import("../points/tools.zig");
const trip = @import("../trips/trip.zig");
const geo = @import("../geo.zig");
const guide_file = @import("guide_file.zig");
const App = state.App;

pub const max_guides = 12;
pub const max_entries = 32;

pub const Name = world_mod.Str(80);
pub const Note = world_mod.Str(200);

/// What an entry, Home or Work points at.
pub const Ref = struct {
    kind: Kind,
    /// That thing's own number, where it is kept.
    id: u32,

    pub const Kind = enum(u8) { pin, save };

    pub fn eql(a: Ref, b: Ref) bool {
        return a.kind == b.kind and a.id == b.id;
    }
};

pub const Entry = struct {
    id: u32,
    ref: Ref,
    /// What this guide says about the place. Another guide's note on the same place is another note.
    note: Note = .{},
};

/// The little picture a guide is known by. Chosen for it when it is made.
pub const symbols = [_][:0]const u8{ "\u{25C6}", "\u{25B2}", "\u{2665}", "\u{2726}", "\u{25A0}", "\u{2663}" };
/// Colours that read on both the light and the dark sidebar and map.
pub const colours = [_][:0]const u8{ "#0e9aa7", "#7a5cc8", "#d9480f", "#2f9e44", "#c2255c", "#5f6b7a" };

pub const Guide = struct {
    id: u32,
    name: Name = .{},
    symbol: u8 = 0,
    colour: u8 = 0,
    entries: s.Vec(Entry, max_entries) = .{},
    /// The number the next entry gets.
    next_entry: u32 = 1,

    pub const store_options = .{ .entries = .{ .key = .id } };

    pub fn has(guide: *const Guide, ref: Ref) ?u32 {
        for (guide.entries.slice()) |entry| if (entry.ref.eql(ref)) return entry.id;
        return null;
    }
};

pub const Library = struct {
    list: s.Vec(Guide, max_guides) = .{},
    /// The number the next guide gets.
    next_id: u32 = 1,
    home: ?Ref = null,
    work: ?Ref = null,

    pub const store_options = .{ .list = .{ .key = .id } };

    pub fn find(lib: *Library, id: u32) ?*Guide {
        for (lib.list.items()) |*guide| if (guide.id == id) return guide;
        return null;
    }

    pub fn uses(lib: *const Library, ref: Ref) Uses {
        var out: Uses = .{};
        if (lib.home) |home| out.home = home.eql(ref);
        if (lib.work) |work| out.work = work.eql(ref);
        for (lib.list.slice()) |*guide| out.guides += @intFromBool(guide.has(ref) != null);
        return out;
    }
};

/// What points at one kept thing.
pub const Uses = struct {
    home: bool = false,
    work: bool = false,
    guides: u8 = 0,

    pub fn any(uses: Uses) bool {
        return uses.home or uses.work or uses.guides != 0;
    }

    /// "Home and 2 guides", for saying what a removal would take with it.
    pub fn words(uses: Uses, buf: []u8) []const u8 {
        var parts: [3][]const u8 = undefined;
        var n: usize = 0;
        if (uses.home) {
            parts[n] = "Home";
            n += 1;
        }
        if (uses.work) {
            parts[n] = "Work";
            n += 1;
        }
        var count: [24]u8 = undefined;
        if (uses.guides != 0) {
            parts[n] = std.fmt.bufPrint(&count, "{d} {s}", .{ uses.guides, if (uses.guides == 1) "guide" else "guides" }) catch "guides";
            n += 1;
        }
        return switch (n) {
            0 => "",
            1 => std.fmt.bufPrint(buf, "{s}", .{parts[0]}) catch "",
            2 => std.fmt.bufPrint(buf, "{s} and {s}", .{ parts[0], parts[1] }) catch "",
            else => std.fmt.bufPrint(buf, "{s}, {s} and {s}", .{ parts[0], parts[1], parts[2] }) catch "",
        };
    }
};

pub const Spot = enum {
    home,
    work,

    pub fn word(spot: Spot) [:0]const u8 {
        return if (spot == .home) "Home" else "Work";
    }
};

/// The thing a card is about, for adding it to a guide or naming it Home.
pub const Subject = union(enum) {
    none,
    pin: u32,
    place: world_mod.Place,
};

/// What there is to show of a kept thing.
pub const Shown = struct {
    name: world_mod.Str(160) = .{},
    /// What it is and where, on one line.
    about: world_mod.Str(200) = .{},
    lat: f64 = 0,
    lon: f64 = 0,
    level: f32 = 16,
    pin: bool = false,
};

/// Every membership of one thing, as it was, so a removal can be taken back whole.
pub const Stash = struct {
    ref: Ref = .{ .kind = .pin, .id = 0 },
    home: bool = false,
    work: bool = false,
    len: u8 = 0,
    items: [max_guides]Was = undefined,

    pub const Was = struct { guide: u32, index: u8, entry: Entry };

    pub fn any(stash: *const Stash) bool {
        return stash.home or stash.work or stash.len != 0;
    }
};

/// The last entry or guide taken away, until the next change to any guide:
/// what Undo puts back, where it stood, with its notes.
pub const Undo = struct {
    what: What,
    /// Where it stood: among its guide's entries, or among the guides.
    index: u8,
    /// The guide an entry was in. For a guide, its own number.
    guide: u32,
    entry: Entry = undefined,
    /// A whole guide, when that is what went.
    whole: Guide = undefined,
    /// The places that were let go with it because nothing else pointed at them.
    places: s.Vec(world_mod.Saved, max_entries) = .{},
    /// The pins that came with a guide and may leave with what goes.
    pins: s.Vec(tools_mod.Dropped, max_entries) = .{},

    pub const What = enum { entry, guide };
};

/// How many places leave with a guide and how many stay.
pub const Fate = struct { leave: u8 = 0, stay: u8 = 0 };

/// What Start Trip would do, asked before anything is replaced.
pub const TripAsk = struct {
    guide: u32,
    /// Visits in the open trip, which would be put away.
    replaces: u8,
    /// Places in the guide, and how many of them a trip has room for.
    places: u8,
    fits: u8,
    /// Which visits the open trip has and which entries the guide has, in
    /// their order: Yes is to this question only while both are the same.
    stamp: u64 = 0,
};

/// A guide read from a file, waiting for a yes or a no because taking it in
/// is not the plain thing it might look.
pub const Incoming = struct {
    staged: guide_file.Staged,
    /// A guide of this name is here already. The new one would be a second guide, named apart.
    name_taken: bool,
    /// Places of the file that are kept here already. They would be shared, not copied.
    known: u8,
};

/// What the last export or import came to.
pub const Said = union(enum) {
    none,
    exported,
    not_written,
    /// A guide came in, with this many places.
    imported: u8,
    problem: guide_file.Problem,
    guides_full,
    places_full,
    pins_full,
    /// Undo has a place to keep again and there is no room for it.
    undo_no_room,

    pub fn words(said: Said, buf: []u8) []const u8 {
        return switch (said) {
            .none => "",
            .exported => "Guide exported.",
            .not_written => "The file could not be written there. Your guide is unchanged.",
            .imported => |n| std.fmt.bufPrint(buf, "Guide imported, with {d} {s}.", .{ n, if (n == 1) "place" else "places" }) catch "Guide imported.",
            .problem => |why| why.words(),
            .guides_full => "There is no room for another guide. Delete one you no longer need, then import again. Nothing was changed.",
            .places_full => "That guide has more new places than there is room to keep. Nothing was changed.",
            .pins_full => "That guide has more new pins than there is room to keep. Nothing was changed.",
            .undo_no_room => "There is no room to put that back: no more places can be kept. Remove a saved place, then press Undo again. Nothing was changed.",
        };
    }
};

pub const Notice = enum {
    none,
    /// No room for another guide.
    guides_full,
    /// This guide has no room for another place.
    guide_full,
    /// No room to keep another place or pin.
    places_full,
};

pub const Guides = struct {
    app: *App,
    store: s.Store(Library) = undefined,
    /// The guide on show in the sidebar.
    open: g.RwSignal(?u32) = undefined,
    notice: g.RwSignal(Notice) = undefined,
    /// The guide just made, whose name is waiting to be typed. Cleared once the name box has taken the keyboard.
    naming: g.RwSignal(?u32) = undefined,
    /// What Undo would put back, if anything. Any other change to a guide forgets it.
    undoable: g.RwSignal(?Undo) = undefined,
    /// Start Trip is waiting for a yes or a no.
    trip_ask: g.RwSignal(?TripAsk) = undefined,
    /// A guide from a file that is waiting to be asked about.
    incoming: g.RwSignal(?Incoming) = undefined,
    said: g.RwSignal(Said) = undefined,

    pub fn init(self: *Guides, app: *App, owner: g.Owner) !void {
        self.* = .{ .app = app };
        self.undoable = try .new(owner, null);
        self.trip_ask = try .new(owner, null);
        self.incoming = try .new(owner, null);
        self.said = try .new(owner, .none);
        self.store = try .new(owner, .{});
        self.open = try .new(owner, null);
        self.notice = try .new(owner, .none);
        self.naming = try .new(owner, null);
    }

    fn say(self: *Guides, notice: Notice) !void {
        if (try self.notice.getUntracked() != notice) try self.notice.set(notice);
    }

    /// A guide was changed some other way: the removal before it can no longer be taken back.
    fn forget(self: *Guides) !void {
        var guard = try self.undoable.readUntracked();
        const any = guard.value.* != null;
        guard.deinit();
        if (any) try self.undoable.set(null);
        try self.hush();
    }

    /// What was last said about a file or an Undo is about a moment that has passed.
    fn hush(self: *Guides) !void {
        if (try self.said.getUntracked() != .none) try self.said.set(.none);
    }

    /// What kind of thing Undo would put back, and its name. Tracked.
    pub fn undoWhat(self: *Guides) !?Undo.What {
        var guard = try self.undoable.read();
        defer guard.deinit();
        return if (guard.value.*) |*last| last.what else null;
    }

    /// Puts back the entry or guide last taken away: where it stood, with its
    /// notes, once. Home and Work are left as they are now.
    pub fn undo(self: *Guides) !bool {
        const last = blk: {
            var guard = try self.undoable.readUntracked();
            defer guard.deinit();
            break :blk guard.value.* orelse return false;
        };
        // All of it or none: with no room for a place, nothing is put back and Undo stays.
        if (!try self.canRevive(&last)) {
            try self.said.set(.undo_no_room);
            return false;
        }
        try self.app.rt.batch(.{ self, &last }, struct {
            fn run(ctx: anytype) !void {
                const guides, const was = ctx;
                try guides.undoable.set(null);
                var lib = try guides.store.getUntracked();
                switch (was.what) {
                    .entry => {
                        const guide = lib.find(was.guide) orelse return;
                        const ref = try guides.revive(was.entry.ref, &was.places, &was.pins) orelse return;
                        if (guide.has(ref) != null or guide.entries.len == max_entries) return;
                        var entry = was.entry;
                        entry.ref = ref;
                        try guide.entries.insert(@min(was.index, guide.entries.len), entry);
                    },
                    .guide => {
                        if (lib.find(was.guide) != null or lib.list.len == max_guides) return;
                        var guide = was.whole;
                        var i: usize = 0;
                        while (i < guide.entries.len) {
                            const entry = &guide.entries.items()[i];
                            if (try guides.revive(entry.ref, &was.places, &was.pins)) |ref| {
                                entry.ref = ref;
                                i += 1;
                            } else _ = try guide.entries.orderedRemove(i);
                        }
                        try lib.list.insert(@min(was.index, lib.list.len), guide);
                    },
                }
                try guides.store.patch(lib);
            }
        }.run);
        return true;
    }

    /// The thing an entry pointed at, kept again if it was let go. Null when it cannot be.
    fn revive(self: *Guides, ref: Ref, places: *const s.Vec(world_mod.Saved, max_entries), gone_pins: *const s.Vec(tools_mod.Dropped, max_entries)) !?Ref {
        switch (ref.kind) {
            .pin => {
                if (try self.app.tools.pinById(ref.id) != null) return ref;
                // A pin that left with its guide comes back as it was, under its own number.
                for (gone_pins.slice()) |was| {
                    if (was.id != ref.id) continue;
                    var pins = try self.app.tools.pins.getUntracked();
                    if (pins.list.len == tools_mod.max_pins) return null;
                    pins.next_id = @max(pins.next_id, was.id + 1);
                    try pins.list.append(was);
                    try self.app.tools.pins.patch(pins);
                    return ref;
                }
                return null;
            },
            .save => {
                if (try self.app.world.keptById(ref.id) != null) return ref;
                for (places.slice()) |was| {
                    if (was.id != ref.id) continue;
                    const id = try self.app.world.putBack(was) orelse return null;
                    return .{ .kind = .save, .id = id };
                }
                return null;
            },
        }
    }

    /// The kept place an entry points at, as it is kept now. Taken down for
    /// every entry that goes, whatever else points at the place at that
    /// moment: a star, Home or another guide may let go of it before Undo.
    fn wouldGo(self: *Guides, ref: Ref) !?world_mod.Saved {
        if (ref.kind != .save) return null;
        return try self.app.world.keptById(ref.id);
    }

    /// A pin that came with a guide, as it is now: it may leave when its entry does.
    fn pinThatMayGo(self: *Guides, ref: Ref) !?tools_mod.Dropped {
        if (ref.kind != .pin) return null;
        const pin = try self.app.tools.pinById(ref.id) orelse return null;
        return if (pin.brought) pin else null;
    }

    /// Whether everything Undo would put back can be: every place is kept
    /// still, or there is room to keep it again.
    fn canRevive(self: *Guides, was: *const Undo) !bool {
        var need: usize = 0;
        var need_pins: usize = 0;
        for (was.pins.slice()) |*pin| {
            if (try self.app.tools.pinById(pin.id) == null) need_pins += 1;
        }
        if (need_pins > tools_mod.max_pins - (try self.app.tools.pins.getUntracked()).list.len) return false;
        const refs: []const Entry = switch (was.what) {
            .entry => (&was.entry)[0..1],
            .guide => was.whole.entries.slice(),
        };
        for (refs) |*entry| {
            if (entry.ref.kind != .save) continue;
            if (try self.app.world.keptById(entry.ref.id) != null) continue;
            for (was.places.slice()) |*place| {
                if (place.id != entry.ref.id) continue;
                if (try self.app.world.keptAs(place.place.id()) == null) need += 1;
            }
        }
        return need <= world_mod.max_saved - (try self.app.world.book.getUntracked()).saved.len;
    }

    // ---- guides ----

    /// Makes a guide and opens it. Null when there is no room for one.
    pub fn create(self: *Guides, name: []const u8) !?u32 {
        var lib = try self.store.getUntracked();
        if (lib.list.len == max_guides) {
            try self.say(.guides_full);
            return null;
        }
        const id = lib.next_id;
        lib.next_id += 1;
        var guide: Guide = .{ .id = id, .symbol = @intCast((id - 1) % symbols.len), .colour = @intCast((id - 1) % colours.len) };
        if (name.len != 0) guide.name.set(name) else {
            var buf: [32]u8 = undefined;
            guide.name.set(if (id == 1) "My Guide" else std.fmt.bufPrint(&buf, "My Guide {d}", .{id}) catch "My Guide");
        }
        try lib.list.append(guide);
        try self.forget();
        try self.store.patch(lib);
        try self.say(.none);
        return id;
    }

    pub fn rename(self: *Guides, id: u32, name: []const u8) !void {
        const trimmed = std.mem.trim(u8, name, " \t");
        if (trimmed.len == 0) return;
        const field = self.store.field(.list).atKey(id).field(.name);
        const now = try field.tryGet() orelse return;
        var next: Name = .{};
        next.set(trimmed);
        if (now.eql(&next)) return;
        try self.forget();
        try field.set(next);
    }

    /// Gives a guide another symbol and colour, from the small sets there are.
    pub fn setLook(self: *Guides, id: u32, symbol: u8, colour: u8) !void {
        if (symbol >= symbols.len or colour >= colours.len) return;
        const one = self.store.field(.list).atKey(id);
        const now_symbol = try one.field(.symbol).tryGet() orelse return;
        const now_colour = try one.field(.colour).getUntracked();
        if (now_symbol == symbol and now_colour == colour) return;
        try self.forget();
        try self.app.rt.batch(.{ one, symbol, colour, now_symbol, now_colour }, struct {
            fn run(ctx: anytype) !void {
                const guide, const sym, const col, const was_sym, const was_col = ctx;
                if (sym != was_sym) try guide.field(.symbol).set(sym);
                if (col != was_col) try guide.field(.colour).set(col);
            }
        }.run);
    }

    /// Moves one entry of a guide to stand at `to`, counted among the entries as they will be.
    pub fn move(self: *Guides, guide_id: u32, entry_id: u32, to: usize) !void {
        var lib = try self.store.getUntracked();
        const guide = lib.find(guide_id) orelse return;
        const from = for (guide.entries.slice(), 0..) |entry, i| {
            if (entry.id == entry_id) break i;
        } else return;
        const dest = @min(to, guide.entries.len - 1);
        if (dest == from) return;
        const entry = try guide.entries.orderedRemove(from);
        try guide.entries.insert(dest, entry);
        try self.forget();
        try self.store.patch(lib);
    }

    /// Moves an entry one place up or down. At the end it stays.
    pub fn nudge(self: *Guides, guide_id: u32, entry_id: u32, down: bool) !void {
        var guard = try self.store.readUntracked();
        const at_now: ?usize = blk: {
            for (guard.value.list.slice()) |*guide| {
                if (guide.id != guide_id) continue;
                for (guide.entries.slice(), 0..) |entry, i| if (entry.id == entry_id) break :blk i;
            }
            break :blk null;
        };
        guard.deinit();
        const i = at_now orelse return;
        if (!down and i == 0) return;
        try self.move(guide_id, entry_id, if (down) i + 1 else i - 1);
    }

    /// Takes a guide away, with its notes. The places in it stay kept if they
    /// have a star or something else points at them.
    pub fn delete(self: *Guides, id: u32) !void {
        var lib = try self.store.getUntracked();
        for (lib.list.slice(), 0..) |guide, i| {
            if (guide.id != id) continue;
            var last: Undo = .{ .what = .guide, .index = @intCast(i), .guide = id, .whole = guide };
            try self.hush();
            {
                var before = try self.store.readUntracked();
                defer before.deinit();
                for (guide.entries.slice()) |entry| {
                    if (try self.wouldGo(entry.ref)) |place| try last.places.append(place);
                    if (try self.pinThatMayGo(entry.ref)) |pin| try last.pins.append(pin);
                }
            }
            _ = try lib.list.orderedRemove(i);
            try self.app.rt.batch(.{ self, &lib, &guide, id, &last }, struct {
                fn run(ctx: anytype) !void {
                    const guides, const next, const gone, const which, const undo_it = ctx;
                    if (try guides.open.getUntracked() == which) try guides.open.set(null);
                    try guides.store.patch(next.*);
                    for (gone.entries.slice()) |entry| try guides.let(entry.ref);
                    try guides.undoable.set(undo_it.*);
                }
            }.run);
            return;
        }
    }

    /// Something stopped pointing at a kept thing. If nothing else does, a
    /// place without a star goes. A pin stays: it is the user's own mark.
    fn let(self: *Guides, ref: Ref) !void {
        switch (ref.kind) {
            .save => try self.app.world.release(ref.id),
            // A pin that only came with a guide leaves when nothing points at it
            // any more, as a place without a star does. A pin of the user's own stays.
            .pin => {
                const pin = try self.app.tools.pinById(ref.id) orelse return;
                if (!pin.brought or try self.pointedAt(ref)) return;
                var pins = try self.app.tools.pins.getUntracked();
                for (pins.list.slice(), 0..) |one, i| if (one.id == ref.id) {
                    _ = try pins.list.orderedRemove(i);
                    break;
                };
                if (try self.app.tools.card.getUntracked()) |card| if (card.id == ref.id) try self.app.tools.closeCard();
                try self.app.tools.pins.patch(pins);
            },
        }
    }

    /// What deleting a guide would do to its places: how many leave with it,
    /// and how many stay because they are saved or used elsewhere.
    pub fn fate(self: *Guides, guide_id: u32) !Fate {
        var guard = try self.store.readUntracked();
        defer guard.deinit();
        var leaving: u8 = 0;
        var staying: u8 = 0;
        for (guard.value.list.slice()) |*guide| {
            if (guide.id != guide_id) continue;
            for (guide.entries.slice()) |*entry| {
                const uses = guard.value.uses(entry.ref);
                const only_here = !uses.home and !uses.work and uses.guides <= 1;
                const own = switch (entry.ref.kind) {
                    .save => if (try self.app.world.keptById(entry.ref.id)) |kept| kept.starred else false,
                    .pin => if (try self.app.tools.pinById(entry.ref.id)) |pin| !pin.brought else false,
                };
                if (only_here and !own) leaving += 1 else staying += 1;
            }
        }
        return .{ .leave = leaving, .stay = staying };
    }

    /// Makes a guide, puts the subject in it if there is one, and shows it in
    /// the sidebar with its name ready to be typed over.
    pub fn createWith(self: *Guides, subject: Subject) !void {
        const id = try self.create("") orelse return;
        if (subject != .none) _ = try self.add(id, subject);
        if (try self.app.list_mode.getUntracked() != .guides) try self.app.list_mode.set(.guides);
        if (!try self.app.show_sidebar.getUntracked()) try self.app.show_sidebar.set(true);
        try self.open.set(id);
        try self.naming.set(id);
    }

    // ---- what is pointed at ----

    /// What the open card is about: the pin, the place of the world, or the
    /// bundled map's place. Tracked.
    pub fn openSubject(self: *Guides) !Subject {
        const app = self.app;
        if (try app.tools.card.get()) |card| return .{ .pin = card.id };
        if (try app.world.card.get()) |card| return .{ .place = card.place };
        if (try app.selected.get()) |index| return .{ .place = world_mod.World.fromBundled(app.map, index) };
        return .none;
    }

    /// What a subject is called. Tracked.
    pub fn nameOf(self: *Guides, subject: Subject) !world_mod.Str(160) {
        var out: world_mod.Str(160) = .{};
        switch (subject) {
            .none => {},
            .pin => |id| if (try self.shown(.{ .kind = .pin, .id = id })) |found| {
                out = found.name;
            },
            .place => |place| out = place.name,
        }
        return out;
    }

    /// The kept thing a card's subject is, if it is kept.
    pub fn refOf(self: *Guides, subject: Subject) !?Ref {
        return switch (subject) {
            .none => null,
            .pin => |id| .{ .kind = .pin, .id = id },
            .place => |place| if (try self.app.world.keptAs(place.id())) |id| .{ .kind = .save, .id = id } else null,
        };
    }

    /// The same, keeping the subject if it is not kept yet: a pin becomes a
    /// saved pin, a place is kept without a star. Null when there is no room.
    fn keep(self: *Guides, subject: Subject) !?Ref {
        switch (subject) {
            .none => return null,
            .pin => |id| {
                const pin = try self.app.tools.pinById(id) orelse return null;
                if (!pin.saved) try self.app.tools.setSaved(id, true);
                return .{ .kind = .pin, .id = id };
            },
            .place => |place| {
                const id = try self.app.world.keep(place) orelse {
                    try self.say(.places_full);
                    return null;
                };
                return .{ .kind = .save, .id = id };
            },
        }
    }

    /// Whether a guide, Home or Work points at this.
    pub fn pointedAt(self: *Guides, ref: Ref) !bool {
        var guard = try self.store.readUntracked();
        defer guard.deinit();
        return guard.value.uses(ref).any();
    }

    /// What points at this. Tracked: an effect that asks is told when it changes.
    pub fn usesOf(self: *Guides, ref: Ref) !Uses {
        var guard = try self.store.read();
        defer guard.deinit();
        return guard.value.uses(ref);
    }

    /// The symbol and colour of the first guide a thing is in. Tracked.
    pub fn lookOf(self: *Guides, ref: Ref) !?struct { symbol: u8, colour: u8 } {
        var guard = try self.store.read();
        defer guard.deinit();
        for (guard.value.list.slice()) |*guide| {
            if (guide.has(ref) != null) return .{ .symbol = guide.symbol, .colour = guide.colour };
        }
        return null;
    }

    /// The mark a kept place of the world wears on the map, if it wears one.
    pub fn markOf(self: *Guides, entry: *const world_mod.Saved) !?world_mod.Pin.Kind {
        const uses = try self.usesOf(.{ .kind = .save, .id = entry.id });
        if (uses.home) return .home;
        if (uses.work) return .work;
        if (entry.starred) return .saved;
        // A guide's place wears its guide's badge wherever it is, the bundled map included:
        // the symbol and colour chosen for a guide are for the map.
        return if (uses.guides != 0) .guide else null;
    }

    /// What to show of a kept thing: its name where it is kept now. Null when it is gone.
    pub fn shown(self: *Guides, ref: Ref) !?Shown {
        var out: Shown = .{};
        switch (ref.kind) {
            .pin => {
                var guard = try self.app.tools.pins.read();
                defer guard.deinit();
                for (guard.value.list.slice()) |*pin| {
                    if (pin.id != ref.id) continue;
                    out.name.set(pin.title());
                    var buf: [200]u8 = undefined;
                    const where: []const u8 = if (pin.address.len != 0) pin.address.text() else "";
                    out.about.set(std.fmt.bufPrint(&buf, "Pin{s}{s}", .{ if (where.len != 0) " \u{00B7} " else "", where }) catch "Pin");
                    out.lat = pin.lat;
                    out.lon = pin.lon;
                    out.pin = true;
                    return out;
                }
                return null;
            },
            .save => {
                const entry = try self.app.world.keptById(ref.id) orelse return null;
                const place = &entry.place;
                out.name = place.name;
                var buf: [200]u8 = undefined;
                const sep: []const u8 = if (place.kind.len != 0 and place.where.len != 0) " \u{00B7} " else "";
                out.about.set(std.fmt.bufPrint(&buf, "{s}{s}{s}", .{ place.kind.text(), sep, place.where.text() }) catch "");
                out.lat = place.lat;
                out.lon = place.lon;
                out.level = place.level;
                return out;
            },
        }
    }

    /// Shows a kept thing: the map goes there and its card opens.
    pub fn go(self: *Guides, ref: Ref) !void {
        const app = self.app;
        switch (ref.kind) {
            .pin => {
                const pin = try app.tools.pinById(ref.id) orelse return;
                try app.tools.openPin(ref.id);
                try app.jumpTo(pin.lat, pin.lon, 16);
            },
            .save => {
                const entry = try app.world.keptById(ref.id) orelse return;
                // A place of the bundled map opens as itself, with its hours.
                if (world_mod.World.bundled(app.map, &entry.place)) |index| {
                    try app.select(index);
                    try app.jumpTo(entry.place.lat, entry.place.lon, 17);
                } else try app.world.visit(entry.place);
            },
        }
    }

    // ---- a guide on the map, and as a trip ----

    /// Brings every place of a guide into view at once, the short way round the planet.
    pub fn frame(self: *Guides, guide_id: u32) !void {
        const app = self.app;
        const world = app.map.world;
        var box: ?[4]f64 = null;
        var only: ?Shown = null;
        var count: usize = 0;
        var refs: [max_entries]Ref = undefined;
        {
            var guard = try self.store.readUntracked();
            defer guard.deinit();
            for (guard.value.list.slice()) |*guide| {
                if (guide.id != guide_id) continue;
                for (guide.entries.slice()) |entry| {
                    refs[count] = entry.ref;
                    count += 1;
                }
            }
        }
        for (refs[0..count]) |ref| {
            const there = try self.shown(ref) orelse continue;
            only = there;
            var here = world.fromLatLon(.{ .lat = there.lat, .lon = there.lon });
            if (box) |*b| {
                here.x = world.nearest((b[0] + b[2]) / 2, here.x);
                b.* = .{ @min(b[0], here.x), @min(b[1], here.y), @max(b[2], here.x), @max(b[3], here.y) };
            } else box = .{ here.x, here.y, here.x, here.y };
        }
        const whole = box orelse return;
        // One place, or several on one spot: there is no area to fit, only somewhere to go.
        if (whole[0] == whole[2] and whole[1] == whole[3]) return app.jumpTo(only.?.lat, only.?.lon, 16);
        try app.showArea(.{ .x0 = @floatCast(whole[0]), .y0 = @floatCast(whole[1]), .x1 = @floatCast(whole[2]), .y1 = @floatCast(whole[3]) });
    }

    /// Makes a trip of a guide: its places in its order, copied once. The
    /// guide is not changed and the trip does not follow it afterwards. When
    /// the open trip has visits, or the guide has more places than a trip
    /// holds, nothing happens yet: `trip_ask` says what would, and waits.
    pub fn startTrip(self: *Guides, guide_id: u32) !void {
        const ask = try self.tripAsk(guide_id) orelse return;
        if (ask.replaces != 0 or ask.places > trip.max_stops) return self.trip_ask.set(ask);
        try self.makeTrip(guide_id);
    }

    /// How a trip from this guide stands right now. Null for no guide or an empty one.
    fn tripAsk(self: *Guides, guide_id: u32) !?TripAsk {
        var stamp = std.hash.Wyhash.init(0);
        const places: usize = blk: {
            var guard = try self.store.readUntracked();
            defer guard.deinit();
            for (guard.value.list.slice()) |*guide| if (guide.id == guide_id) {
                for (guide.entries.slice()) |*entry| {
                    stamp.update(std.mem.asBytes(&entry.id));
                    stamp.update(std.mem.asBytes(&entry.ref.id));
                    stamp.update(&.{@backingInt(entry.ref.kind)});
                }
                break :blk guide.entries.len;
            };
            return null;
        };
        if (places == 0) return null;
        const seq = try self.app.trips.sequence.getUntracked();
        stamp.update(std.mem.sliceAsBytes(seq.id[0..seq.len]));
        return .{ .guide = guide_id, .replaces = seq.len, .places = @intCast(places), .fits = @intCast(@min(places, trip.max_stops)), .stamp = stamp.final() };
    }

    /// Yes to what `trip_ask` said, if that is still how things stand.
    pub fn confirmTrip(self: *Guides) !void {
        const ask = try self.trip_ask.getUntracked() orelse return;
        try self.trip_ask.set(null);
        // The open trip or the guide changed while the question stood: Yes was
        // to another question, so this one is asked afresh.
        const now = try self.tripAsk(ask.guide) orelse return;
        if (now.stamp != ask.stamp) {
            if (now.replaces != 0 or now.places > trip.max_stops) return self.trip_ask.set(now);
        }
        try self.makeTrip(ask.guide);
    }

    /// No: the open trip and the guide stay exactly as they are.
    pub fn cancelTrip(self: *Guides) !void {
        if (try self.trip_ask.getUntracked() != null) try self.trip_ask.set(null);
    }

    fn makeTrip(self: *Guides, guide_id: u32) !void {
        const app = self.app;
        const guide = blk: {
            var guard = try self.store.readUntracked();
            defer guard.deinit();
            for (guard.value.list.slice()) |*one| if (one.id == guide_id) break :blk one.*;
            return;
        };
        var next: trip.Trip = .{ .name = trip.text(trip.Name, guide.name.text()) };
        for (guide.entries.slice()) |entry| {
            if (next.stops.len == trip.max_stops) break;
            var stop: trip.Stop = .{ .id = next.next_id, .place = trip.Stop.no_place, .note = trip.text(trip.Note, entry.note.text()) };
            const bundled: ?@import("../portland/mapdata.zig").PlaceIndex = switch (entry.ref.kind) {
                .pin => null,
                .save => if (try app.world.keptById(entry.ref.id)) |kept| world_mod.World.bundled(app.map, &kept.place) else null,
            };
            if (bundled) |index| {
                // A place of the bundled map goes in as itself, with its door and its hours.
                stop.place = app.map.places[index].key;
            } else {
                const there = try self.shown(entry.ref) orelse continue;
                stop.spot = true;
                stop.lat = @round(there.lat * 1e6) / 1e6;
                stop.lon = @round(there.lon * 1e6) / 1e6;
                stop.label = trip.text(trip.Label, there.name.text());
            }
            next.next_id += 1;
            try next.stops.append(stop);
        }
        if (next.stops.len == 0) return;
        try app.trips.open(next);
        try app.trips.setShown(true);
    }

    // ---- a guide as a file ----

    /// A guide as it would be written: every place with what is known of it.
    pub fn asFile(self: *Guides, guide_id: u32) !?guide_file.Staged {
        const guide = blk: {
            var guard = try self.store.readUntracked();
            defer guard.deinit();
            for (guard.value.list.slice()) |*one| if (one.id == guide_id) break :blk one.*;
            return null;
        };
        var out: guide_file.Staged = .{ .name = guide.name, .symbol = guide.symbol, .colour = guide.colour };
        for (guide.entries.slice()) |entry| {
            var item: guide_file.Item = .{ .note = entry.note, .what = undefined };
            switch (entry.ref.kind) {
                .pin => {
                    var pin = try self.app.tools.pinById(entry.ref.id) orelse continue;
                    pin.id = 0;
                    item.what = .{ .pin = pin };
                },
                .save => {
                    var kept = try self.app.world.keptById(entry.ref.id) orelse continue;
                    kept.id = 0;
                    kept.starred = false;
                    item.what = .{ .place = kept };
                },
            }
            out.items[out.len] = item;
            out.len += 1;
        }
        return out;
    }

    /// Writes one guide, and only that guide, to a file. Nothing here changes.
    pub fn exportTo(self: *Guides, guide_id: u32, path: [*:0]const u8) !void {
        const staged = try self.asFile(guide_id) orelse return;
        try self.said.set(if (guide_file.write(&staged, path)) .exported else .not_written);
    }

    /// Reads a guide from a file. A file that cannot be taken whole changes
    /// nothing and says why. One that can, and raises no question, comes in.
    pub fn importFrom(self: *Guides, path: [*:0]const u8) !void {
        switch (guide_file.read(path)) {
            .problem => |why| {
                try self.cancelImport();
                try self.said.set(.{ .problem = why });
            },
            .ok => |*staged| try self.take(staged),
        }
    }

    const Room = struct { known: u8 = 0, places: usize = 0, pins: usize = 0 };

    /// How a staged guide stands against what is kept: what is here already and what would be new.
    fn room(self: *Guides, staged: *const guide_file.Staged) !Room {
        var out: Room = .{};
        var pins = try self.app.tools.pins.readUntracked();
        defer pins.deinit();
        var claimed: std.StaticBitSet(tools_mod.max_pins) = .empty;
        for (staged.list()) |*item| switch (item.what) {
            .place => |*saved| if (try self.app.world.keptAs(saved.place.id()) != null) {
                out.known += 1;
            } else {
                out.places += 1;
            },
            .pin => |*pin| {
                // A pin here answers for one pin of the file, not for two alike.
                const here = for (pins.value.list.slice(), 0..) |*mine, i| {
                    if (!claimed.isSet(i) and guide_file.samePin(mine, pin)) {
                        claimed.set(i);
                        break true;
                    }
                } else false;
                if (here) out.known += 1 else out.pins += 1;
            },
        };
        return out;
    }

    /// Takes in a guide that was read whole: checked against the room there
    /// is before anything changes, and asked about first when it shares a
    /// name or places with what is here.
    pub fn take(self: *Guides, staged: *const guide_file.Staged) !void {
        try self.cancelImport();
        const need = try self.room(staged);
        const lib_len, const name_taken = blk: {
            var guard = try self.store.readUntracked();
            defer guard.deinit();
            const taken = for (guard.value.list.slice()) |*one| {
                if (one.name.eql(&staged.name)) break true;
            } else false;
            break :blk .{ guard.value.list.len, taken };
        };
        const kept = (try self.app.world.book.getUntracked()).saved.len;
        const dropped = (try self.app.tools.pins.getUntracked()).list.len;
        if (lib_len == max_guides) return self.said.set(.guides_full);
        if (need.places > world_mod.max_saved - kept) return self.said.set(.places_full);
        if (need.pins > tools_mod.max_pins - dropped) return self.said.set(.pins_full);
        if (name_taken or need.known != 0) {
            try self.said.set(.none);
            return self.incoming.set(.{ .staged = staged.*, .name_taken = name_taken, .known = need.known });
        }
        try self.bringIn(staged);
    }

    /// Yes to the guide that is waiting.
    pub fn confirmImport(self: *Guides) !void {
        const waiting = blk: {
            var guard = try self.incoming.readUntracked();
            defer guard.deinit();
            break :blk (guard.value.* orelse return).staged;
        };
        // Through the same door again: what is kept may have changed while the question stood.
        try self.incoming.set(null);
        const need = try self.room(&waiting);
        const lib = try self.store.getUntracked();
        if (lib.list.len == max_guides) return self.said.set(.guides_full);
        if (need.places > world_mod.max_saved - (try self.app.world.book.getUntracked()).saved.len) return self.said.set(.places_full);
        if (need.pins > tools_mod.max_pins - (try self.app.tools.pins.getUntracked()).list.len) return self.said.set(.pins_full);
        try self.bringIn(&waiting);
    }

    /// No: nothing of the file is kept.
    pub fn cancelImport(self: *Guides) !void {
        var guard = try self.incoming.readUntracked();
        const any = guard.value.* != null;
        guard.deinit();
        if (any) try self.incoming.set(null);
    }

    /// Everything of a staged guide at once: its new places and pins are kept,
    /// the ones here already are shared, and the guide is added last in the list.
    fn bringIn(self: *Guides, staged: *const guide_file.Staged) !void {
        const app = self.app;
        var lib = try self.store.getUntracked();
        var book = try app.world.book.getUntracked();
        var pins = try app.tools.pins.getUntracked();
        const id = lib.next_id;
        lib.next_id += 1;
        var guide: Guide = .{ .id = id, .symbol = staged.symbol, .colour = staged.colour, .name = staged.name };
        // A second guide of one name is told apart by a number, as a second copy of a file is.
        var n: u32 = 2;
        while (for (lib.list.slice()) |*one| {
            if (one.name.eql(&guide.name)) break true;
        } else false) : (n += 1) {
            var buf: [120]u8 = undefined;
            const base = staged.name.text();
            var cut = @min(base.len, guide.name.bytes.len - 8);
            while (cut != 0 and cut < base.len and (base[cut] & 0xC0) == 0x80) cut -= 1;
            guide.name.set(std.fmt.bufPrint(&buf, "{s} {d}", .{ base[0..cut], n }) catch base);
        }
        // The pins that were here before: each answers for one pin of the file at most.
        const mine_len = pins.list.len;
        var claimed: std.StaticBitSet(tools_mod.max_pins) = .empty;
        for (staged.list()) |*item| {
            const ref: Ref = switch (item.what) {
                .place => |*saved| blk: {
                    for (book.saved.slice()) |*mine| if (mine.place.id() == saved.place.id()) break :blk .{ .kind = .save, .id = mine.id };
                    var fresh = saved.*;
                    fresh.id = book.take();
                    fresh.starred = false;
                    try book.saved.append(fresh);
                    break :blk .{ .kind = .save, .id = fresh.id };
                },
                .pin => |*pin| blk: {
                    for (pins.list.items()[0..mine_len], 0..) |*mine, i| if (!claimed.isSet(i) and guide_file.samePin(mine, pin)) {
                        claimed.set(i);
                        // In a guide now, so it is kept between runs.
                        mine.saved = true;
                        break :blk .{ .kind = .pin, .id = mine.id };
                    };
                    var fresh = pin.*;
                    fresh.id = pins.next_id;
                    pins.next_id += 1;
                    fresh.saved = true;
                    // Here for this guide only, until the user makes it their own.
                    fresh.brought = true;
                    try pins.list.append(fresh);
                    break :blk .{ .kind = .pin, .id = fresh.id };
                },
            };
            if (guide.has(ref) != null) continue;
            try guide.entries.append(.{ .id = guide.next_entry, .ref = ref, .note = item.note });
            guide.next_entry += 1;
        }
        try lib.list.append(guide);
        try app.rt.batch(.{ self, &lib, &book, &pins, &guide }, struct {
            fn run(ctx: anytype) !void {
                const guides, const next, const places, const dropped, const made = ctx;
                try guides.forget();
                try guides.app.world.book.patch(places.*);
                try guides.app.tools.pins.patch(dropped.*);
                try guides.store.patch(next.*);
                try guides.open.set(made.id);
                try guides.said.set(.{ .imported = @intCast(made.entries.len) });
            }
        }.run);
    }

    // ---- entries ----

    /// Whether the subject is in a guide. Tracked.
    pub fn inGuide(self: *Guides, guide: u32, subject: Subject) !bool {
        const ref = try self.refOf(subject) orelse return false;
        var guard = try self.store.read();
        defer guard.deinit();
        for (guard.value.list.slice()) |*one| if (one.id == guide) return one.has(ref) != null;
        return false;
    }

    /// Adds the subject to the end of a guide. Adding what is there already adds nothing.
    pub fn add(self: *Guides, guide_id: u32, subject: Subject) !bool {
        {
            var guard = try self.store.readUntracked();
            defer guard.deinit();
            const guide = for (guard.value.list.slice()) |*one| {
                if (one.id == guide_id) break one;
            } else return false;
            if (try self.refOf(subject)) |ref| if (guide.has(ref) != null) return true;
            if (guide.entries.len == max_entries) {
                try self.say(.guide_full);
                return false;
            }
        }
        const ref = try self.keep(subject) orelse return false;
        var lib = try self.store.getUntracked();
        const guide = lib.find(guide_id) orelse return false;
        try guide.entries.append(.{ .id = guide.next_entry, .ref = ref });
        guide.next_entry += 1;
        try self.forget();
        try self.store.patch(lib);
        try self.say(.none);
        return true;
    }

    /// Takes one entry out of one guide. Its note goes with it; the place stays wherever else it is.
    pub fn remove(self: *Guides, guide_id: u32, entry_id: u32) !void {
        var lib = try self.store.getUntracked();
        const guide = lib.find(guide_id) orelse return;
        for (guide.entries.slice(), 0..) |entry, i| {
            if (entry.id != entry_id) continue;
            var last: Undo = .{ .what = .entry, .index = @intCast(i), .guide = guide_id, .entry = entry };
            try self.hush();
            if (try self.wouldGo(entry.ref)) |place| try last.places.append(place);
            if (try self.pinThatMayGo(entry.ref)) |pin| try last.pins.append(pin);
            _ = try guide.entries.orderedRemove(i);
            try self.app.rt.batch(.{ self, &lib, &entry, &last }, struct {
                fn run(ctx: anytype) !void {
                    const guides, const next, const gone, const undo_it = ctx;
                    try guides.store.patch(next.*);
                    try guides.let(gone.ref);
                    try guides.undoable.set(undo_it.*);
                }
            }.run);
            if (try self.notice.getUntracked() == .guide_full) try self.say(.none);
            return;
        }
    }

    /// In if it was out, out if it was in.
    pub fn toggle(self: *Guides, guide_id: u32, subject: Subject) !void {
        if (try self.refOf(subject)) |ref| {
            var found: ?u32 = null;
            {
                var guard = try self.store.readUntracked();
                defer guard.deinit();
                for (guard.value.list.slice()) |*one| if (one.id == guide_id) {
                    found = one.has(ref);
                };
            }
            if (found) |entry| return self.remove(guide_id, entry);
        }
        _ = try self.add(guide_id, subject);
    }

    pub fn setNote(self: *Guides, guide_id: u32, entry_id: u32, text: []const u8) !void {
        const field = self.store.field(.list).atKey(guide_id).field(.entries).atKey(entry_id).field(.note);
        const now = try field.tryGet() orelse return;
        var next: Note = .{};
        next.set(text);
        if (now.eql(&next)) return;
        try self.forget();
        try field.set(next);
    }

    // ---- Home and Work ----

    /// What Home or Work points at. Tracked.
    pub fn at(self: *Guides, spot: Spot) !?Ref {
        return switch (spot) {
            .home => try self.store.field(.home).get(),
            .work => try self.store.field(.work).get(),
        };
    }

    /// Whether the subject is Home, or Work. Tracked.
    pub fn is(self: *Guides, spot: Spot, subject: Subject) !bool {
        const now = try self.at(spot) orelse return false;
        const ref = try self.refOf(subject) orelse return false;
        return now.eql(ref);
    }

    /// Makes the subject Home, or Work. What was Home before is let go of.
    pub fn set(self: *Guides, spot: Spot, subject: Subject) !bool {
        const ref = try self.keep(subject) orelse return false;
        const before = try self.swap(spot, ref);
        if (before) |old| if (!old.eql(ref)) try self.let(old);
        return true;
    }

    pub fn clear(self: *Guides, spot: Spot) !void {
        if (try self.swap(spot, null)) |old| try self.let(old);
    }

    /// Writes Home or Work and says what it was.
    fn swap(self: *Guides, spot: Spot, next: ?Ref) !?Ref {
        switch (spot) {
            inline else => |which| {
                const field = self.store.field(if (which == .home) .home else .work);
                const before = try field.getUntracked();
                const same = if (before) |old| (if (next) |new| old.eql(new) else false) else next == null;
                if (!same) try field.set(next);
                return before;
            },
        }
    }

    // ---- a kept thing going away, and coming back ----

    /// Takes a thing out of every guide and out of Home and Work, because the
    /// thing itself is being removed. What is returned puts all of it back.
    pub fn detach(self: *Guides, ref: Ref) !Stash {
        var stash: Stash = .{ .ref = ref };
        var lib = try self.store.getUntracked();
        if (lib.home) |home| if (home.eql(ref)) {
            stash.home = true;
            lib.home = null;
        };
        if (lib.work) |work| if (work.eql(ref)) {
            stash.work = true;
            lib.work = null;
        };
        for (lib.list.items()) |*guide| {
            for (guide.entries.slice(), 0..) |entry, i| {
                if (!entry.ref.eql(ref)) continue;
                stash.items[stash.len] = .{ .guide = guide.id, .index = @intCast(i), .entry = entry };
                stash.len += 1;
                _ = try guide.entries.orderedRemove(i);
                break;
            }
        }
        // The thing itself is going: a removal that pointed at it cannot be taken back as it was.
        try self.forget();
        if (stash.any()) try self.store.patch(lib);
        return stash;
    }

    /// Puts back what `detach` took, each entry where it stood with its note.
    /// Home or Work is only put back if nothing was made Home or Work since,
    /// and a guide deleted since stays deleted.
    pub fn reattach(self: *Guides, stash: *const Stash) !void {
        if (!stash.any()) return;
        var lib = try self.store.getUntracked();
        if (stash.home and lib.home == null) lib.home = stash.ref;
        if (stash.work and lib.work == null) lib.work = stash.ref;
        for (stash.items[0..stash.len]) |was| {
            const guide = lib.find(was.guide) orelse continue;
            if (guide.has(stash.ref) != null or guide.entries.len == max_entries) continue;
            try guide.entries.insert(@min(was.index, guide.entries.len), was.entry);
        }
        try self.store.patch(lib);
    }

    /// What was read from the session file.
    pub fn restore(self: *Guides, lib: Library) !void {
        try self.store.set(lib);
    }
};

const t = std.testing;
const c = @import("c");

fn spotAt(lat: f64, lon: f64, name: []const u8, osm: ?u64) world_mod.Place {
    var place: world_mod.Place = .{ .lat = lat, .lon = lon };
    if (osm) |id| place.osm = .{ .type = .node, .id = id };
    place.name.set(name);
    return place;
}

test "one pin in two guides: its name is one name everywhere, each guide's note is its own" {
    var r: world_mod.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    const guides = &r.app.guides;
    const kit = &r.app.tools;
    const pin = (try kit.drop(.{ .lat = 48.86, .lon = 2.34 })).?;
    try kit.rename(pin, "Bakery");
    const paris = (try guides.create("Paris")).?;
    const food = (try guides.create("Food")).?;
    try t.expect(try guides.add(paris, .{ .pin = pin }));
    try t.expect(try guides.add(food, .{ .pin = pin }));
    // In a guide, so it is kept between runs.
    try t.expect((try kit.pinById(pin)).?.saved);
    // Adding it again adds nothing.
    try t.expect(try guides.add(paris, .{ .pin = pin }));
    var lib = try guides.store.getUntracked();
    try t.expectEqual(1, lib.find(paris).?.entries.len);
    const in_paris = lib.find(paris).?.entries.slice()[0].id;
    const in_food = lib.find(food).?.entries.slice()[0].id;
    try guides.setNote(paris, in_paris, "croissants before nine");
    try guides.setNote(food, in_food, "closed on Mondays");

    try kit.rename(pin, "Du Pain et des Id\u{00E9}es");
    const ref: Ref = .{ .kind = .pin, .id = pin };
    try t.expectEqualStrings("Du Pain et des Id\u{00E9}es", (try guides.shown(ref)).?.name.text());
    lib = try guides.store.getUntracked();
    try t.expectEqualStrings("croissants before nine", lib.find(paris).?.entries.slice()[0].note.text());
    try t.expectEqualStrings("closed on Mondays", lib.find(food).?.entries.slice()[0].note.text());
    try t.expectEqual(Uses{ .guides = 2 }, try guides.usesOf(ref));

    // Out of one guide only.
    try guides.remove(paris, in_paris);
    lib = try guides.store.getUntracked();
    try t.expectEqual(0, lib.find(paris).?.entries.len);
    try t.expectEqualStrings("closed on Mondays", lib.find(food).?.entries.slice()[0].note.text());
    try t.expect((try kit.pinById(pin)) != null);
}

test "a place in a guide stays kept without its star, and goes when nothing points at it" {
    var r: world_mod.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    const guides = &r.app.guides;
    const w = &r.app.world;
    const tower = spotAt(48.858, 2.294, "Eiffel Tower", 5013364);
    const guide = (try guides.create("")).?;
    try t.expectEqualStrings("My Guide", (try guides.store.getUntracked()).list.slice()[0].name.text());

    // Added without ever being saved: kept, with no star, and not listed under Saved.
    try t.expect(try guides.add(guide, .{ .place = tower }));
    var book = try w.book.getUntracked();
    try t.expectEqual(1, book.saved.len);
    try t.expect(!book.saved.slice()[0].starred);
    const number = book.saved.slice()[0].id;
    try w.open(tower);
    try t.expect(!try w.card_saved.get());
    try t.expect(try guides.inGuide(guide, .{ .place = tower }));

    // Starred, then the star taken off again: still in the guide, same number.
    try t.expect(try w.toggleSaved());
    try t.expect(try w.card_saved.get());
    try t.expect(try w.toggleSaved());
    book = try w.book.getUntracked();
    try t.expectEqual(1, book.saved.len);
    try t.expectEqual(number, book.saved.slice()[0].id);
    try t.expect(!book.saved.slice()[0].starred);
    try t.expect(try guides.inGuide(guide, .{ .place = tower }));

    // Home as well; then out of the guide: Home still holds it.
    try t.expect(try guides.set(.home, .{ .place = tower }));
    try guides.toggle(guide, .{ .place = tower });
    try t.expectEqual(1, (try w.book.getUntracked()).saved.len);
    try t.expect(try guides.is(.home, .{ .place = tower }));
    // Home moves elsewhere: nothing points at the tower, and it has no star.
    const pin = (try r.app.tools.drop(.{ .lat = 1, .lon = 2 })).?;
    try t.expect(try guides.set(.home, .{ .pin = pin }));
    try t.expectEqual(0, (try w.book.getUntracked()).saved.len);
    try t.expect(!try guides.is(.home, .{ .place = tower }));
    try t.expect((try r.app.tools.pinById(pin)).?.saved);

    // A starred place is not let go when a guide lets go of it.
    try w.open(tower);
    try t.expect(try w.toggleSaved());
    try guides.toggle(guide, .{ .place = tower });
    try guides.toggle(guide, .{ .place = tower });
    try t.expectEqual(1, (try w.book.getUntracked()).saved.len);
    try guides.delete(guide);
    try t.expectEqual(1, (try w.book.getUntracked()).saved.len);
    try t.expectEqual(0, (try guides.store.getUntracked()).list.len);
}

test "a kept place wears one mark: Home or Work before the star, the star before a guide's badge" {
    var r: world_mod.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    const guides = &r.app.guides;
    const w = &r.app.world;
    const tower = spotAt(48.858, 2.294, "Eiffel Tower", 5013364);
    const louvre = spotAt(48.861, 2.336, "Louvre", 5013365);
    const guide = (try guides.create("Paris")).?;
    const kindOf = struct {
        fn kindOf(world: *world_mod.World, n: usize) !world_mod.Pin.Kind {
            const pins = try world.pins.get();
            try t.expectEqual(n, pins.len);
            return pins.items[0].kind;
        }
    }.kindOf;

    try t.expect(try guides.add(guide, .{ .place = tower }));
    try t.expectEqual(.guide, try kindOf(w, 1));
    // A star as well: the star shows.
    try w.open(tower);
    try t.expect(try w.toggleSaved());
    try w.close();
    try t.expectEqual(.saved, try kindOf(w, 1));
    // Work as well: Work shows. Then Home instead.
    try t.expect(try guides.set(.work, .{ .place = tower }));
    try t.expectEqual(.work, try kindOf(w, 1));
    try guides.clear(.work);
    try t.expect(try guides.set(.home, .{ .place = tower }));
    try t.expectEqual(.home, try kindOf(w, 1));
    // Another place as Work: two places, two marks, one each.
    try t.expect(try guides.set(.work, .{ .place = louvre }));
    const pins = try w.pins.get();
    try t.expectEqual(2, pins.len);
    try t.expectEqual(.home, pins.items[0].kind);
    try t.expectEqual(.work, pins.items[1].kind);
}

test "an entry taken out comes back where it stood with its note, once, and a newer Home is left alone" {
    var r: world_mod.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    const guides = &r.app.guides;
    const w = &r.app.world;
    const a = spotAt(48.858, 2.294, "Eiffel Tower", 5013364);
    const b = spotAt(48.861, 2.336, "Louvre", 5013365);
    const c3 = spotAt(48.853, 2.349, "Notre-Dame", 5013366);
    const guide = (try guides.create("Paris")).?;
    for ([_]world_mod.Place{ a, b, c3 }) |place| try t.expect(try guides.add(guide, .{ .place = place }));
    var lib = try guides.store.getUntracked();
    const second = lib.find(guide).?.entries.slice()[1];
    try guides.setNote(guide, second.id, "\u{7F8E}\u{8853}\u{9928} \u{00B7} mus\u{00E9}e");
    try t.expectEqual(null, try guides.undoWhat());

    // Out: its note goes with it and the place, with nothing else pointing at it, is let go.
    try guides.remove(guide, second.id);
    try t.expectEqual(.entry, (try guides.undoWhat()).?);
    try t.expectEqual(null, try w.keptById(second.ref.id));
    // Home is set elsewhere meanwhile. That is not a change to a guide.
    try t.expect(try guides.set(.home, .{ .place = c3 }));
    try t.expectEqual(.entry, (try guides.undoWhat()).?);

    try t.expect(try guides.undo());
    lib = try guides.store.getUntracked();
    const back = lib.find(guide).?.entries.slice();
    try t.expectEqual(3, back.len);
    try t.expectEqual(second.id, back[1].id);
    try t.expectEqualStrings("\u{7F8E}\u{8853}\u{9928} \u{00B7} mus\u{00E9}e", back[1].note.text());
    // The same kept place under the same number, still without a star.
    try t.expectEqual(second.ref.id, back[1].ref.id);
    try t.expectEqualStrings("Louvre", (try w.keptById(second.ref.id)).?.place.name.text());
    try t.expect(!(try w.keptById(second.ref.id)).?.starred);
    try t.expect(try guides.is(.home, .{ .place = c3 }));
    // Once.
    try t.expectEqual(null, try guides.undoWhat());
    try t.expect(!try guides.undo());
    try t.expectEqual(3, (try guides.store.getUntracked()).list.slice()[0].entries.len);

    // Any other change to a guide forgets the removal.
    try guides.remove(guide, second.id);
    try guides.rename(guide, "Paris in May");
    try t.expectEqual(null, try guides.undoWhat());
    try t.expect(!try guides.undo());
    try t.expectEqual(2, (try guides.store.getUntracked()).list.slice()[0].entries.len);

    // Saved with a star between the removal and Undo: the place is the one kept now.
    const first = (try guides.store.getUntracked()).list.slice()[0].entries.slice()[0];
    try guides.remove(guide, first.id);
    try w.open(a);
    try t.expect(try w.toggleSaved());
    const starred = (try w.keptAs(a.id())).?;
    try t.expect(try guides.undo());
    lib = try guides.store.getUntracked();
    try t.expectEqual(starred, lib.find(guide).?.entries.slice()[0].ref.id);
    try t.expectEqual(first.id, lib.find(guide).?.entries.slice()[0].id);

    // Each other change to a guide forgets it too: a place added, a note written, a look chosen, an order changed.
    const edits = [_]*const fn (*Guides, u32) anyerror!void{
        struct {
            fn run(all: *Guides, id: u32) !void {
                _ = try all.add(id, .{ .place = spotAt(10, 10, "Added", 42) });
            }
        }.run,
        struct {
            fn run(all: *Guides, id: u32) !void {
                var mine = try all.store.getUntracked();
                try all.setNote(id, mine.find(id).?.entries.slice()[0].id, "another note");
            }
        }.run,
        struct {
            fn run(all: *Guides, id: u32) !void {
                try all.setLook(id, 5, 5);
            }
        }.run,
        struct {
            fn run(all: *Guides, id: u32) !void {
                var mine = try all.store.getUntracked();
                try all.nudge(id, mine.find(id).?.entries.slice()[0].id, true);
            }
        }.run,
    };
    for (edits) |edit| {
        var now = try guides.store.getUntracked();
        const entries = now.find(guide).?.entries.slice();
        try guides.remove(guide, entries[entries.len - 1].id);
        try t.expect(try guides.undoWhat() != null);
        try edit(guides, guide);
        try t.expectEqual(null, try guides.undoWhat());
        // Something to take out next time round.
        _ = try guides.add(guide, .{ .place = spotAt(20, @floatFromInt(entries.len), "Spare", 4000 + entries.len) });
        _ = try guides.add(guide, .{ .place = spotAt(21, @floatFromInt(entries.len), "Spare too", 5000 + entries.len) });
    }
}

test "a deleted guide comes back whole in its place: name, look, order, notes and the places let go with it" {
    var r: world_mod.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    const guides = &r.app.guides;
    const w = &r.app.world;
    const one = (try guides.create("One")).?;
    const two = (try guides.create("Two")).?;
    const three = (try guides.create("Three")).?;
    const pin = (try r.app.tools.drop(.{ .lat = 1, .lon = 2 })).?;
    const a = spotAt(48.858, 2.294, "Eiffel Tower", 5013364);
    const b = spotAt(48.861, 2.336, "Louvre", 5013365);
    try t.expect(try guides.add(two, .{ .place = a }));
    try t.expect(try guides.add(two, .{ .pin = pin }));
    try t.expect(try guides.add(two, .{ .place = b }));
    // The Louvre is in another guide as well: deleting this one does not let it go.
    try t.expect(try guides.add(three, .{ .place = b }));
    try guides.setLook(two, 4, 2);
    const before = (try guides.store.getUntracked()).list.slice()[1];
    try guides.setNote(two, before.entries.slice()[0].id, "at dusk");
    const whole = (try guides.store.getUntracked()).list.slice()[1];

    try guides.delete(two);
    try t.expectEqual(.guide, (try guides.undoWhat()).?);
    try t.expectEqual(2, (try guides.store.getUntracked()).list.len);
    try t.expectEqual(null, try w.keptAs(a.id()));
    try t.expect(try w.keptAs(b.id()) != null);

    try t.expect(try guides.undo());
    const lib = try guides.store.getUntracked();
    try t.expectEqual(3, lib.list.len);
    try t.expectEqual(one, lib.list.slice()[0].id);
    try t.expectEqual(three, lib.list.slice()[2].id);
    const back = lib.list.slice()[1];
    try t.expectEqual(two, back.id);
    try t.expectEqualStrings("Two", back.name.text());
    try t.expectEqual(4, back.symbol);
    try t.expectEqual(2, back.colour);
    try t.expectEqual(whole.next_entry, back.next_entry);
    try t.expectEqual(3, back.entries.len);
    for (back.entries.slice(), whole.entries.slice()) |now, was| {
        try t.expectEqual(was.id, now.id);
        try t.expect(now.ref.eql(was.ref));
        try t.expectEqualStrings(was.note.text(), now.note.text());
    }
    try t.expectEqualStrings("Eiffel Tower", (try w.keptById(back.entries.slice()[0].ref.id)).?.place.name.text());
    try t.expect(!try guides.undo());

    // A guide made after a deletion: the deletion is not taken back over it.
    try guides.delete(one);
    _ = (try guides.create("Newer")).?;
    try t.expect(!try guides.undo());
    try t.expectEqual(3, (try guides.store.getUntracked()).list.len);
}

test "Undo brings back a place that was Home when its guide went and has been let go since, or says there is no room and stays (#1445)" {
    var r: world_mod.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    const guides = &r.app.guides;
    const w = &r.app.world;
    const a = spotAt(48.858, 2.294, "Eiffel Tower", 5013364);
    const b = spotAt(48.861, 2.336, "Louvre", 5013365);
    for ([_]bool{ true, false }) |whole_guide| {
        const guide = (try guides.create("Paris")).?;
        try t.expect(try guides.add(guide, .{ .place = a }));
        var made = try guides.store.getUntracked();
        const entry = made.find(guide).?.entries.slice()[0].id;
        try guides.setNote(guide, entry, "at dusk");
        try t.expect(try guides.set(.home, .{ .place = a }));
        // It goes while the place is still Home, so the place is not let go yet.
        if (whole_guide) try guides.delete(guide) else try guides.remove(guide, entry);
        try t.expect(try w.keptAs(a.id()) != null);
        // Home moves: now nothing points at the place and it is let go.
        try t.expect(try guides.set(.home, .{ .place = b }));
        try t.expectEqual(null, try w.keptAs(a.id()));

        // No room to keep it again: said, nothing changed, and Undo is still there.
        const before = try guides.store.getUntracked();
        var filled: usize = 0;
        while ((try w.book.getUntracked()).saved.len < world_mod.max_saved) : (filled += 1) {
            try t.expect(try w.keep(spotAt(-40, @floatFromInt(filled), "Filler", 900000 + filled)) != null);
        }
        try t.expect(!try guides.undo());
        try t.expectEqual(Said.undo_no_room, try guides.said.getUntracked());
        try t.expect(std.meta.eql(before, try guides.store.getUntracked()));
        try t.expect(try guides.undoWhat() != null);
        for (0..filled) |i| try w.release((try w.keptAs(spotAt(-40, @floatFromInt(i), "Filler", 900000 + i).id())).?);

        try t.expect(try guides.undo());
        var lib = try guides.store.getUntracked();
        const back = lib.find(guide).?;
        try t.expectEqual(1, back.entries.len);
        try t.expectEqualStrings("at dusk", back.entries.slice()[0].note.text());
        try t.expectEqualStrings("Eiffel Tower", (try w.keptById(back.entries.slice()[0].ref.id)).?.place.name.text());
        // The newer Home is left as it is.
        try t.expect(try guides.is(.home, .{ .place = b }));
        try guides.delete(guide);
        try guides.clear(.home);
    }
}

test "entries move by one or to a place, keep their numbers and notes, and stop at the ends" {
    var r: world_mod.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    const guides = &r.app.guides;
    const guide = (try guides.create("Walk")).?;
    var ids: [4]u32 = undefined;
    for (&ids, 0..) |*id, i| {
        const pin = (try r.app.tools.drop(.{ .lat = @floatFromInt(i), .lon = 2 })).?;
        try t.expect(try guides.add(guide, .{ .pin = pin }));
        id.* = (try guides.store.getUntracked()).list.slice()[0].entries.slice()[i].id;
    }
    try guides.setNote(guide, ids[0], "first");
    const order = struct {
        fn order(all: *Guides) ![4]u32 {
            var out: [4]u32 = undefined;
            for ((try all.store.getUntracked()).list.slice()[0].entries.slice(), 0..) |entry, i| out[i] = entry.id;
            return out;
        }
    }.order;
    try guides.nudge(guide, ids[0], true);
    try t.expectEqual([4]u32{ ids[1], ids[0], ids[2], ids[3] }, try order(guides));
    try guides.nudge(guide, ids[1], false);
    try t.expectEqual([4]u32{ ids[1], ids[0], ids[2], ids[3] }, try order(guides));
    try guides.nudge(guide, ids[3], true);
    try t.expectEqual([4]u32{ ids[1], ids[0], ids[2], ids[3] }, try order(guides));
    try guides.move(guide, ids[0], 3);
    try t.expectEqual([4]u32{ ids[1], ids[2], ids[3], ids[0] }, try order(guides));
    try guides.move(guide, ids[0], 99);
    try guides.move(guide, ids[3], 0);
    try t.expectEqual([4]u32{ ids[3], ids[1], ids[2], ids[0] }, try order(guides));
    try t.expectEqualStrings("first", (try guides.store.getUntracked()).list.slice()[0].entries.slice()[3].note.text());
    // A look outside the small sets is not taken.
    try guides.setLook(guide, 99, 0);
    try guides.setLook(guide, 0, 99);
    try t.expectEqual(0, (try guides.store.getUntracked()).list.slice()[0].symbol);
    try guides.setLook(guide, 5, 3);
    try t.expectEqual(5, (try guides.store.getUntracked()).list.slice()[0].symbol);
    try t.expectEqual(3, (try guides.store.getUntracked()).list.slice()[0].colour);
}

test "a guide is framed whole: one place is gone to, a pair across the date line is fitted the short way" {
    var r: world_mod.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    const guides = &r.app.guides;
    const app = &r.app;
    const guide = (try guides.create("Pacific")).?;
    // Nothing in it: nothing to show, nothing moves.
    try guides.frame(guide);
    try t.expectEqual(null, try app.jump.getUntracked());
    try t.expectEqual(null, try app.show_area.getUntracked());
    try t.expect(try guides.add(guide, .{ .place = spotAt(-17.7, 178.0, "Suva", 1) }));
    try guides.frame(guide);
    const went = (try app.jump.getUntracked()).?;
    try t.expectEqual(-17.7, went.lat);
    try t.expectEqual(178.0, went.lon);
    try t.expectEqual(null, try app.show_area.getUntracked());
    // Across the date line: four degrees wide, not three hundred and fifty-six.
    try t.expect(try guides.add(guide, .{ .place = spotAt(-13.8, -178.0, "Apia", 2) }));
    try guides.frame(guide);
    const area = (try app.show_area.getUntracked()).?.rect;
    const world = app.map.world;
    try t.expect(area.x1 > area.x0 and area.y1 > area.y0);
    try t.expect(area.x1 - area.x0 < world.width() * 5 / 360);
    try t.expect(area.x1 - area.x0 > world.width() * 3 / 360);
}

test "Start Trip copies a guide's order once, asks before it replaces a trip or leaves places out, and No changes nothing" {
    var r: world_mod.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    const guides = &r.app.guides;
    const trips = &r.app.trips;
    const guide = (try guides.create("Paris in a day")).?;
    const pin = (try r.app.tools.drop(.{ .lat = 48.8566004, .lon = 2.3522004 })).?;
    try r.app.tools.rename(pin, "Bench");
    try t.expect(try guides.add(guide, .{ .place = spotAt(48.858, 2.294, "Eiffel Tower", 5013364) }));
    try t.expect(try guides.add(guide, .{ .pin = pin }));
    try t.expect(try guides.add(guide, .{ .place = world_mod.World.fromBundled(r.app.map, 0) }));
    const first = (try guides.store.getUntracked()).list.slice()[0].entries.slice()[0].id;
    try guides.setNote(guide, first, "go up at dusk");
    const before = try guides.store.getUntracked();

    // An empty trip: made at once, in the guide's order.
    try guides.startTrip(guide);
    try t.expectEqual(null, try guides.trip_ask.getUntracked());
    var made = try (try trips.active()).store.getUntracked();
    try t.expectEqualStrings("Paris in a day", made.name.slice());
    try t.expectEqual(3, made.stops.len);
    try t.expect(made.stops.slice()[0].spot);
    try t.expectEqualStrings("Eiffel Tower", made.stops.slice()[0].label.slice());
    try t.expectEqualStrings("go up at dusk", made.stops.slice()[0].note.slice());
    try t.expectEqualStrings("Bench", made.stops.slice()[1].label.slice());
    try t.expectEqual(48.8566, made.stops.slice()[1].lat);
    // A place of the bundled map is itself in the trip.
    try t.expect(!made.stops.slice()[2].spot);
    try t.expect(std.meta.eql(r.app.map.places[0].key, made.stops.slice()[2].place));
    try t.expect(try trips.show.getUntracked());
    // The guide is as it was.
    try t.expect(std.meta.eql(before, try guides.store.getUntracked()));

    // The trip does not follow the guide afterwards.
    try guides.nudge(guide, first, true);
    made = try (try trips.active()).store.getUntracked();
    try t.expectEqualStrings("Eiffel Tower", made.stops.slice()[0].label.slice());

    // A trip with visits is not replaced without a yes. No leaves both alone.
    const mine = try trips.active();
    try guides.startTrip(guide);
    const ask = (try guides.trip_ask.getUntracked()).?;
    try t.expectEqual(3, ask.replaces);
    try t.expectEqual(3, ask.places);
    try t.expectEqual(3, ask.fits);
    try t.expectEqual(mine, try trips.active());
    try guides.cancelTrip();
    try t.expectEqual(null, try guides.trip_ask.getUntracked());
    try t.expectEqual(mine, try trips.active());
    try t.expectEqualStrings("Eiffel Tower", (try mine.store.getUntracked()).stops.slice()[0].label.slice());
    // The trip gains a visit while the question stands: Yes was to another
    // question, so it is asked afresh and nothing is replaced (#1446).
    try guides.startTrip(guide);
    _ = try trips.addSpot(.{ .lat = 48.85, .lon = 2.35 }, "Added meanwhile", .end);
    try guides.confirmTrip();
    try t.expectEqual(4, (try guides.trip_ask.getUntracked()).?.replaces);
    try t.expectEqual(mine, try trips.active());
    try t.expectEqual(4, (try mine.store.getUntracked()).stops.len);
    try guides.cancelTrip();
    // The same number of places in another order is another question too.
    try guides.startTrip(guide);
    try guides.nudge(guide, first, true);
    try guides.confirmTrip();
    try t.expect(try guides.trip_ask.getUntracked() != null);
    try t.expectEqual(mine, try trips.active());
    try guides.cancelTrip();
    // Yes: the trip is the guide as it stands now.
    try guides.startTrip(guide);
    try guides.confirmTrip();
    try t.expectEqual(null, try guides.trip_ask.getUntracked());
    try t.expectEqualStrings("Bench", (try (try trips.active()).store.getUntracked()).stops.slice()[0].label.slice());

    // More places than a trip holds: said first, with how many fit, and only the yes goes ahead.
    try trips.open(.{});
    const long = (try guides.create("Long")).?;
    for (0..trip.max_stops + 3) |i| {
        try t.expect(try guides.add(long, .{ .place = spotAt(10 + @as(f64, @floatFromInt(i)), 20, "Stop", 9000 + i) }));
    }
    try guides.startTrip(long);
    const many = (try guides.trip_ask.getUntracked()).?;
    try t.expectEqual(0, many.replaces);
    try t.expectEqual(trip.max_stops + 3, many.places);
    try t.expectEqual(trip.max_stops, many.fits);
    try t.expectEqual(0, (try trips.sequence.getUntracked()).len);
    try guides.confirmTrip();
    const cut = try (try trips.active()).store.getUntracked();
    try t.expectEqual(trip.max_stops, cut.stops.len);
    try t.expectEqual(10, cut.stops.slice()[0].lat);
    try t.expectEqual(trip.max_stops + 3, (try guides.store.getUntracked()).list.slice()[1].entries.len);
    // An empty guide starts nothing.
    const empty = (try guides.create("Empty")).?;
    try guides.startTrip(empty);
    try t.expectEqual(null, try guides.trip_ask.getUntracked());
    try t.expectEqual(trip.max_stops, (try trips.sequence.getUntracked()).len);
}

fn tourist(r: *world_mod.TestRig) !u32 {
    const guides = &r.app.guides;
    const guide = (try guides.create("\u{6771}\u{4EAC} \u{00B7} Tokyo")).?;
    const pin = (try r.app.tools.drop(.{ .lat = 35.659, .lon = 139.7001 })).?;
    try r.app.tools.rename(pin, "Bench");
    try r.app.tools.setNote(pin, "the pin's own note");
    var tower = spotAt(35.6586, 139.7454, "\u{6771}\u{4EAC}\u{30BF}\u{30EF}\u{30FC}", 66101);
    tower.kind.set("Attraction");
    tower.address.set("4-2-8 Shibakoen");
    try t.expect(try guides.add(guide, .{ .place = tower }));
    try t.expect(try guides.add(guide, .{ .pin = pin }));
    try t.expect(try guides.add(guide, .{ .place = .fromCoordinates(-33.85, 151.21) }));
    try guides.setLook(guide, 3, 4);
    const entries = (try guides.store.getUntracked()).list.slice()[0].entries;
    try guides.setNote(guide, entries.slice()[0].id, "\u{5915}\u{66AE}\u{308C}\u{306B} \u{2014} at dusk");
    try guides.setNote(guide, entries.slice()[1].id, "\u{0645}\u{0633}\u{0627}\u{0621}");
    // Last becomes first: the file must carry the order as it stands, not as it was made.
    try guides.move(guide, entries.slice()[2].id, 0);
    return guide;
}

test "a guide exported and imported on a fresh profile is the same guide: name, look, places, order, notes" {
    const dir = c.g_dir_make_tmp("maps-guide-XXXXXX", null) orelse return error.SkipZigTest;
    defer c.g_free(dir);
    const path = c.g_build_filename(dir, "tokyo.zkguide", @as(?[*:0]const u8, null));
    defer c.g_free(path);
    defer _ = std.c.rmdir(dir);
    defer _ = std.c.unlink(path);
    {
        var r: world_mod.TestRig = undefined;
        try r.start();
        defer r.stop() catch unreachable;
        const guide = try tourist(&r);
        // Another guide, and a place only it has: neither is in the file.
        const other = (try r.app.guides.create("Private")).?;
        try t.expect(try r.app.guides.add(other, .{ .place = spotAt(1, 1, "Elsewhere", 77) }));
        const before = try r.app.guides.store.getUntracked();
        try r.app.guides.exportTo(guide, path);
        try t.expectEqual(.exported, std.meta.activeTag(try r.app.guides.said.getUntracked()));
        // Exporting changes nothing here.
        try t.expect(std.meta.eql(before, try r.app.guides.store.getUntracked()));
    }
    var bytes: [*c]u8 = null;
    var len: c.gsize = 0;
    try t.expect(c.g_file_get_contents(path, &bytes, &len, null) != 0);
    defer c.g_free(bytes);
    try t.expect(std.mem.indexOf(u8, bytes[0..len], "Private") == null);
    try t.expect(std.mem.indexOf(u8, bytes[0..len], "Elsewhere") == null);

    var r: world_mod.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    const guides = &r.app.guides;
    try guides.importFrom(path);
    // Nothing to ask on a fresh profile: it is in, and on show.
    {
        var guard = try guides.incoming.readUntracked();
        defer guard.deinit();
        try t.expect(guard.value.* == null);
    }
    try t.expectEqual(3, (try guides.said.getUntracked()).imported);
    const lib = try guides.store.getUntracked();
    try t.expectEqual(1, lib.list.len);
    const back = lib.list.slice()[0];
    try t.expectEqual(back.id, (try guides.open.getUntracked()).?);
    try t.expectEqualStrings("\u{6771}\u{4EAC} \u{00B7} Tokyo", back.name.text());
    try t.expectEqual(3, back.symbol);
    try t.expectEqual(4, back.colour);
    try t.expectEqual(3, back.entries.len);
    const first = (try guides.shown(back.entries.slice()[0].ref)).?;
    try t.expectEqual(-33.85, first.lat);
    const tower = (try r.app.world.keptById(back.entries.slice()[1].ref.id)).?;
    try t.expectEqualStrings("\u{6771}\u{4EAC}\u{30BF}\u{30EF}\u{30FC}", tower.place.name.text());
    try t.expectEqualStrings("4-2-8 Shibakoen", tower.place.address.text());
    try t.expect(!tower.starred);
    try t.expectEqualStrings("\u{5915}\u{66AE}\u{308C}\u{306B} \u{2014} at dusk", back.entries.slice()[1].note.text());
    const pin = (try r.app.tools.pinById(back.entries.slice()[2].ref.id)).?;
    try t.expectEqualStrings("Bench", pin.name.text());
    // The pin's own note is shown nowhere in a guide, so it is not handed on with one.
    try t.expectEqualStrings("", pin.note.text());
    try t.expect(pin.saved);
    try t.expectEqual(35.659, pin.lat);
    try t.expectEqualStrings("\u{0645}\u{0633}\u{0627}\u{0621}", back.entries.slice()[2].note.text());
    // Nothing of it is under Saved: these are the guide's places.
    for ((try r.app.world.book.getUntracked()).saved.slice()) |kept| try t.expect(!kept.starred);

    // The same file again: it shares a name and every place, so it asks, and No changes nothing.
    const before = .{ try guides.store.getUntracked(), try r.app.world.book.getUntracked(), try r.app.tools.pins.getUntracked() };
    try guides.importFrom(path);
    {
        var guard = try guides.incoming.readUntracked();
        defer guard.deinit();
        try t.expect(guard.value.*.?.name_taken);
        try t.expectEqual(3, guard.value.*.?.known);
    }
    try t.expect(std.meta.eql(before[0], try guides.store.getUntracked()));
    try guides.cancelImport();
    try t.expect(std.meta.eql(before[0], try guides.store.getUntracked()));
    try t.expect(std.meta.eql(before[1], try r.app.world.book.getUntracked()));
    try t.expect(std.meta.eql(before[2], try r.app.tools.pins.getUntracked()));
    // Yes: a second guide, named apart, sharing the places and the pin, with notes of its own.
    try guides.importFrom(path);
    try guides.confirmImport();
    const both = try guides.store.getUntracked();
    try t.expectEqual(2, both.list.len);
    try t.expectEqualStrings("\u{6771}\u{4EAC} \u{00B7} Tokyo 2", both.list.slice()[1].name.text());
    try t.expectEqual(before[1].saved.len, (try r.app.world.book.getUntracked()).saved.len);
    try t.expectEqual(before[2].list.len, (try r.app.tools.pins.getUntracked()).list.len);
    for (both.list.slice()[0].entries.slice(), both.list.slice()[1].entries.slice()) |a, b| {
        try t.expect(a.ref.eql(b.ref));
        try t.expectEqualStrings(a.note.text(), b.note.text());
    }
    try guides.setNote(both.list.slice()[1].id, both.list.slice()[1].entries.slice()[0].id, "second guide's own");
    try t.expectEqualStrings("", (try guides.store.getUntracked()).list.slice()[0].entries.slice()[0].note.text());
}

test "two pins alike in a file come in as two: a pin here answers for one of them only (#1445)" {
    var r: world_mod.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    const guides = &r.app.guides;
    const mine = (try r.app.tools.drop(.{ .lat = 10, .lon = 20 })).?;
    try r.app.tools.rename(mine, "Locker");
    var staged: guide_file.Staged = .{};
    staged.name.set("Station");
    var locker: tools_mod.Dropped = .{ .id = 0, .lat = 10, .lon = 20, .saved = true };
    locker.name.set("Locker");
    staged.items[0] = .{ .what = .{ .pin = locker } };
    staged.items[0].note.set("left");
    staged.items[1] = .{ .what = .{ .pin = locker } };
    staged.items[1].note.set("right");
    staged.len = 2;
    try guides.take(&staged);
    {
        var asked = try guides.incoming.readUntracked();
        defer asked.deinit();
        try t.expectEqual(1, asked.value.*.?.known);
    }
    try guides.confirmImport();
    const lib = try guides.store.getUntracked();
    const made = lib.list.slice()[0];
    try t.expectEqual(2, made.entries.len);
    try t.expectEqualStrings("left", made.entries.slice()[0].note.text());
    try t.expectEqualStrings("right", made.entries.slice()[1].note.text());
    try t.expect(made.entries.slice()[0].ref.eql(.{ .kind = .pin, .id = mine }));
    try t.expect(!made.entries.slice()[1].ref.eql(made.entries.slice()[0].ref));
    try t.expectEqual(2, (try r.app.tools.pins.getUntracked()).list.len);
}

test "a pin that only came with a guide leaves with it and comes back with Undo; one made the user's own, or used as Home, stays" {
    var r: world_mod.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    const guides = &r.app.guides;
    const kit = &r.app.tools;
    var staged: guide_file.Staged = .{};
    staged.name.set("Harbour");
    for ([_][]const u8{ "Quay", "Locker", "Bench" }, 0..) |name, i| {
        var pin: tools_mod.Dropped = .{ .id = 0, .lat = 10 + @as(f64, @floatFromInt(i)), .lon = 20, .saved = true };
        pin.name.set(name);
        staged.items[i] = .{ .what = .{ .pin = pin } };
    }
    staged.items[0].note.set("meet here");
    staged.items[3] = .{ .what = .{ .place = .{ .id = 0, .starred = false, .place = spotAt(48.858, 2.294, "Eiffel Tower", 5013364) } } };
    staged.len = 4;
    try guides.take(&staged);
    const guide = (try guides.store.getUntracked()).list.slice()[0];
    const quay = guide.entries.slice()[0].ref.id;
    const locker = guide.entries.slice()[1].ref.id;
    const bench = guide.entries.slice()[2].ref.id;
    for ([_]u32{ quay, locker, bench }) |id| try t.expect((try kit.pinById(id)).?.brought);
    // Renamed, the locker is the user's own. The bench becomes Home.
    try kit.rename(locker, "My locker");
    try t.expect(!(try kit.pinById(locker)).?.brought);
    try t.expect(try guides.set(.home, .{ .pin = bench }));

    // Said before it happens: the quay and the tower go, the locker and Home stay.
    try t.expect(std.meta.eql(Fate{ .leave = 2, .stay = 2 }, try guides.fate(guide.id)));
    try guides.delete(guide.id);
    try t.expectEqual(null, try kit.pinById(quay));
    try t.expect(try kit.pinById(locker) != null);
    try t.expect(try kit.pinById(bench) != null);
    try t.expectEqual(0, (try r.app.world.book.getUntracked()).saved.len);

    // Undo: all of it, the quay under its own number and still the guide's.
    try t.expect(try guides.undo());
    var lib = try guides.store.getUntracked();
    const back = lib.find(guide.id).?;
    try t.expectEqual(4, back.entries.len);
    try t.expect(back.entries.slice()[0].ref.eql(.{ .kind = .pin, .id = quay }));
    try t.expectEqualStrings("meet here", back.entries.slice()[0].note.text());
    try t.expectEqualStrings("Quay", (try kit.pinById(quay)).?.name.text());
    try t.expect((try kit.pinById(quay)).?.brought);

    // Taken out of the guide alone, the same: gone, and back with Undo.
    try guides.remove(guide.id, back.entries.slice()[0].id);
    try t.expectEqual(null, try kit.pinById(quay));
    try t.expect(try guides.undo());
    try t.expect(try kit.pinById(quay) != null);

    // Home moves off the bench while its guide still holds it: it stays. When
    // the guide lets go of it too, it leaves, since nobody made it their own.
    try guides.clear(.home);
    try t.expect(try kit.pinById(bench) != null);
    lib = try guides.store.getUntracked();
    try guides.remove(guide.id, lib.find(guide.id).?.entries.slice()[2].id);
    try t.expectEqual(null, try kit.pinById(bench));
    // A pin dropped by hand and put in a guide never leaves with it.
    const mine = (try kit.drop(.{ .lat = 1, .lon = 2 })).?;
    try t.expect(try guides.add(guide.id, .{ .pin = mine }));
    try guides.delete(guide.id);
    try t.expect(try kit.pinById(mine) != null);
    try t.expectEqual(null, try kit.pinById(quay));
}

test "a guide file that cannot be taken changes nothing: broken, no room for the guide, its places or its pins" {
    var r: world_mod.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    const guides = &r.app.guides;
    const guide = try tourist(&r);
    const staged = (try guides.asFile(guide)).?;
    try guides.delete(guide);
    _ = try r.app.tools.remove((try r.app.tools.pins.getUntracked()).list.slice()[0].id);
    const Kept = struct { guides: Library, book: world_mod.Book, pins: tools_mod.Pins };
    const now = struct {
        fn now(rig: *world_mod.TestRig) !Kept {
            return .{ .guides = try rig.app.guides.store.getUntracked(), .book = try rig.app.world.book.getUntracked(), .pins = try rig.app.tools.pins.getUntracked() };
        }
    }.now;

    // A file that is not there, and one that is not a guide.
    var before = try now(&r);
    try guides.importFrom("/nonexistent/z-kit-maps/none.zkguide");
    try t.expectEqual(guide_file.Problem.unreadable, (try guides.said.getUntracked()).problem);
    try t.expect(std.meta.eql(before, try now(&r)));

    // No room for another guide.
    for (0..max_guides) |_| _ = (try guides.create("")).?;
    before = try now(&r);
    try guides.take(&staged);
    try t.expectEqual(.guides_full, std.meta.activeTag(try guides.said.getUntracked()));
    try t.expect(std.meta.eql(before, try now(&r)));
    try guides.delete((try guides.store.getUntracked()).list.slice()[0].id);

    // No room for its pin: one pin short.
    while ((try r.app.tools.pins.getUntracked()).list.len < tools_mod.max_pins) {
        const n = (try r.app.tools.pins.getUntracked()).list.len;
        _ = (try r.app.tools.drop(.{ .lat = 60, .lon = @floatFromInt(n) })).?;
    }
    try r.app.tools.closeCard();
    before = try now(&r);
    try guides.take(&staged);
    try t.expectEqual(.pins_full, std.meta.activeTag(try guides.said.getUntracked()));
    try t.expect(std.meta.eql(before, try now(&r)));
    try r.app.tools.remove((try r.app.tools.pins.getUntracked()).list.slice()[0].id);

    // No room for its places: room for one, and it brings two.
    var book = try r.app.world.book.getUntracked();
    while (book.saved.len < world_mod.max_saved - 1) {
        try book.saved.append(.{ .id = book.take(), .place = spotAt(-60, @floatFromInt(book.saved.len), "Filler", 500000 + book.saved.len) });
    }
    try r.app.world.book.patch(book);
    before = try now(&r);
    try guides.take(&staged);
    try t.expectEqual(.places_full, std.meta.activeTag(try guides.said.getUntracked()));
    try t.expect(std.meta.eql(before, try now(&r)));

    // One more place of room and it comes in whole.
    book = try r.app.world.book.getUntracked();
    _ = try book.saved.orderedRemove(0);
    try r.app.world.book.patch(book);
    try guides.take(&staged);
    try t.expectEqual(3, (try guides.said.getUntracked()).imported);
    const lib = try guides.store.getUntracked();
    try t.expectEqual(3, lib.list.slice()[lib.list.len - 1].entries.len);
    try t.expectEqual(world_mod.max_saved, (try r.app.world.book.getUntracked()).saved.len);
    try t.expectEqual(tools_mod.max_pins, (try r.app.tools.pins.getUntracked()).list.len);
}

test "a guide deleted lets go of its places, and its number is not given again" {
    var r: world_mod.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    const guides = &r.app.guides;
    const first = (try guides.create("One")).?;
    const second = (try guides.create("Two")).?;
    try t.expect(try guides.add(first, .{ .place = spotAt(10, 20, "A", 1) }));
    try t.expect(try guides.add(first, .{ .place = spotAt(11, 20, "B", 2) }));
    try t.expect(try guides.add(second, .{ .place = spotAt(11, 20, "B", 2) }));
    try guides.open.set(first);
    try guides.delete(first);
    try t.expectEqual(null, try guides.open.getUntracked());
    const book = try r.app.world.book.getUntracked();
    try t.expectEqual(1, book.saved.len);
    try t.expectEqualStrings("B", book.saved.slice()[0].place.name.text());
    const third = (try guides.create("Three")).?;
    try t.expect(third != first and third != second);
}

test "removing a pin takes it out of Home and its guides, and undo puts every one back where it was" {
    var r: world_mod.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    const guides = &r.app.guides;
    const kit = &r.app.tools;
    const guide = (try guides.create("Trip")).?;
    try t.expect(try guides.add(guide, .{ .place = spotAt(10, 20, "A", 1) }));
    const pin = (try kit.drop(.{ .lat = 45, .lon = 10 })).?;
    try t.expect(try guides.add(guide, .{ .pin = pin }));
    try t.expect(try guides.add(guide, .{ .place = spotAt(11, 20, "C", 3) }));
    try t.expect(try guides.set(.home, .{ .pin = pin }));
    var lib = try guides.store.getUntracked();
    try guides.setNote(guide, lib.find(guide).?.entries.slice()[1].id, "the blue door");

    // A pin something points at cannot quietly stop being saved.
    try kit.setSaved(pin, false);
    try t.expect((try kit.pinById(pin)).?.saved);

    try kit.remove(pin);
    lib = try guides.store.getUntracked();
    try t.expectEqual(2, lib.find(guide).?.entries.len);
    try t.expectEqual(null, lib.home);

    try kit.undo();
    lib = try guides.store.getUntracked();
    const entries = lib.find(guide).?.entries.slice();
    try t.expectEqual(3, entries.len);
    try t.expect(entries[1].ref.eql(.{ .kind = .pin, .id = pin }));
    try t.expectEqualStrings("the blue door", entries[1].note.text());
    try t.expect(lib.home.?.eql(.{ .kind = .pin, .id = pin }));

    // Removed again, and Home given to another place meanwhile: undo leaves the newer Home alone.
    try kit.remove(pin);
    try t.expect(try guides.set(.home, .{ .place = spotAt(10, 20, "A", 1) }));
    try kit.undo();
    lib = try guides.store.getUntracked();
    try t.expect(lib.home.?.kind == .save);
    try t.expectEqual(3, lib.find(guide).?.entries.len);
}

test "an editor bound to one entry stays with it through a reorder and lets go when the entry is removed" {
    var r: world_mod.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    const guides = &r.app.guides;
    const guide = (try guides.create("Trip")).?;
    try t.expect(try guides.add(guide, .{ .place = spotAt(10, 20, "A", 1) }));
    try t.expect(try guides.add(guide, .{ .place = spotAt(11, 20, "B", 2) }));
    const entries = guides.store.field(.list).atKey(guide).field(.entries);
    const second = (try entries.getUntracked()).slice()[1].id;
    const editor = try entries.atKey(second).attached();
    var lib = try guides.store.getUntracked();
    std.mem.reverse(Entry, lib.find(guide).?.entries.items());
    try guides.store.patch(lib);
    try editor.field(.note).set(Note.from("still B"));
    lib = try guides.store.getUntracked();
    try t.expectEqualStrings("still B", lib.find(guide).?.entries.slice()[0].note.text());
    try guides.remove(guide, second);
    try t.expectError(error.Absent, editor.field(.note).set(Note.from("nobody")));
    // A note for an entry that is gone goes nowhere.
    try guides.setNote(guide, second, "nobody");
    lib = try guides.store.getUntracked();
    try t.expectEqual(1, lib.find(guide).?.entries.len);
}

test "no room is said, and nothing is half added" {
    var r: world_mod.TestRig = undefined;
    try r.start();
    defer r.stop() catch unreachable;
    const guides = &r.app.guides;
    const guide = (try guides.create("Full")).?;
    for (0..max_entries) |i| try t.expect(try guides.add(guide, .{ .place = spotAt(@floatFromInt(i), 20, "P", 100 + i) }));
    try t.expect(!try guides.add(guide, .{ .place = spotAt(-5, 20, "One more", 999) }));
    try t.expectEqual(.guide_full, try guides.notice.getUntracked());
    // The place that did not fit was not kept for nothing.
    try t.expectEqual(max_entries, (try r.app.world.book.getUntracked()).saved.len);
    for (1..max_guides) |_| try t.expect(try guides.create("") != null);
    try t.expectEqual(null, try guides.create("Thirteenth"));
    try t.expectEqual(.guides_full, try guides.notice.getUntracked());
}
