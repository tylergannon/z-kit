//! A small bridge between the value boundary in 003 and the list in 004.
pub const list = @import("list");
const replace = @import("replacement").replace;
const Task = list.Task;

pub const domain = struct {
    pub fn finish(task: Task) !Task {
        var next = task;
        next.done = true;
        next.points += 1;
        return next;
    }

    pub fn reject(_: Task) error{Rejected}!Task {
        return error.Rejected;
    }

    pub fn mutating(task: *Task) anyerror!Task {
        task.done = true;
        return task.*;
    }

    pub fn discard(_: Task) void {}
};

const Edit = *const fn (Task) anyerror!Task;

// Force signature checks when the generated module is imported, including
// handlers that this host never calls. Zig checks the return type as well.
pub fn check(comptime helper: anytype, comptime where: []const u8) void {
    @import("replacement").requireValue(Task);
    const info = @typeInfo(@TypeOf(helper));
    if (info != .@"fn" or info.@"fn".param_types.len != 1 or info.@"fn".param_types[0] != Task)
        @compileError(where ++ " must take one Task by value");
    const result = info.@"fn".return_type orelse @compileError(where ++ " requires a concrete result");
    if (@typeInfo(result) != .error_union or @typeInfo(result).error_union.payload != Task)
        @compileError(where ++ " must return a Task or an error");
    const typed: Edit = helper;
    _ = typed;
}

// Single-threaded, non-reentrant. No flush between writes. Task is flat here.
pub fn apply(model: *list.Model, id: list.Id, helper: Edit) !void {
    var next = model.get(id) orelse return error.Missing;
    if (try replace(Task, &next, helper)) {
        inline for (@typeInfo(Task).@"struct".field_names) |name| {
            try model.set(id, name, @field(next, name));
        }
    }
}

const std = @import("std");
// A sink may retain text. Provide immutable storage for every byte value.
const scores = blk: {
    @setEvalBranchQuota(1_000_000);
    var table: [256][]const u8 = undefined;
    for (&table, 0..) |*s, i| s.* = std.fmt.comptimePrint("{d}", .{i});
    break :blk table;
};

pub fn rowBinding(comptime field: []const u8, comptime yes: ?list.Text, comptime no: ?list.Text) fn (comptime usize) list.Binding {
    return struct {
        fn at(comptime index: usize) list.Binding {
            return struct {
                fn evaluate(r: *list.Reader) std.mem.Allocator.Error!list.Text {
                    const id = try r.idAt(index) orelse return "missing";
                    const value = (try r.field(id, field)).?;
                    if (comptime yes != null) return if (value) yes.? else no.?;
                    return scores[value];
                }
            }.evaluate;
        }
    }.at;
}
