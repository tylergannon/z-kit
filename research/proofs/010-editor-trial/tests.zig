const std = @import("std");
const t = std.testing;
const d = @import("domain");
const engine = @import("engine.zig");

test "baseline in-place rename, caret identity and branch pruning" {
    inline for (.{ .plain, .whole, .dynamic }) |mode| {
        const Views = if (mode == .dynamic) @import("baseline") else @import("base");
        const Host = engine.Engine(d, Views, mode);
        var host = Host.init(t.allocator);
        defer host.deinit();
        var editor = d.Editor.init(t.allocator);
        defer editor.deinit();
        try editor.apply(.{ .insert = .{ .title = "one" } });
        try host.sync(editor.items.items, &editor.context);
        try t.expectEqual(4, host.stats.calls());
        const before = host.node(1, "title").?;
        before.caret = 2;
        const pointer = editor.items.items[0].title.ptr;
        try editor.apply(.{ .rename = .{ .id = 1, .title = "two" } });
        try t.expect(pointer == editor.items.items[0].title.ptr);
        try t.expectEqualStrings("one", host.text(1, "title").?);
        try host.sync(editor.items.items, &editor.context);
        try t.expectEqualStrings("two", host.text(1, "title").?);
        try t.expectEqual(before, host.node(1, "title").?);
        try t.expectEqual(2, before.caret);
        try t.expectEqual(if (mode == .dynamic) 1 else 4, host.stats.calls());
        try editor.apply(.{ .set_done = .{ .id = 1, .done = true } });
        try host.sync(editor.items.items, &editor.context);
        try t.expectEqual(if (mode == .dynamic) 2 else 4, host.stats.calls());
        try editor.apply(.{ .set_urgent = .{ .id = 1, .urgent = true } });
        try host.sync(editor.items.items, &editor.context);
        try t.expectEqual(if (mode == .dynamic) 0 else 4, host.stats.calls());
        try t.expect(host.text(1, "attention") == null);
        try editor.apply(.{ .set_done = .{ .id = 1, .done = false } });
        try host.sync(editor.items.items, &editor.context);
        try t.expectEqualStrings("Urgent", host.text(1, "attention").?);
    }
}

test "one addition, selection and conditional mount without a sampler or host change" {
    inline for (.{ .plain, .whole, .dynamic }) |mode| {
        const Host = engine.Engine(d, if (mode == .dynamic) @import("compiled") else @import("plain"), mode);
        var host = Host.init(t.allocator);
        defer host.deinit();
        var ed = d.Editor.init(t.allocator);
        defer ed.deinit();
        try ed.apply(.{ .insert = .{ .title = "A" } });
        try ed.apply(.{ .insert = .{ .title = "B" } });
        try ed.apply(.{ .select = 1 });
        try host.sync(ed.items.items, &ed.context);
        try t.expectEqual(10, host.stats.calls());
        try t.expect(host.text(1, "review") == null);
        try ed.apply(.{ .set_inspector_open = true });
        try host.sync(ed.items.items, &ed.context);
        try t.expectEqualStrings("Claim", host.text(1, "review").?);
        try t.expectEqual(1, host.stats.mounted);
        if (mode == .dynamic) try t.expectEqual(2, host.stats.calls());
        const held = host.capture(1, "review").?;
        try ed.apply(.{ .select = 2 });
        try host.sync(ed.items.items, &ed.context);
        try t.expectEqualStrings("Claim", host.text(2, "review").?);
        try t.expect(!host.live(held));
        try t.expectEqual(1, host.stats.removed);
        try t.expectEqual(1, host.stats.mounted);
        try ed.apply(.{ .set_urgent = .{ .id = 1, .urgent = true } });
        try host.sync(ed.items.items, &ed.context);
        if (mode == .dynamic) try t.expectEqual(1, host.stats.calls());
        try ed.apply(.{ .set_owner = .{ .id = 2, .owner = "" } });
        try host.sync(ed.items.items, &ed.context);
        try t.expectEqualStrings("", host.text(2, "review").?);
    }
}

const Harness = @import("harness.zig").Harness;

test "literal expectation trace across both forms of selection and writer hints" {
    inline for (.{ .plain, .whole, .dynamic }) |mode| {
        inline for (.{ false, true }) |accel| {
            var h = Harness(mode, accel).init(t.allocator);
            defer h.deinit();
            try @import("oracle.zig").run(t.allocator, &h);
            if (accel) try t.expect(h.hits > 0);
        }
    }
}

test {
    _ = @import("stress.zig");
}
