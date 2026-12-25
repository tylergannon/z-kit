//! Checks owner scope lifetime across cleanup, pause or disposal.
const std = @import("std");
const g = @import("../root.zig");
const t = std.testing;
const Counter = @import("../testing/counter.zig").Counter;

test "borrow exclusion, guards pin disposed data, slot reuse rejects stale copies" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const s = try g.RwSignal(i32).new(owner, 42);
    var write = try s.write();
    try t.expectError(error.Borrowed, s.read());
    try t.expectError(error.Borrowed, s.notify());
    write.value.* = 17;
    write.deinit();
    var read = try s.readUntracked();
    defer read.deinit();
    try t.expectError(error.Borrowed, s.set(3));
    s.deinit();
    const another = try g.RwSignal(i32).new(owner, 8);
    try t.expectEqual(17, read.value.*);
    try t.expectError(error.Disposed, s.get());
    try t.expectEqual(8, try another.getUntracked());
    try t.expectEqual(0, rt.stats.unobserved_reads);
    _ = try another.get();
    try t.expectEqual(1, rt.stats.unobserved_reads);
}

test "child cleanup before parent callback before nodes, reentrant allocation" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    const child = try owner.child();
    const C = struct {
        owner: g.Owner,
        value: g.ArenaItem(i32),
        step: usize = 0,
        fn first(self: *@This()) void {
            std.debug.assert(self.step == 0);
            self.step += 1;
        }
        fn second(self: *@This()) void {
            std.debug.assert(self.step == 1 and self.value.get().?.* == 7);
            self.owner.deinit();
            const other = g.Owner.new(self.owner.rt) catch @panic("allocation failed");
            defer other.deinit();
            for (0..100) |i| _ = g.ArenaItem(usize).new(other, i) catch @panic("allocation failed");
            self.step += 1;
        }
    };
    var c = C{ .owner = owner, .value = try g.ArenaItem(i32).new(owner, 7) };
    try owner.onCleanup(&c, C.second);
    try child.onCleanup(&c, C.first);
    owner.cleanup();
    try t.expectEqual(2, c.step);
    try t.expect(c.value.get() == null);
    try t.expect(owner.isDisposed());
}

test "closing while queued never dispatches the invalidated callback" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    const s = try g.RwSignal(i32).new(root, 5);
    var c = Counter{ .signal = s.split()[0] };
    for (0..200) |_| {
        const child = try root.child();
        _ = try g.RenderEffect.new(child, &c, Counter.render);
        try s.set(6);
        child.deinit();
        try rt.executor.runUntilIdle();
        try t.expectEqual(0, rt.stats.effects);
        try t.expectEqual(1, rt.stats.nodes);
    }
    try t.expectEqual(200, c.runs);
}

test "context shadows by type, soft cleanup preserves it, pause consumes wakes without replay" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const child = try owner.child();
    try owner.provideContext(@as(u32, 8));
    try owner.provideContext(@as(i32, 3));
    try t.expectEqual(8, child.useContext(u32).?);
    try child.provideContext(@as(u32, 4));
    try child.provideContext(@as(u32, 5));
    child.cleanup();
    try t.expectEqual(5, child.useContext(u32).?);
    try t.expectEqual(3, child.useContext(i32).?);
    try t.expectEqual(8, owner.useContext(u32).?);
    try t.expect(child.useContext(u64) == null);
    const s = try g.RwSignal(i32).new(owner, 1);
    var c = Counter{ .signal = s.split()[0] };
    _ = try g.RenderEffect.new(child, &c, Counter.render);
    owner.pause();
    try t.expect((try child.child()).paused());
    try s.set(9);
    try rt.executor.runUntilIdle();
    owner.unpause();
    try rt.executor.runUntilIdle();
    try t.expectEqual(1, c.runs);
    try s.set(10);
    try rt.executor.runUntilIdle();
    try t.expectEqual(2, c.runs);
    try t.expectEqual(10, c.value);
}

test "nonreactive stored values and fallible visitor flattening" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const owner = try g.Owner.new(&rt);
    defer owner.deinit();
    const C = struct {
        fn read(_: void, x: *const i32) !i32 {
            if (x.* < 0) return error.Negative;
            return x.*;
        }
        fn increment(_: void, x: *i32) void {
            x.* += 1;
        }
    };
    const v = try g.StoredValue(i32).new(owner, 1);
    try v.updateValue({}, C.increment);
    try t.expectEqual(2, try v.withValue({}, C.read));
    const shared = try g.ArcStoredValue(i32).new(&rt, 3);
    defer shared.deinit();
    const copy = shared.clone();
    defer copy.deinit();
    try copy.setValue(5);
    try t.expectEqual(5, try shared.getValue());
    const s = try g.RwSignal(i32).new(owner, -2);
    try t.expectError(error.Negative, s.with({}, C.read));
    try s.update({}, C.increment);
    try t.expectEqual(-1, try s.getUntracked());
    owner.cleanup();
    try t.expectError(error.Disposed, v.getValue());
}

test "paused first turn delays subscription until resume, with no replay for existing watches" {
    var rt = g.Runtime.init(t.allocator);
    defer rt.deinit();
    const root = try g.Owner.new(&rt);
    defer root.deinit();
    const C = struct {
        signal: g.RwSignal(i32),
        calls: usize = 0,
        value: i32 = 0,

        fn dependency(c: *@This()) !i32 {
            return c.signal.get();
        }
        fn save(c: *@This(), value: i32, _: ?i32) void {
            c.calls += 1;
            c.value = value;
        }
    };
    var c = C{ .signal = try g.RwSignal(i32).new(root, 1) };
    const child = try root.child();
    _ = try g.watch(child, &c, C.dependency, C.save, true);
    root.pause();
    try rt.executor.runUntilIdle();
    try t.expect(!rt.executor.hasWork());
    try t.expectEqual(0, c.calls);
    root.unpause();
    try c.signal.set(2);
    try rt.executor.runUntilIdle();
    try t.expectEqual(1, c.calls);
    try t.expectEqual(2, c.value);
    root.pause();
    try c.signal.set(3);
    try rt.executor.runUntilIdle();
    root.unpause();
    try t.expect(!rt.executor.hasWork());
    try c.signal.set(4);
    try rt.executor.runUntilIdle();
    try t.expectEqual(2, c.calls);
    try t.expectEqual(4, c.value);
    root.pause();
    _ = try g.watch(child, &c, C.dependency, C.save, true);
    try rt.executor.runUntilIdle();
    child.deinit();
    root.unpause();
    try rt.executor.runUntilIdle();
    try t.expectEqual(0, rt.stats.tasks);
    try t.expectEqual(2, c.calls);
}
