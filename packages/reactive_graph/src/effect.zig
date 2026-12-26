//! The owner holds the sender via a node. A sleeping task holds only weak
//! references, so even an idle subscription can be closed without a cycle.
const graph = @import("graph.zig");
const Node = graph.Node;
const Observer = graph.Observer;
const Weak = @import("arc.zig").Weak;
const Runtime = @import("runtime.zig").Runtime;
const Owner = @import("owner.zig").Owner;
const ArenaItem = @import("owner.zig").ArenaItem;
const ch = @import("channel.zig");
const Task = @import("executor.zig").Task;

const Runner = struct {
    task: Task = .{ .run = run },
    rt: *Runtime,
    receiver: ch.Receiver,
    weak: Weak(Node),
    needs_start: bool,

    fn run(task: *Task) anyerror!void {
        const self: *Runner = @fieldParentPtr("task", task);
        switch (self.receiver.poll()) {
            .pending => return,
            .closed => {
                self.receiver.deinit();
                self.weak.deinit();
                self.rt.stats.tasks -= 1;
                self.rt.allocator.destroy(self);
            },
            .ready => {
                const handle = self.weak.upgrade() orelse return;
                defer handle.deinit();
                const n = handle.get();
                if (n.scope.?.paused()) {
                    if (self.needs_start) @import("owner.zig").delayStart(n.scope.?, n.sender.?);
                    return;
                }
                self.needs_start = false;
                try Node.refresh(handle);
            },
        }
    }

    fn create(handle: Observer, needs_start: bool, order: u32) !void {
        const n = handle.get();
        const rt = n.rt;
        const runner = try rt.allocator.create(Runner);
        errdefer rt.allocator.destroy(runner);
        const channel = try ch.Channel.init(rt.allocator, &rt.executor, &runner.task);
        runner.* = .{ .rt = rt, .receiver = channel.receiver, .weak = handle.downgrade(), .needs_start = needs_start };
        runner.task.order = order;
        n.sender = channel.sender;
        rt.stats.tasks += 1;
    }
};

fn stop(handle: *Observer) void {
    handle.get().stop();
    handle.deinit();
}

fn Subscription(comptime timing: enum { render, deferred, immediate }) type {
    return struct {
        const Self = @This();
        item: ArenaItem(Observer),

        pub fn new(owner: Owner, context: anytype, comptime callback: anytype) anyerror!Self {
            return init(owner, context, callback, false, Task.unordered);
        }

        /// Mount synchronously like new. On later turns, lower orders run
        /// first, ahead of ordinary effects. Equal orders retain FIFO order.
        pub fn newOrdered(owner: Owner, order: u32, context: anytype, comptime callback: anytype) anyerror!Self {
            if (timing != .render) @compileError("only render effects support ordering");
            return init(owner, context, callback, false, order);
        }

        fn init(owner: Owner, context: anytype, comptime callback: anytype, comptime by_ref: bool, order: u32) anyerror!Self {
            const Payload = struct {
                context: @TypeOf(context),
                rt: *Runtime,

                fn run(n: *Node) anyerror!bool {
                    const p: *@This() = @ptrCast(@alignCast(n.payload));
                    try @import("callback.zig").call(callback, .{if (by_ref) &p.context else p.context});
                    return false;
                }

                fn drop(p: @This()) void {
                    p.rt.stats.effects -= 1;
                }
            };
            const rt = owner.rt;
            const handle = try Node.create(rt, Payload{ .context = context, .rt = rt }, Payload.drop);
            rt.stats.effects += 1;
            defer handle.deinit();
            const n = handle.get();
            n.compute = Payload.run;
            n.scope = try owner.child();
            if (timing == .immediate) n.immediate = handle else try Runner.create(handle, timing == .deferred, order);
            const item = try ArenaItem(Observer).newWithDrop(owner, handle, stop);
            _ = handle.clone();
            errdefer item.dispose();
            switch (timing) {
                .render => try Node.refresh(handle),
                .deferred => n.sender.?.notify(),
                .immediate => {
                    // Serialize reentrant writes after this run has committed its reads.
                    rt.batch_depth += 1;
                    const result = Node.refresh(handle);
                    rt.batch_depth -= 1;
                    result catch |err| {
                        item.dispose();
                        rt.flushImmediate();
                        return err;
                    };
                    rt.flushImmediate();
                    try rt.checkImmediate();
                },
            }
            return .{ .item = item };
        }

        pub fn deinit(self: Self) void {
            self.item.dispose();
        }
    };
}

pub const RenderEffect = Subscription(.render);
pub const Effect = Subscription(.deferred);
pub const ImmediateEffect = Subscription(.immediate);

/// Dependency reads alone subscribe. Handlers run outside the dependency's
/// scope and observer, and receive the last successful dependency value.
pub fn watch(owner: Owner, context: anytype, comptime dependency: anytype, comptime handler: anytype, immediate: bool) anyerror!Effect {
    const D = @import("callback.zig").Payload(dependency);
    const State = struct {
        context: @TypeOf(context),
        rt: *Runtime,
        immediate: bool,
        previous: ?D = null,

        fn run(s: *@This()) anyerror!void {
            const value = try @import("callback.zig").call(dependency, .{s.context});
            if (s.immediate or s.previous != null) {
                const observer = s.rt.observer;
                const scope = s.rt.current_owner;
                s.rt.observer = null;
                s.rt.current_owner = null;
                defer {
                    s.rt.observer = observer;
                    s.rt.current_owner = scope;
                }
                // The dependency function succeeded. Even a failed first
                // handler needs its new reads to wake on the next edit.
                // Keep previous at the last successfully handled value.
                errdefer observer.?.get().commitSources();
                try @import("callback.zig").call(handler, .{ s.context, value, s.previous });
            }
            s.previous = value;
        }
    };
    return Effect.init(owner, State{ .context = context, .rt = owner.rt, .immediate = immediate }, State.run, true, Task.unordered);
}
