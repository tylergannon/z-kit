//! Its own file so the cards and the window can say what is on disk without importing the session codecs.
//!
//! Whether what the user keeps reached the session file, and the words for it.
//! Only `session.zig` writes these.
const g = @import("reactive_graph");
const PlaceSet = @import("../portland/mapdata.zig").PlaceSet;

/// Whether what the user keeps is being written to the session file, and if
/// not, why not. The one place that says so: the session sets it, the window shows it.
pub const Saving = enum {
    fine,
    /// The last write did not arrive. The next change tries again.
    not_written,
    /// The file is there and could not be opened.
    unreadable,
    /// The file, or something in it, could not be understood.
    damaged,
    /// The file was written by a later version.
    newer,
    /// The file is from an older version and no whole copy of it could be put beside it.
    no_copy,
    /// Somebody else wrote the file after this run read it.
    changed_elsewhere,

    /// Whether nothing more is written this run.
    pub fn locks(saving: Saving) bool {
        return saving != .fine and saving != .not_written;
    }

    /// What a Save button says of something saved. What the file already
    /// holds is saved whatever happens next. Something saved since is only
    /// "Saved" once it is written: while nothing is written it is kept until
    /// the window closes, and after a write that did not arrive it waits for the next.
    pub fn savedLabel(saving: Saving, in_file: bool) [*:0]const u8 {
        return if (in_file or saving == .fine) "\u{2605} Saved" else if (saving.locks()) "\u{2605} Not on disk" else "\u{2605} Not saved yet";
    }

    /// The same, for the line of a card that says what the thing is.
    pub fn keptWords(saving: Saving, in_file: bool, saved: [:0]const u8) [:0]const u8 {
        return if (in_file or saving == .fine) saved else if (saving.locks()) "Kept in this window only" else "Not saved yet";
    }

    pub fn tip(saving: Saving, in_file: bool, otherwise: [*:0]const u8) [*:0]const u8 {
        return if (in_file or saving == .fine) otherwise else if (saving.locks()) kept_here else waiting;
    }

    pub const kept_here = "Kept in this window only: saved places are not being written to disk. Click to remove";
    pub const waiting = "Not saved yet: the last write did not arrive. The next change tries again. Click to remove";
};

/// What the session file held when it was last read or written whole.
pub const InFile = struct {
    /// Dropped pins and kept world places with a number below these are in the file.
    pins: u32 = 0,
    places: u32 = 0,
    saved: PlaceSet = .empty,
};

pub const Status = struct {
    now: g.RwSignal(Saving),
    /// What the session file holds, so a card can tell a thing saved there from one saved since.
    in_file: g.RwSignal(InFile),
    /// Where the session file is, for the window to say when it is not being
    /// written. Set once, before the window is built.
    path: ?[*:0]const u8 = null,
    /// Offline Only was turned on for this run because the session file could not say. Set once, likewise.
    offline_forced: bool = false,

    pub fn init(owner: g.Owner) !Status {
        return .{ .now = try .new(owner, .fine), .in_file = try .new(owner, .{}) };
    }
};
