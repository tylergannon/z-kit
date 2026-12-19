const std = @import("std");
const domain = @import("domain.zig");

const Editor = domain.Editor;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectError = std.testing.expectError;
const expectEqualStrings = std.testing.expectEqualStrings;

test "selection follows an issue through reorder and undo" {
    var editor = Editor.init(std.testing.allocator);
    defer editor.deinit();
    try expectEqual(@as(usize, 0), editor.items.items.len);
    try expectEqual(@as(?u64, null), editor.context.selected);
    try expect(!editor.context.inspector_open);

    try editor.apply(.{ .insert = .{ .title = "Lap timer", .owner = "Ada" } });
    try editor.apply(.{ .insert = .{ .title = "Lap timer" } });
    const selected = editor.items.items[0].id;
    const other = editor.items.items[1].id;
    try expect(selected != other);
    try editor.apply(.{ .select = selected });
    try editor.apply(.{ .set_inspector_open = true });
    try editor.apply(.{ .set_done = .{ .id = selected, .done = true } });
    try editor.apply(.{ .set_urgent = .{ .id = selected, .urgent = true } });
    try editor.apply(.{ .move = .{ .id = selected, .to = 1 } });
    try expectEqual(other, editor.items.items[0].id);
    try expectEqual(selected, editor.items.items[1].id);
    try expectEqual(@as(?u64, selected), editor.context.selected);

    try editor.apply(.{ .delete = selected });
    try expect(editor.find(selected) == null);
    try expectEqual(@as(?u64, null), editor.context.selected);
    try editor.apply(.{ .insert = .{ .title = "Lap timer" } });
    const inserted = editor.items.items[1].id;
    try expect(inserted > other and inserted > selected);
    try editor.apply(.undo_delete);
    try expectEqual(selected, editor.items.items[1].id);
    try expectEqual(inserted, editor.items.items[2].id);
    try expectEqual(@as(?u64, selected), editor.context.selected);
    try expect(editor.context.inspector_open);
    const restored = editor.find(selected).?;
    try expectEqualStrings("Lap timer", restored.title);
    try expectEqualStrings("Ada", restored.owner.?);
    try expect(restored.flags.done and restored.flags.urgent);
}

test "editor owns text and supports in-place and growing renames" {
    var editor = Editor.init(std.testing.allocator);
    defer editor.deinit();
    var title = "Draft".*;
    var owner = "Ada".*;
    try editor.apply(.{ .insert = .{ .title = &title, .owner = &owner } });
    const id = editor.items.items[0].id;
    title[0] = 'G';
    owner[0] = 'E';
    try expectEqualStrings("Draft", editor.find(id).?.title);
    try expectEqualStrings("Ada", editor.find(id).?.owner.?);

    const buffer = editor.find(id).?.title;
    const copied_title = buffer[0..5].*;
    try editor.apply(.{ .rename = .{ .id = id, .title = "Final" } });
    try expectEqual(buffer.ptr, editor.find(id).?.title.ptr);
    try expectEqualStrings("Final", buffer);
    try expectEqualStrings("Draft", &copied_title);

    const old_address = @intFromPtr(buffer.ptr);
    try editor.apply(.{ .rename = .{ .id = id, .title = "Final checklist" } });
    const grown = editor.find(id).?.title;
    try expect(@intFromPtr(grown.ptr) != old_address);
    try expectEqualStrings("Final checklist", grown);
    try editor.apply(.{ .rename = .{ .id = id, .title = grown[6..] } });
    try expectEqualStrings("checklist", editor.find(id).?.title);

    try editor.apply(.{ .set_owner = .{ .id = id, .owner = &owner } });
    owner[0] = 'A';
    try expectEqualStrings("Eda", editor.find(id).?.owner.?);
    try editor.apply(.{ .set_owner = .{ .id = id, .owner = null } });
    try expect(editor.find(id).?.owner == null);
}

test "filters combine title, completion and ownership while selection stays by ID" {
    var editor = Editor.init(std.testing.allocator);
    defer editor.deinit();
    try editor.apply(.{ .insert = .{ .title = "Bug in timer", .owner = "Ada" } });
    try editor.apply(.{ .insert = .{ .title = "Bug in clock" } });
    try editor.apply(.{ .insert = .{ .title = "Log timer data" } });
    const timer = editor.items.items[0].id;
    const clock = editor.items.items[1].id;
    const log = editor.items.items[2].id;
    try editor.apply(.{ .select = timer });
    try editor.apply(.{ .set_filter = .open });
    var query = "Bug".*;
    try editor.apply(.{ .set_query = &query });
    query[0] = 'b';
    try expect(domain.visible(editor.find(timer).?, &editor.context));
    try expect(domain.visible(editor.find(clock).?, &editor.context));
    try expect(!domain.visible(editor.find(log).?, &editor.context));

    try editor.apply(.complete_visible);
    try expect(editor.find(timer).?.flags.done);
    try expect(editor.find(clock).?.flags.done);
    try expect(!editor.find(log).?.flags.done);
    for (editor.items.items) |*issue| try expect(!domain.visible(issue, &editor.context));
    try expectEqual(@as(?u64, timer), editor.context.selected);

    try editor.apply(.{ .insert = .{ .title = "Bug in calendar" } });
    try expect(domain.visible(&editor.items.items[3], &editor.context));
    try editor.apply(.{ .set_filter = .done });
    try expect(domain.visible(editor.find(timer).?, &editor.context));
    try expect(!domain.visible(&editor.items.items[3], &editor.context));
    try editor.apply(.{ .set_filter = .unassigned });
    try expect(!domain.visible(editor.find(timer).?, &editor.context));
    try expect(domain.visible(editor.find(clock).?, &editor.context));
    try editor.apply(.{ .rename = .{ .id = clock, .title = "Log in clock" } });
    try expect(!domain.visible(editor.find(clock).?, &editor.context));
    try editor.apply(.{ .set_query = "" });
    try expect(domain.visible(editor.find(clock).?, &editor.context));
}

test "latest title submission wins and each reply can settle it once" {
    var editor = Editor.init(std.testing.allocator);
    defer editor.deinit();
    try editor.apply(.{ .insert = .{ .title = "Draft" } });
    try editor.apply(.{ .insert = .{ .title = "Other" } });
    const id = editor.items.items[0].id;
    const other = editor.items.items[1].id;

    try editor.apply(.{ .submit = id });
    const first = editor.find(id).?.save.saving;
    try editor.apply(.{ .submit = id });
    const second = editor.find(id).?.save.saving;
    try editor.apply(.{ .submit = other });
    const other_ticket = editor.find(other).?.save.saving;
    try expect(first < second and second < other_ticket);

    try editor.apply(.{ .acknowledge = .{ .id = id, .ticket = first, .result = .{ .rejected = .conflict } } });
    try editor.apply(.{ .acknowledge = .{ .id = id, .ticket = other_ticket, .result = .accepted } });
    try expectEqual(second, editor.find(id).?.save.saving);
    try editor.apply(.{ .rename = .{ .id = id, .title = "Draft" } });
    try expectEqual(second, editor.find(id).?.save.saving);
    try editor.apply(.{ .acknowledge = .{ .id = id, .ticket = second, .result = .{ .rejected = .invalid_title } } });
    try editor.apply(.{ .acknowledge = .{ .id = id, .ticket = second, .result = .accepted } });
    try expectEqual(domain.Rejection.invalid_title, editor.find(id).?.save.rejected);
    try editor.apply(.{ .rename = .{ .id = id, .title = "Final" } });
    try expect(editor.find(id).?.save == .idle);

    try editor.apply(.{ .submit = id });
    const third = editor.find(id).?.save.saving;
    try editor.apply(.{ .rename = .{ .id = id, .title = "Final checklist" } });
    try editor.apply(.{ .acknowledge = .{ .id = id, .ticket = third, .result = .{ .rejected = .unavailable } } });
    try expect(editor.find(id).?.save == .idle);
    try editor.apply(.{ .acknowledge = .{ .id = other, .ticket = other_ticket, .result = .accepted } });
    try expect(editor.find(other).?.save == .idle);
}

test "undo restores identity without reviving a pending save or taking a new selection" {
    var editor = Editor.init(std.testing.allocator);
    defer editor.deinit();
    try editor.apply(.{ .insert = .{ .title = "Draft" } });
    try editor.apply(.{ .insert = .{ .title = "Other" } });
    const id = editor.items.items[0].id;
    const other = editor.items.items[1].id;
    try editor.apply(.{ .select = id });
    try editor.apply(.{ .submit = id });
    const old_ticket = editor.find(id).?.save.saving;
    try editor.apply(.{ .delete = id });
    try editor.apply(.{ .acknowledge = .{ .id = id, .ticket = old_ticket, .result = .accepted } });
    try editor.apply(.{ .select = other });
    try editor.apply(.undo_delete);
    try expectEqual(@as(?u64, other), editor.context.selected);
    try expect(editor.find(id).?.save == .idle);
    try editor.apply(.{ .submit = id });
    const new_ticket = editor.find(id).?.save.saving;
    try expect(new_ticket > old_ticket);
    try editor.apply(.{ .acknowledge = .{ .id = id, .ticket = old_ticket, .result = .accepted } });
    try expectEqual(new_ticket, editor.find(id).?.save.saving);
    try editor.apply(.{ .acknowledge = .{ .id = id, .ticket = new_ticket, .result = .{ .rejected = .conflict } } });
    try editor.apply(.{ .delete = id });
    try editor.apply(.undo_delete);
    try expectEqual(domain.Rejection.conflict, editor.find(id).?.save.rejected);
}

test "invalid edits preserve the list and undo covers the latest deletion" {
    var editor = Editor.init(std.testing.allocator);
    defer editor.deinit();
    try editor.apply(.undo_delete);
    try editor.apply(.{ .insert = .{ .title = "First", .owner = "Ada" } });
    try editor.apply(.{ .insert = .{ .title = "Second", .owner = "Lin" } });
    const first = editor.items.items[0].id;
    const second = editor.items.items[1].id;
    try expectError(error.InvalidPosition, editor.apply(.{ .move = .{ .id = first, .to = 2 } }));
    try expectEqual(first, editor.items.items[0].id);
    try editor.apply(.{ .move = .{ .id = second, .to = 0 } });
    try expectEqual(second, editor.items.items[0].id);
    try editor.apply(.{ .delete = first });
    try editor.apply(.{ .delete = second });
    try expectError(error.UnknownIssue, editor.apply(.{ .select = first }));
    try expectError(error.UnknownIssue, editor.apply(.{ .delete = second }));
    try editor.apply(.undo_delete);
    try editor.apply(.undo_delete);
    try expect(editor.find(first) == null);
    try expectEqualStrings("Lin", editor.find(second).?.owner.?);
    try expectEqual(@as(usize, 1), editor.items.items.len);
    try editor.apply(.{ .delete = second });
}

fn allocationScenario(allocator: std.mem.Allocator) !void {
    var editor = Editor.init(allocator);
    defer editor.deinit();
    editor.apply(.{ .insert = .{ .title = "Short", .owner = "Ada" } }) catch |err| {
        try expectEqual(@as(usize, 0), editor.items.items.len);
        return err;
    };
    const id = editor.items.items[0].id;
    try editor.apply(.{ .submit = id });
    const ticket = editor.find(id).?.save.saving;
    editor.apply(.{ .rename = .{ .id = id, .title = "Much longer" } }) catch |err| {
        try expectEqualStrings("Short", editor.find(id).?.title);
        try expectEqual(ticket, editor.find(id).?.save.saving);
        return err;
    };
    editor.apply(.{ .set_owner = .{ .id = id, .owner = "Lin" } }) catch |err| {
        try expectEqualStrings("Ada", editor.find(id).?.owner.?);
        return err;
    };
    try editor.apply(.{ .set_query = "one" });
    editor.apply(.{ .set_query = "two" }) catch |err| {
        try expectEqualStrings("one", editor.context.query);
        return err;
    };

    try editor.apply(.{ .select = id });
    try editor.apply(.{ .delete = id });
    while (editor.items.items.len < editor.items.capacity) {
        try editor.apply(.{ .insert = .{ .title = "" } });
    }
    editor.apply(.undo_delete) catch |err| {
        try expect(editor.find(id) == null);
        try expectEqual(@as(?u64, null), editor.context.selected);
        return err;
    };
    try expectEqualStrings("Much longer", editor.find(id).?.title);
    try expectEqual(@as(?u64, id), editor.context.selected);
}

test "allocation failures leave edits atomic and release owned text" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, allocationScenario, .{});
}
