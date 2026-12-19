//! Write-side control for Q013. The author's file is compiled as ordinary Zig.
//! A session runs a handler on the live model, then compares the model with a
//! kept copy and reports each changed leaf through 011's own `set`. No helper
//! is rewritten and nothing here knows where a pointer came from.
const std = @import("std");
const d = @import("domain");
const r = @import("runtime");

pub const Session = struct {
    store: r.Store,
    was: d.Model,

    pub fn init(a: std.mem.Allocator, n: usize) !Session {
        var store = try r.Store.init(a, n);
        errdefer store.deinit();
        var was = store.data;
        was.tasks = try a.dupe(d.Task, store.data.tasks);
        return .{ .store = store, .was = was };
    }

    pub fn deinit(c: *Session) void {
        c.store.a.free(c.was.tasks);
        c.store.deinit();
        c.* = undefined;
    }

    fn Result(comptime F: type) type {
        return @typeInfo(F).@"fn".return_type.?;
    }

    /// The event dispatcher. A handler whose first parameter is the model
    /// receives the live one. Every other argument is passed through untouched.
    pub fn call(c: *Session, comptime f: anytype, args: anytype) Result(@TypeOf(f)) {
        defer c.commit();
        const params = @typeInfo(@TypeOf(f)).@"fn".param_types;
        if (params.len == args.len) return @call(.auto, f, args);
        var full: std.meta.ArgsTuple(@TypeOf(f)) = undefined;
        full[0] = &c.store.data;
        inline for (0..args.len) |k| full[k + 1] = args[k];
        return @call(.auto, f, full);
    }

    /// Rows keep their positions. Growing the list is outside this trial.
    pub fn commit(c: *Session) void {
        const s = &c.store;
        const root = @typeInfo(d.Model).@"struct";
        inline for (root.field_names, root.field_types) |name, F| {
            if (@typeInfo(F) != .pointer) leaves(s.root().child(name), &@field(c.was, name));
        }
        const now = s.data.tasks;
        std.debug.assert(now.len == c.was.tasks.len);
        for (now, c.was.tasks, 0..) |*row, *old, i| {
            if (!std.meta.eql(row.*, old.*)) leaves(s.row(i), old);
        }
    }

    fn leaves(ref: anytype, old: anytype) void {
        const T = @TypeOf(old.*);
        // 011 finds a field's number by comparing names at compile time.
        @setEvalBranchQuota(100_000);
        if (@typeInfo(T) == .@"struct") {
            inline for (@typeInfo(T).@"struct".field_names) |name| leaves(ref.child(name), &@field(old, name));
            return;
        }
        const new = ref.ptr.*;
        if (std.meta.eql(new, old.*)) return;
        // 011's set compares before it notifies, so hand it the old value first.
        ref.ptr.* = old.*;
        ref.set(new);
        old.* = new;
    }
};
