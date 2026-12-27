//! Single latest-publication and independent multi-submission actions.
//! UI tickets are generational arena handles. A worker gets only its own
//! input. Late completion after teardown merely destroys the result.
const std = @import("std");
const g = @import("root.zig");
const w = @import("worker.zig");

pub fn Outcome(comptime T: type) type {
    return union(enum) {
        ok: T,
        err: anyerror,

        pub fn deinit(self: *@This()) void {
            if (self.* == .ok) w.drop(T)(&self.ok);
        }

        pub fn from(result: anyerror!T) @This() {
            return if (result) |v| .{ .ok = v } else |err| .{ .err = err };
        }
    };
}

/// Move a result only after acquiring the write guard. A failing observer
/// must not cause the newly installed payload to be destroyed a second time.
pub fn publish(comptime T: type, dest: g.RwSignal(?Outcome(T)), result: *?Outcome(T)) !void {
    var guard = try dest.write();
    guard.replace(result.*);
    result.* = null;
    guard.deinit();
}

pub fn Action(comptime I: type, comptime O: type) type {
    return struct {
        const Self = @This();
        const Entry = struct { id: u64, job: ?*w.Job };
        const State = struct {
            allocator: std.mem.Allocator,
            dispatched: u64 = 0,
            published: ?u64 = null,
            entries: std.ArrayList(Entry) = .empty,

            fn close(s: *State) void {
                s.retireAll();
                s.entries.deinit(s.allocator);
            }

            fn retireAll(s: *State) void {
                for (s.entries.items) |e| if (e.job) |job| job.cancel();
                s.entries.clearRetainingCapacity();
            }

            fn take(s: *State, id: u64) ?Entry {
                for (s.entries.items, 0..) |e, i| {
                    if (e.id == id) return s.entries.swapRemove(i);
                }
                return null;
            }
        };

        pub const Ticket = struct {
            action: Self,
            id: u64,

            /// Cancel this dispatch only. Never roll the dispatch serial back.
            pub fn abort(ticket: Ticket) !void {
                return ticket.resolve(error.Canceled);
            }

            /// Always consumes the result, even if closed, stale or aborted.
            pub fn resolve(ticket: Ticket, result: anyerror!O) anyerror!void {
                return ticket.complete(result, true);
            }

            fn delivered(ticket: Ticket, result: anyerror!O) anyerror!void {
                return ticket.complete(result, false);
            }

            fn complete(ticket: Ticket, result: anyerror!O, manual: bool) anyerror!void {
                var output: ?Outcome(O) = .from(result);
                defer w.drop(?Outcome(O))(&output);
                const a = ticket.action;
                const state = a.item.get() orelse return;
                const entry = state.take(ticket.id) orelse return;
                if (manual) if (entry.job) |job| job.cancel();
                const count = state.entries.items.len;
                const winner = state.dispatched == ticket.id;
                const rt = a.scope.rt;
                rt.batch_depth += 1;
                {
                    defer {
                        rt.batch_depth -= 1;
                        rt.flushImmediate();
                    }
                    try a.in_flight.set(count);
                    if (count == 0) try a.input_signal.set(null);
                    if (winner and !(output.? == .err and output.?.err == error.Canceled)) {
                        try publish(O, a.result_signal, &output);
                        // Still in the publication batch. Dropping the previous
                        // result may have closed the action, so reacquire state.
                        if (a.item.get()) |live| live.published = ticket.id;
                        try a.version_signal.set(try a.version_signal.getUntracked() + 1);
                    }
                }
                try rt.checkImmediate();
            }
        };

        scope: g.Owner,
        item: g.ArenaItem(State),
        worker: *g.Worker,
        start: *const fn (*g.Worker, I, Ticket) anyerror!*g.Job,
        in_flight: g.RwSignal(usize),
        input_signal: g.RwSignal(?I),
        result_signal: g.RwSignal(?Outcome(O)),
        version_signal: g.RwSignal(usize),

        pub fn new(owner: g.Owner, worker: *g.Worker, comptime work: fn (g.Control, *const I) anyerror!O) !Self {
            if (owner.rt != worker.rt) return error.WrongRuntime;
            const scope = try owner.child();
            errdefer scope.deinit();
            return .{
                .scope = scope,
                .item = try .newWithDrop(scope, .{ .allocator = owner.rt.allocator }, State.close),
                .worker = worker,
                .start = struct {
                    fn submit(wk: *g.Worker, i: I, t: Ticket) anyerror!*g.Job {
                        return wk.submit(I, O, i, t, work, Ticket.delivered);
                    }
                }.submit,
                .in_flight = try .new(scope, 0),
                .input_signal = try .newWithDrop(scope, null, w.drop(?I)),
                .result_signal = try .newWithDrop(scope, null, w.drop(?Outcome(O))),
                .version_signal = try .new(scope, 0),
            };
        }

        pub fn deinit(self: Self) void {
            self.scope.deinit();
        }

        /// Consumes input on every path. Resolve or abort the returned ticket.
        pub fn begin(self: Self, in: I) !Ticket {
            return self.launch(in, .{});
        }

        /// Like begin, retiring all older tickets when this one is accepted.
        pub fn beginLatest(self: Self, in: I) !Ticket {
            return self.launch(in, .{ .latest = true });
        }

        /// Consumes input on every path. The returned ticket may be discarded.
        pub fn dispatch(self: Self, in: I) !Ticket {
            return self.launch(in, .{ .offload = true });
        }

        /// Like dispatch, retiring older tickets and requesting cancellation
        /// of their workers on acceptance. Pending never dips between jobs.
        pub fn dispatchLatest(self: Self, in: I) !Ticket {
            return self.launch(in, .{ .offload = true, .latest = true });
        }

        fn launch(self: Self, in: I, comptime options: struct { offload: bool = false, latest: bool = false }) !Ticket {
            var owned: ?I = in;
            defer w.drop(?I)(&owned);
            const state = self.item.get() orelse return error.Disposed;
            try state.entries.ensureUnusedCapacity(state.allocator, 1);
            const ticket = Ticket{ .action = self, .id = try std.math.add(u64, state.dispatched, 1) };
            var guard = try self.input_signal.write();
            guard.untrack();
            defer guard.deinit();
            const job = if (options.offload) blk: {
                var copy = try w.dupe(I, &in);
                errdefer w.drop(I)(&copy);
                break :blk try self.start(self.worker, copy, ticket);
            } else null;
            if (options.latest) state.retireAll();
            state.entries.appendAssumeCapacity(.{ .id = ticket.id, .job = job });
            state.dispatched = ticket.id;
            const count = state.entries.items.len;
            const rt = self.scope.rt;
            rt.batch_depth += 1;
            guard.replace(owned);
            owned = null;
            guard.publish = true;
            guard.deinit();
            const updated = self.in_flight.set(count);
            rt.batch_depth -= 1;
            rt.flushImmediate();
            errdefer ticket.abort() catch |err| rt.recordImmediateFailure(err);
            try updated;
            try rt.checkImmediate();
            return ticket;
        }

        pub fn value(self: Self) !g.ReadSignal(?Outcome(O)) {
            if (self.item.get() == null) return error.Disposed;
            return self.result_signal.split()[0];
        }

        /// Drop the retained success or error, reset publishedId and advance
        /// version once. Empty actions do nothing. Pending tickets and input
        /// are unchanged. Abort the latest ticket first to prevent a refill.
        pub fn clear(self: Self) !void {
            return self.scope.rt.batch(self, clearResult);
        }

        fn clearResult(self: Self) !void {
            const state = self.item.get() orelse return error.Disposed;
            if (state.published == null) return;

            // Acquire both writes before changing anything. A borrowed
            // version must leave the result intact and its observers asleep.
            var result = try self.result_signal.write();
            result.untrack();
            defer result.deinit();
            var revision = try self.version_signal.write();
            defer revision.deinit();
            state.published = null;
            revision.value.* += 1;
            result.publish = true;
            // The registered drop may close the owner. Only guards remain.
            result.replace(null);
        }

        /// Track the ticket ID of the retained outcome, including errors.
        /// Null before publication and after clear. Cancellation leaves it intact.
        pub fn publishedId(self: Self) !?u64 {
            var guard = try self.result_signal.read();
            defer guard.deinit();
            return (self.item.get() orelse return error.Disposed).published;
        }

        pub fn input(self: Self) !g.ReadSignal(?I) {
            if (self.item.get() == null) return error.Disposed;
            return self.input_signal.split()[0];
        }
        pub fn version(self: Self) !g.ReadSignal(usize) {
            if (self.item.get() == null) return error.Disposed;
            return self.version_signal.split()[0];
        }
        pub fn pending(self: Self) !bool {
            return try self.in_flight.get() != 0;
        }
    };
}

pub fn MultiAction(comptime I: type, comptime O: type) type {
    return struct {
        const Self = @This();
        const Active = struct {
            job: ?*g.Job = null,
            fn close(active: *Active) void {
                if (active.job) |job| job.cancel();
            }
        };
        pub const Submission = struct {
            scope: g.Owner,
            input: g.ReadSignal(?I),
            value: g.ReadSignal(?Outcome(O)),
            pending: g.ReadSignal(bool),
            canceled: g.ReadSignal(bool),
            sink: Sink,

            pub fn cancel(self: Submission) !void {
                const active = self.sink.active.get() orelse return error.Disposed;
                const job = active.job orelse return;
                job.cancel();
                try self.sink.canceled.set(true);
            }
        };

        const Sink = struct {
            active: g.ArenaItem(Active),
            input: g.RwSignal(?I),
            value: g.RwSignal(?Outcome(O)),
            pending: g.RwSignal(bool),
            canceled: g.RwSignal(bool),
            version: g.RwSignal(usize),

            fn finish(s: Sink, result: anyerror!O) anyerror!void {
                var output: ?Outcome(O) = .from(result);
                defer w.drop(?Outcome(O))(&output);
                const active = s.active.get() orelse return;
                active.job = null;
                const rt = s.active.rt;
                rt.batch_depth += 1;
                {
                    defer {
                        rt.batch_depth -= 1;
                        rt.flushImmediate();
                    }
                    try s.pending.set(false);
                    try s.version.set(try s.version.getUntracked() + 1);
                    try s.input.set(null);
                    if (!try s.canceled.getUntracked() and !(output.? == .err and output.?.err == error.Canceled)) {
                        try publish(O, s.value, &output);
                    }
                }
                try rt.checkImmediate();
            }
        };

        pub const List = struct {
            allocator: std.mem.Allocator,
            items: std.ArrayList(Submission) = .empty,
            pub fn slice(list: *const List) []const Submission {
                return list.items.items;
            }
            fn drop(list: *List) void {
                list.items.deinit(list.allocator);
            }
        };
        scope: g.Owner,
        worker: *g.Worker,
        start: *const fn (*g.Worker, I, Sink) anyerror!*g.Job,
        submissions: g.ReadSignal(List),
        version: g.ReadSignal(usize),
        list: g.RwSignal(List),
        counter: g.RwSignal(usize),

        pub fn new(owner: g.Owner, worker: *g.Worker, comptime work: fn (g.Control, *const I) anyerror!O) !Self {
            if (owner.rt != worker.rt) return error.WrongRuntime;
            const scope = try owner.child();
            errdefer scope.deinit();
            const list = try g.RwSignal(List).newWithDrop(scope, .{ .allocator = owner.rt.allocator }, List.drop);
            const counter = try g.RwSignal(usize).new(scope, 0);
            return .{
                .scope = scope,
                .worker = worker,
                .start = struct {
                    fn submit(wk: *g.Worker, in: I, s: Sink) anyerror!*g.Job {
                        return wk.submit(I, O, in, s, work, Sink.finish);
                    }
                }.submit,
                .list = list,
                .counter = counter,
                .submissions = list.split()[0],
                .version = counter.split()[0],
            };
        }

        pub fn deinit(self: Self) void {
            self.scope.deinit();
        }

        /// Consumes input even on failure. Each submission has its own
        /// cancellation flag, result and lifetime in the retained history.
        /// A synchronous history observer may fail after job acceptance.
        /// Inspect submissions before retrying a non-idempotent operation.
        pub fn dispatch(self: Self, in: I) !Submission {
            const sub = try self.prepare(in);
            try self.list.notify();
            return sub;
        }

        /// Retire the matching generation and cancel any pending job. Late
        /// delivery drops its output without advancing the completion count.
        pub fn remove(self: Self, sub: Submission) !bool {
            var guard = try self.list.write();
            guard.untrack();
            defer guard.deinit();
            for (guard.value.slice(), 0..) |entry, i| {
                if (!std.meta.eql(entry.scope, sub.scope)) continue;
                const removed = guard.value.items.orderedRemove(i);
                guard.deinit();
                removed.scope.deinit();
                try self.list.notify();
                return true;
            }
            return false;
        }

        /// Detach the history before calling destructors. Submissions made
        /// by a destructor belong to the new history.
        pub fn clear(self: Self) !void {
            var guard = try self.list.write();
            guard.untrack();
            var retired = guard.value.*;
            guard.value.items = .empty;
            guard.deinit();
            defer retired.drop();
            if (retired.slice().len == 0) return;
            for (retired.slice()) |sub| sub.scope.deinit();
            try self.list.notify();
        }

        fn prepare(self: Self, in: I) !Submission {
            var owned: ?I = in;
            defer w.drop(?I)(&owned);
            var guard = try self.list.write();
            guard.untrack();
            defer guard.deinit();
            try guard.value.items.ensureUnusedCapacity(guard.value.allocator, 1);
            const scope = try self.scope.child();
            errdefer scope.deinit();
            const sink = Sink{
                .active = try .newWithDrop(scope, .{}, Active.close),
                .input = try .newWithDrop(scope, null, w.drop(?I)),
                .value = try .newWithDrop(scope, null, w.drop(?Outcome(O))),
                .pending = try .new(scope, true),
                .canceled = try .new(scope, false),
                .version = self.counter,
            };
            var copy = try w.dupe(I, &in);
            errdefer w.drop(I)(&copy);
            var input_guard = try sink.input.write();
            input_guard.untrack();
            input_guard.replace(owned);
            owned = null;
            input_guard.deinit();
            sink.active.get().?.job = try self.start(self.worker, copy, sink);
            const sub = Submission{
                .scope = scope,
                .input = sink.input.split()[0],
                .value = sink.value.split()[0],
                .pending = sink.pending.split()[0],
                .canceled = sink.canceled.split()[0],
                .sink = sink,
            };
            guard.value.items.appendAssumeCapacity(sub);
            return sub;
        }
    };
}
