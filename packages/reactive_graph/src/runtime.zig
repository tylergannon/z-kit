const std = @import("std");
const owner = @import("owner.zig");
const Executor = @import("executor.zig").Executor;
const graph = @import("graph.zig");

pub const Stats = struct {
    owners: usize = 0,
    nodes: usize = 0,
    guards: usize = 0,
    effects: usize = 0,
    tasks: usize = 0,
    unobserved_reads: usize = 0,
};

/// Keep this at a stable address. All graph operations are single-threaded.
pub const Runtime = struct {
    allocator: std.mem.Allocator,
    arena: owner.Arena = .{},
    executor: Executor = .{},
    current_owner: ?owner.Owner = null,
    observer: ?graph.Observer = null,
    stats: Stats = .{},
    push_id: u64 = 0,

    pub fn init(allocator: std.mem.Allocator) Runtime {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Runtime) void {
        self.executor.clearWake();
        self.arena.deinit(self);
        self.executor.runUntilIdle() catch @panic("unexpected task failure during shutdown");
        const s = self.stats;
        std.debug.assert(s.owners == 0 and s.nodes == 0 and s.effects == 0 and s.guards == 0 and s.tasks == 0);
        self.* = undefined;
    }
};
