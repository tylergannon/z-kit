//! What a key asks of the whole window, whatever it is pressed on. No GTK.
//!
//! The document hears a key before GTK does, from where the keyboard is and
//! then outwards. So what the parts have taken is left alone here, and so is
//! what a text box, a menu or another window does with the key itself.
const std = @import("std");
const native = @import("z_kit").native;

pub const Shortcut = enum { search, preferences, undo, quit, map_menu, escape };

pub fn of(doc: *const native.Document, event: native.Event) !?Shortcut {
    if (event.default_prevented.*) return null;
    var in_menu = false;
    var at: ?native.Node = event.target;
    while (at) |node| : (at = try doc.getParent(node)) {
        if (node == event.currentTarget) break;
        switch (try doc.getElement(node)) {
            // Preferences has keys of its own.
            .window => return null,
            .popover => in_menu = true,
            else => {},
        }
    }
    const on = try doc.getElement(event.target);
    const typing = switch (on) {
        .field, .search, .number => true,
        else => false,
    };
    const pressed = event.data.keydown;
    const ctrl = pressed.modifiers.ctrl;
    return switch (pressed.key) {
        .character => if (ctrl) switch (pressed.character) {
            'f' => .search,
            ',' => .preferences,
            'z' => if (typing) null else .undo,
            'q' => .quit,
            else => null,
        } else if (pressed.character == '/' and !typing) .search else null,
        // Words have a menu of their own, and a map opens the one for itself.
        .menu => if (typing or on == .label or on == .surface) null else .map_menu,
        .f10 => if (!pressed.modifiers.shift or typing or on == .label or on == .surface) null else .map_menu,
        // An open menu closes on it.
        .escape => if (in_menu) null else .escape,
        else => null,
    };
}

test "a shortcut is the window's only when nothing nearer the keyboard has a use for the key" {
    const t = std.testing;
    var doc = native.Document.init(t.allocator);
    defer doc.deinit();
    const Heard = struct {
        last: ?Shortcut = null,

        fn hear(raw: ?*anyopaque, d: *native.Document, event: native.Event) !void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            self.last = try of(d, event);
        }
        fn take(_: ?*anyopaque, _: *native.Document, event: native.Event) !void {
            event.preventDefault();
        }
        fn press(self: *@This(), d: *native.Document, on: native.Node, key: native.sdk.Key, character: u21, mods: native.sdk.Modifiers) !?Shortcut {
            self.last = null;
            try d.dispatch(try d.inputFor(on, .{ .keydown = .{ .key = key, .character = character, .modifiers = mods } }));
            return self.last;
        }
    };
    var heard: Heard = .{};
    const window = try doc.createElement(.window);
    const body = try doc.createElement(.column);
    try doc.insert(window, body, null);
    const kinds = [_]native.Element{ .button, .field, .surface, .popover, .window };
    var nodes: [kinds.len]native.Node = undefined;
    for (kinds, &nodes) |kind, *node| {
        node.* = try doc.createElement(kind);
        try doc.insert(body, node.*, null);
    }
    const button, const field, const surface, const popover, const dialog = nodes;
    const item = try doc.createElement(.button);
    try doc.insert(popover, item, null);
    const setting = try doc.createElement(.button);
    try doc.insert(dialog, setting, null);
    try doc.mount(window);
    _ = try doc.addEventListener(window, .keydown, Heard.hear, &heard, null);
    try doc.commit();

    const ctrl: native.sdk.Modifiers = .{ .ctrl = true };
    try t.expectEqual(.search, try heard.press(&doc, button, .character, '/', .{}));
    try t.expectEqual(null, try heard.press(&doc, field, .character, '/', .{}));
    try t.expectEqual(.search, try heard.press(&doc, field, .character, 'f', ctrl));
    try t.expectEqual(null, try heard.press(&doc, button, .character, 'f', .{}));
    try t.expectEqual(.preferences, try heard.press(&doc, field, .character, ',', ctrl));
    try t.expectEqual(.undo, try heard.press(&doc, button, .character, 'z', ctrl));
    try t.expectEqual(null, try heard.press(&doc, field, .character, 'z', ctrl));
    try t.expectEqual(.quit, try heard.press(&doc, field, .character, 'q', ctrl));
    try t.expectEqual(.map_menu, try heard.press(&doc, button, .menu, 0, .{}));
    try t.expectEqual(.map_menu, try heard.press(&doc, button, .f10, 0, .{ .shift = true }));
    try t.expectEqual(null, try heard.press(&doc, button, .f10, 0, .{}));
    try t.expectEqual(null, try heard.press(&doc, field, .menu, 0, .{}));
    try t.expectEqual(null, try heard.press(&doc, surface, .menu, 0, .{}));
    try t.expectEqual(.escape, try heard.press(&doc, field, .escape, 0, .{}));
    try t.expectEqual(null, try heard.press(&doc, item, .escape, 0, .{}));
    try t.expectEqual(.search, try heard.press(&doc, item, .character, 'f', ctrl));
    try t.expectEqual(null, try heard.press(&doc, setting, .character, 'f', ctrl));
    try t.expectEqual(null, try heard.press(&doc, setting, .escape, 0, .{}));
    _ = try doc.addEventListener(field, .keydown, Heard.take, null, null);
    try t.expectEqual(null, try heard.press(&doc, field, .escape, 0, .{}));
}
