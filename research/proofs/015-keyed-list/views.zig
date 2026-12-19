//! Views written by hand in the form a compiler would emit, as in proof 004.
//! Reads go through 011's tracked references. An item is named by its key.
const d = @import("domain");
const r = @import("runtime");
const k = @import("keyed");

fn session(s: *r.Store) *k.Session {
    return @alignCast(@fieldParentPtr("store", s));
}

pub fn done(s: *r.Store, id: usize) u16 {
    const task = session(s).item(id) orelse return k.missing;
    return if (task.child("flags").child("done").get()) 1 else 0;
}

pub fn urgent(s: *r.Store, id: usize) u16 {
    const task = session(s).item(id) orelse return k.missing;
    return if (task.child("flags").child("urgent").get()) 1 else 0;
}

pub fn points(s: *r.Store, id: usize) u16 {
    const task = session(s).item(id) orelse return k.missing;
    return task.child("points").get();
}

/// Follows the list's shape only.
pub fn count(s: *r.Store, _: usize) u16 {
    return @intCast(session(s).order().len);
}

/// Follows a position: whoever is first.
pub fn first(s: *r.Store, _: usize) u16 {
    const all = session(s).order();
    if (all.len == 0) return k.missing;
    return session(s).item(all[0].id).?.child("points").get();
}

/// Follows one item by key until it is removed, wherever it moves.
pub fn chosen(s: *r.Store, _: usize) u16 {
    const c = session(s);
    const id = c.root().child("selected").get() orelse return k.missing;
    const task = c.item(id) orelse return k.missing;
    return task.child("points").get();
}
