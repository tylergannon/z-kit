//! A single pending bit and a terminal wake, as in reactive_graph/channel.rs.
//! Receiver is unique. Its task must live through receiver.deinit().
const std = @import("std");
const ex = @import("executor.zig");
const Arc = @import("arc.zig").Arc;
const Weak = @import("arc.zig").Weak;

const State = struct {
    executor: *ex.Executor,
    task: ?*ex.Task,
    pending: bool = false,

    fn wake(self: *State) void {
        if (self.task) |task| self.executor.enqueue(task);
    }
};

pub const Sender = struct {
    state: Arc(State),

    pub fn notify(self: Sender) void {
        self.state.get().pending = true;
        self.state.get().wake();
    }

    pub fn clone(self: Sender) Sender {
        return .{ .state = self.state.clone() };
    }

    pub fn deinit(self: Sender) void {
        self.state.deinit();
    }
};

pub const Receiver = struct {
    state: Weak(State),
    executor: *ex.Executor,
    task: *ex.Task,

    pub fn poll(self: Receiver) enum { ready, pending, closed } {
        const state = self.state.upgrade() orelse return .closed;
        defer state.deinit();
        if (!state.get().pending) return .pending;
        state.get().pending = false;
        return .ready;
    }

    pub fn deinit(self: Receiver) void {
        if (self.state.upgrade()) |s| {
            s.get().task = null;
            s.deinit();
        }
        self.executor.cancel(self.task);
        self.state.deinit();
    }
};

pub const Channel = struct {
    sender: Sender,
    receiver: Receiver,

    pub fn init(allocator: std.mem.Allocator, executor: *ex.Executor, task: *ex.Task) !Channel {
        const state = try Arc(State).newWithDrop(allocator, .{ .executor = executor, .task = task }, State.wake);
        return .{
            .sender = .{ .state = state },
            .receiver = .{ .state = state.downgrade(), .executor = executor, .task = task },
        };
    }
};
