const std = @import("std");
const owner = @import("owner.zig");
const Executor = @import("executor.zig").Executor;
const graph = @import("graph.zig");
const Pool = @import("arc.zig").Pool;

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
    nodes: Pool = .{},
    arena: owner.Arena = .{},
    executor: Executor = .{},
    immediate: Executor = .{},
    batch_depth: usize = 0,
    pending_error: ?anyerror = null,
    current_owner: ?owner.Owner = null,
    observer: ?graph.Observer = null,
    tracking_depth: usize = 0,
    transition: ?@import("async_derived.zig").Barrier = null,
    stats: Stats = .{},
    push_id: u64 = 0,

    pub fn init(allocator: std.mem.Allocator) Runtime {
        return .{ .allocator = allocator };
    }

    /// Whether a tracked read here can subscribe the current observer.
    /// Lazy sources can skip allocating triggers when this returns false.
    pub fn isTracking(self: *const Runtime) bool {
        return self.observer != null;
    }

    pub fn batch(self: *Runtime, context: anytype, comptime f: anytype) anyerror!void {
        self.batch_depth += 1;
        const result = @import("callback.zig").call(f, .{context});
        self.batch_depth -= 1;
        self.flushImmediate();
        // Consume both results at this boundary. The body error takes
        // precedence if the writes it made also caused an effect to fail.
        const effects = self.checkImmediate();
        try result;
        try effects;
    }

    // A guard may be closed with defer and cannot return an error. Remember
    // the first failure until a fallible commit or explicit check consumes it.
    pub fn flushImmediate(self: *Runtime) void {
        if (self.batch_depth != 0 or self.immediate.running) return;
        // Keep failures local until all siblings finish. A later callback
        // may itself write and check the result of that unrelated write.
        var failure: ?anyerror = null;
        while (self.immediate.hasWork()) {
            self.immediate.drain() catch |err| {
                if (failure == null) failure = err;
            };
        }
        if (failure) |err| self.recordImmediateFailure(err);
    }

    /// Preserve the first unconsumed failure from a guard or publication
    /// that cannot return an error directly.
    pub fn recordImmediateFailure(self: *Runtime, err: anyerror) void {
        if (self.pending_error == null) self.pending_error = err;
    }

    /// Take the pending error once, leaving the next publication independent.
    pub fn checkImmediate(self: *Runtime) anyerror!void {
        if (self.pending_error) |err| {
            self.pending_error = null;
            return err;
        }
    }

    pub fn deinit(self: *Runtime) void {
        self.executor.clearWake();
        self.arena.deinit(self);
        self.executor.runUntilIdle() catch @panic("unexpected task failure during shutdown");
        const s = self.stats;
        std.debug.assert(s.owners == 0 and s.nodes == 0 and s.effects == 0 and s.guards == 0 and s.tasks == 0);
        // Exported weak handles may still hold slots of expired nodes.
        self.nodes.deinit();
        self.* = undefined;
    }
};
