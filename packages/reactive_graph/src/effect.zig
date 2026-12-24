//! The owner holds the sender via a node. A sleeping task holds only weak
//! references, so even an idle subscription can be closed without a cycle.
const std = @import("std");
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
                try Node.refresh(handle);
            },
        }
    }

    fn create(handle: Observer) !void {
        const n = handle.get();
        const rt = n.rt;
        const runner = try rt.allocator.create(Runner);
        errdefer rt.allocator.destroy(runner);
        const channel = try ch.Channel.init(rt.allocator, &rt.executor, &runner.task);
        runner.* = .{ .rt = rt, .receiver = channel.receiver, .weak = handle.downgrade() };
        n.sender = channel.sender;
        rt.stats.tasks += 1;
    }
};

fn stop(handle: *Observer) void {
    handle.get().stop();
    handle.deinit();
}

fn Subscription(comptime sync: bool) type {
    return struct {
        const Self = @This();
        item: ArenaItem(Observer),

        pub fn new(owner: Owner, context: anytype, comptime callback: anytype) anyerror!Self {
            const Payload = struct {
                context: @TypeOf(context),
                rt: *Runtime,

                fn run(n: *Node) anyerror!bool {
                    const p: *@This() = @ptrCast(@alignCast(n.payload));
                    try callback(p.context);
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
            try Runner.create(handle);
            const item = try ArenaItem(Observer).newWithDrop(owner, handle, stop);
            _ = handle.clone();
            errdefer item.dispose();
            if (sync) try Node.refresh(handle) else n.sender.?.notify();
            return .{ .item = item };
        }

        pub fn deinit(self: Self) void {
            self.item.dispose();
        }
    };
}

pub const RenderEffect = Subscription(true);
pub const Effect = Subscription(false);
