const std = @import("std");
const t = std.testing;
const d = @import("domain");
const app = @import("app");
const plain = @import("plain");

const Filter = struct {
    deps: std.EnumSet(d.Field) = .empty,
    dirty: bool = true,
    shown: bool = false,
    runs: usize = 0,

    fn read(raw: *anyopaque, key: d.Key) void {
        const self: *Filter = @ptrCast(@alignCast(raw));
        self.deps.insert(key.field);
    }

    fn change(raw: *anyopaque, key: d.Key) void {
        const self: *Filter = @ptrCast(@alignCast(raw));
        if (self.deps.contains(key.field)) self.dirty = true;
    }

    fn refresh(self: *Filter, row: *d.Task, comptime view: anytype) void {
        if (!self.dirty) return;
        self.deps = .empty;
        self.dirty = false;
        var ctx = self.context(row);
        self.shown = view(&ctx, ctx.rows, 0);
        self.runs += 1;
    }

    fn context(self: *Filter, row: *d.Task) d.Context {
        return .{ .rows = @as(*[1]d.Task, row), .allocator = t.allocator, .observer = .{
            .user = self,
            .onRead = read,
            .onChange = change,
        } };
    }
};

test "hidden row appears through a helper in both forms of the filter" {
    inline for (.{ app.direct, app.copied }, 0..) |view, i| {
        var row: d.Task = .{};
        defer row.deinit(t.allocator);
        var expected = [_]d.Task{.{}};
        var filter: Filter = .{};
        filter.refresh(&row, view);
        try t.expect(!filter.shown);
        const deps = filter.deps.count();
        var rename = filter.context(&row);
        app.rename(&rename, &row, "new");
        plain.rename(&expected[0], "new");
        try rename.commit();
        filter.refresh(&row, view);
        try t.expectEqual(plain.direct(&expected, 0), filter.shown);
        std.debug.print("filter {d}, initial fields {d}, rename reruns {d}\n", .{ i, deps, filter.runs - 1 });
        var finish = filter.context(&row);
        app.finish(&finish, &row);
        plain.finish(&expected[0]);
        try finish.commit();
        filter.refresh(&row, view);
        try t.expectEqual(plain.direct(&expected, 0), filter.shown);
        try t.expect(!filter.shown);
        var urgent = filter.context(&row);
        app.urgent(&urgent, &row);
        plain.urgent(&expected[0]);
        try urgent.commit();
        filter.refresh(&row, view);
        try t.expectEqual(plain.direct(&expected, 0), filter.shown);
        try t.expect(filter.shown);
        try t.expectEqualDeep(expected[0], row);
    }
}
