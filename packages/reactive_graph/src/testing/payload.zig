//! Defines worker inputs for tests of owned results or gated computations.
const std = @import("std");
const g = @import("../root.zig");
const t = std.testing;
const Gate = @import("worker_host.zig").Gate;

/// Owned text, the shape a route or decoded tile has.
pub const Text = struct {
    gpa: std.mem.Allocator,
    s: []u8,
    pub fn init(gpa: std.mem.Allocator, s: []const u8) !Text {
        return .{ .gpa = gpa, .s = try gpa.dupe(u8, s) };
    }
    pub fn clone(self: *const Text) !Text {
        return init(self.gpa, self.s);
    }
    pub fn deinit(self: *Text) void {
        self.gpa.free(self.s);
    }
};

pub const Q = struct {
    text: Text,
    gate: ?*Gate = null,
    pub fn clone(self: *const Q) !Q {
        return .{ .text = try self.text.clone(), .gate = self.gate };
    }
    pub fn deinit(self: *Q) void {
        self.text.deinit();
    }
};
pub fn q(s: []const u8, gate: ?*Gate) !Q {
    return .{ .text = try Text.init(t.allocator, s), .gate = gate };
}
/// Waits for its gate or its cancel flag, then upper-cases.
pub fn shout(c: g.Control, in: *const Q) anyerror!Text {
    if (in.gate) |gate| while (!gate.load(.acquire)) {
        try c.check();
        try c.io.sleep(.fromMilliseconds(1), .awake);
    };
    if (in.text.s.len == 0) return error.Empty;
    const out = try Text.init(c.gpa, in.text.s);
    for (out.s) |*b| b.* = std.ascii.toUpper(b.*);
    return out;
}

pub const Num = struct { n: u32, gate: ?*Gate };
pub fn square(c: g.Control, in: *const Num) anyerror!u32 {
    if (in.gate) |gate| while (!gate.load(.acquire)) {
        try c.check();
        try c.io.sleep(.fromMilliseconds(1), .awake);
    };
    return in.n * in.n;
}
pub const Src = struct { sig: g.RwSignal(u32), gate: ?*Gate };
pub fn source(s: Src) !Num {
    return .{ .n = try s.sig.get(), .gate = s.gate };
}
