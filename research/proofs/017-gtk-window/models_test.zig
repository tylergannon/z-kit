//! GTK's list models and selection, with no window and no display. Each test
//! pins down something observed on GTK 4.24.2, and fails if GTK behaves
//! otherwise.
const std = @import("std");
const c = @import("gtk");
const expectEqual = std.testing.expectEqual;

const none: c.guint = c.GTK_INVALID_LIST_POSITION;

/// A store holding "A", "B", "C" with "B" selected.
const Fixture = struct {
    store: *c.GListStore,
    selection: *c.GtkSingleSelection,
    letters: [3]*c.GtkStringObject,
    selection_changed: u32 = 0,
    items_changed: u32 = 0,

    fn init(f: *Fixture, autoselect: bool) void {
        const store = c.g_list_store_new(c.gtk_string_object_get_type()).?;
        f.* = .{ .store = store, .selection = undefined, .letters = undefined };
        for (&f.letters, [_][*:0]const u8{ "A", "B", "C" }) |*letter, text| {
            letter.* = c.gtk_string_object_new(text).?;
            c.g_list_store_append(store, letter.*);
        }
        // The selection takes over the reference to the store.
        f.selection = c.gtk_single_selection_new(@ptrCast(store)).?;
        c.gtk_single_selection_set_autoselect(f.selection, @intFromBool(autoselect));
        c.gtk_single_selection_set_selected(f.selection, 1);
        _ = c.g_signal_connect_data(f.selection, "selection-changed", @ptrCast(&onSelectionChanged), f, null, 0);
        _ = c.g_signal_connect_data(f.selection, "items-changed", @ptrCast(&onItemsChanged), f, null, 0);
    }

    fn deinit(f: *Fixture) void {
        c.g_object_unref(f.selection);
        for (f.letters) |letter| c.g_object_unref(letter);
    }

    fn onSelectionChanged(_: c.gpointer, _: c.guint, _: c.guint, f: *Fixture) callconv(.c) void {
        f.selection_changed += 1;
    }

    fn onItemsChanged(_: c.gpointer, _: c.guint, _: c.guint, _: c.guint, f: *Fixture) callconv(.c) void {
        f.items_changed += 1;
    }

    /// The letter GTK has selected, or '-' for nothing.
    fn selected(f: *Fixture) u8 {
        const object = c.gtk_single_selection_get_selected_item(f.selection) orelse return '-';
        return c.gtk_string_object_get_string(@ptrCast(object))[0];
    }

    fn order(f: *Fixture) [3]u8 {
        var out: [3]u8 = undefined;
        for (&out, 0..) |*letter, i| {
            const object = c.g_list_model_get_item(@ptrCast(f.selection), @intCast(i));
            defer c.g_object_unref(object);
            letter.* = c.gtk_string_object_get_string(@ptrCast(object))[0];
        }
        return out;
    }
};

test "a move as one splice keeps the same item selected, and says nothing about the selection" {
    var f: Fixture = undefined;
    f.init(true);
    defer f.deinit();
    var moved = [_]c.gpointer{ f.letters[2], f.letters[1] };
    c.g_list_store_splice(f.store, 1, 2, &moved, 2);
    try expectEqual([3]u8{ 'A', 'C', 'B' }, f.order());
    try expectEqual(@as(u8, 'B'), f.selected());
    try expectEqual(@as(c.guint, 2), c.gtk_single_selection_get_selected(f.selection));
    try expectEqual(@as(u32, 0), f.selection_changed);
    try expectEqual(@as(u32, 1), f.items_changed);
}

test "the same move as a remove then an insert selects a different item" {
    var f: Fixture = undefined;
    f.init(true);
    defer f.deinit();
    c.g_list_store_remove(f.store, 1);
    // Half way: the list is A, C and GTK has picked a new selection itself.
    try expectEqual(@as(u8, 'C'), f.selected());
    c.g_list_store_insert(f.store, 2, f.letters[1]);
    try expectEqual([3]u8{ 'A', 'C', 'B' }, f.order());
    try expectEqual(@as(u8, 'C'), f.selected());
    // GTK never emitted "selection-changed" for the change it made.
    try expectEqual(@as(u32, 0), f.selection_changed);
    try expectEqual(@as(u32, 2), f.items_changed);
}

test "with automatic selection off, the remove leaves nothing selected" {
    var f: Fixture = undefined;
    f.init(false);
    defer f.deinit();
    c.g_list_store_remove(f.store, 1);
    c.g_list_store_insert(f.store, 2, f.letters[1]);
    try expectEqual(@as(u8, '-'), f.selected());
    try expectEqual(none, c.gtk_single_selection_get_selected(f.selection));
    try expectEqual(@as(u32, 0), f.selection_changed);
}

test "one splice with new objects for the same data loses the selection too" {
    var f: Fixture = undefined;
    f.init(true);
    defer f.deinit();
    const fresh_c = c.gtk_string_object_new("C").?;
    const fresh_b = c.gtk_string_object_new("B").?;
    defer c.g_object_unref(fresh_c);
    defer c.g_object_unref(fresh_b);
    var moved = [_]c.gpointer{ fresh_c, fresh_b };
    c.g_list_store_splice(f.store, 1, 2, &moved, 2);
    // GTK follows the object, not what it holds. "B" is in the list again
    // but it is a different object, so the selection lands elsewhere.
    try expectEqual([3]u8{ 'A', 'C', 'B' }, f.order());
    try expectEqual(@as(u8, 'C'), f.selected());
}

test "replacing the whole list in one splice keeps the item when its object is reused" {
    var f: Fixture = undefined;
    f.init(true);
    defer f.deinit();
    var reversed = [_]c.gpointer{ f.letters[2], f.letters[1], f.letters[0] };
    c.g_list_store_splice(f.store, 0, 3, &reversed, 3);
    try expectEqual([3]u8{ 'C', 'B', 'A' }, f.order());
    try expectEqual(@as(u8, 'B'), f.selected());
}

test "removing an object from the store drops the store's reference to it" {
    const store = c.g_list_store_new(c.gtk_string_object_get_type()).?;
    defer c.g_object_unref(store);
    const letter = c.gtk_string_object_new("A").?;
    defer c.g_object_unref(letter);
    c.g_list_store_append(store, letter);
    const object: *c.GObject = @ptrCast(@alignCast(letter));
    try expectEqual(@as(c.guint, 2), object.ref_count);
    c.g_list_store_remove(store, 0);
    // A program holding no reference of its own would now have a dead pointer
    // to put back in with the insert.
    try expectEqual(@as(c.guint, 1), object.ref_count);
}
