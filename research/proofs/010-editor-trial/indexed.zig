//! One bit per visited slot. A structure bit covers negative lookups and
//! reordering. An earlier hit cannot be displaced by changing an unread
//! node unless an edge, an already visited value, or the ID sequence changes.
const std = @import("std");
const shape = @import("shape.zig");
const d = @import("domain");
const Mask = shape.Mask;
const topology: Mask = 1 << 64;
const issue: Mask = 1 << 65;
pub const Reads = struct {
    bits: Mask = 0,
    wide: bool = false,
    pub fn structure(self: *Reads) void {
        self.bits |= topology | issue;
    }
    pub fn index(self: *Reads, i: usize) usize {
        std.debug.assert(i < 64);
        self.bits |= @as(Mask, 1) << @intCast(i);
        return i;
    }
    pub fn rowDiff(old: d.Issue, new: d.Issue, stats: *shape.Stats) Mask {
        return if (shape.same(d.Issue, old, new, stats)) 0 else issue;
    }
    pub fn contextDiff(old: d.Context, new: d.Context, stats: *shape.Stats) Mask {
        std.debug.assert(new.nodes.len <= 64);
        if (old.nodes.len != new.nodes.len) return topology;
        var changed: Mask = 0;
        for (old.nodes, new.nodes, 0..) |a, b, i| {
            if (a.id != b.id) return topology;
            if (!shape.same(d.Node, a, b, stats)) changed |= @as(Mask, 1) << @intCast(i);
        }
        return changed;
    }
};
