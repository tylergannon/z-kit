//! Proves independent viewport movement while the editor holds a cell.
const std = @import("std");
const Viewport = @import("viewport.zig").Viewport;
const Editor = @import("editor.zig").Editor;
const t = @import("../types.zig");

test "free scrolling does not retarget an active edit" {
    var viewport: Viewport = .{};
    var editor: Editor = .{};
    const address: t.Address = .{ .sheet = .first, .cell = viewport.origin };
    try editor.begin(address);
    try viewport.scrollTo(999_999, 16_383);
    try std.testing.expectError(error.OutOfBounds, viewport.scrollTo(1_000_000, 0));
    try std.testing.expectEqual(999_999, viewport.origin.row);
    try std.testing.expectEqual(address, editor.editing.?);
    editor.cancel();
    try std.testing.expect(editor.editing == null);
}
