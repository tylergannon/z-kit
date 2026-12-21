//! Synchronous custom-renderer subset of Svelte 5.62.0.
//! Port of dom/template.js and dom/blocks/each.js. See SVELTE-LICENSE.md.
const std = @import("std");
const ui = @import("ui");
const sig = @import("signals.zig");
const Renderer = ui.Renderer;

pub const Tree = struct {
    tag: ?[]const u8 = null,
    text: []const u8 = "",
    children: []const Tree = &.{},
};

pub fn fromTree(r: *Renderer, tree: Tree) !ui.Id {
    const tag = tree.tag orelse return r.createText(tree.text);
    const node = try r.createElement(tag);
    for (tree.children) |child| try r.insert(node, try fromTree(r, child), null);
    return node;
}

pub fn setValue(r: *Renderer, field: ui.Id, value: []const u8) !void {
    if (r.getAttribute(field, "value")) |old| {
        if (std.mem.eql(u8, old.string, value)) return;
    }
    try r.setAttribute(field, "value", .{ .string = value });
}

pub const Move = struct { key: u32, before: ?u32 };

/// One controlled, keyed each block. Its branch list contains only row
/// effects. Each row owns exactly one root and one template effect.
pub fn Each(comptime View: type) type {
    return struct {
        const Self = @This();
        pub const Branch = struct {
            key: u32,
            item: sig.Id,
            prev: ?*Branch = null,
            next: ?*Branch = null,
            offscreen: bool,
            seen: bool = false,
            effect: sig.Effect = .{},
            view: View,

            fn templateEffect(b: *Branch, store: *sig.SignalStore) !void {
                if (!b.effect.dirty) return;
                b.effect.begin(store);
                try b.view.effect(&b.effect);
            }
        };

        r: *Renderer,
        store: *sig.SignalStore,
        collection: sig.Id,
        column: ui.Id,
        anchor: ui.Id,
        block: sig.Effect = .{},
        items: std.AutoHashMapUnmanaged(u32, *Branch) = .empty,
        first: ?*Branch = null,
        last: ?*Branch = null,
        trace: ?*std.ArrayList(Move) = null,

        pub fn init(r: *Renderer, store: *sig.SignalStore, collection: sig.Id, column: ui.Id) !Self {
            const anchor = try r.createComment("");
            try r.insert(column, anchor, null);
            return .{ .r = r, .store = store, .collection = collection, .column = column, .anchor = anchor };
        }

        // Also used on a terminal error. The renderer owns any unfinished
        // node allocations and the host tears down its native objects.
        pub fn deinit(self: *Self) void {
            self.block.disconnect(self.store);
            var iter = self.items.valueIterator();
            while (iter.next()) |b| self.freeBranch(b.*);
            self.items.deinit(self.store.a);
        }

        /// Retire the component without ending the host session. A caller
        /// can mount the same model again. deinit also works after unmount.
        pub fn unmount(self: *Self) !void {
            try self.r.destroyTree(self.column);
            self.block.disconnect(self.store);
            var iter = self.items.valueIterator();
            while (iter.next()) |b| self.freeBranch(b.*);
            self.items.clearRetainingCapacity();
            self.first = null;
            self.last = null;
            try self.r.commit();
        }

        fn freeBranch(self: *Self, b: *Branch) void {
            b.view.disconnect();
            b.effect.disconnect(self.store);
            self.store.release(b.item);
            self.store.a.destroy(b);
        }

        fn link(self: *Self, prev: ?*Branch, next: ?*Branch) void {
            if (prev) |p| p.next = next else self.first = next;
            if (next) |n| n.prev = prev else self.last = prev;
        }

        fn createItem(self: *Self, task: sig.Task, initial: bool) !void {
            const a = self.store.a;
            const b = try a.create(Branch);
            errdefer a.destroy(b);
            const item = try self.store.source(.{ .item = task });
            errdefer self.store.release(item);
            b.* = .{ .key = task.id, .item = item, .offscreen = !initial, .view = undefined };
            try b.view.mount(self.r, self.store, item);
            errdefer b.view.disconnect();
            errdefer b.effect.disconnect(self.store);
            try b.templateEffect(self.store);
            if (initial) try self.r.insert(self.column, b.view.root, self.anchor);
            try self.items.putNoClobber(a, task.id, b);
            self.link(self.last, b);
            self.last = b;
        }

        fn destroy(self: *Self, b: *Branch) !void {
            try self.r.destroyTree(b.view.root);
            self.link(b.prev, b.next);
            const removed = self.items.remove(b.key);
            std.debug.assert(removed);
            self.freeBranch(b);
        }

        fn move(self: *Self, b: *Branch, next: ?*Branch) !void {
            const dest = if (next != null and !next.?.offscreen) next else null;
            if (self.trace) |log| try log.append(self.store.a, .{
                .key = b.key,
                .before = if (dest) |d| d.key else null,
            });
            try self.r.insert(self.column, b.view.root, if (dest) |d| d.view.root else self.anchor);
        }

        // Svelte's reconcile. The matched and stashed runs are contiguous
        // in the linked list, so only their lengths and starts are needed.
        fn reconcile(self: *Self, tasks: []const sig.Task) !void {
            var current = self.first;
            var prev: ?*Branch = null;
            var matched: usize = 0;
            var stashed: usize = 0;
            var start: ?*Branch = null;
            var i: usize = 0;
            while (i < tasks.len) {
                const b = self.items.get(tasks[i].id).?;
                if (b.offscreen) {
                    b.offscreen = false;
                    if (b == current) {
                        try self.move(b, null);
                    } else {
                        const next = if (prev) |p| p.next else current;
                        self.link(b.prev, b.next);
                        self.link(prev, b);
                        self.link(b, next);
                        try self.move(b, next);
                        prev = b;
                        matched = 0;
                        stashed = 0;
                        current = b.next;
                        i += 1;
                        continue;
                    }
                }
                if (b != current) {
                    if (b.seen) {
                        if (matched < stashed) {
                            const skipped = start.?;
                            const before = skipped.prev;
                            var first_match = skipped;
                            for (0..stashed) |_| {
                                first_match.seen = false;
                                first_match = first_match.next.?;
                            }
                            var m = first_match;
                            for (0..matched) |j| {
                                try self.move(m, skipped);
                                if (j + 1 < matched) m = m.next.?;
                            }
                            self.link(first_match.prev, m.next);
                            self.link(before, first_match);
                            self.link(m, skipped);
                            current = skipped;
                            prev = m;
                            matched = 0;
                            stashed = 0;
                            continue; // retry this key
                        }
                        b.seen = false;
                        try self.move(b, current);
                        self.link(b.prev, b.next);
                        self.link(b, if (prev) |p| p.next else self.first);
                        self.link(prev, b);
                        prev = b;
                        i += 1;
                        continue;
                    }
                    matched = 0;
                    stashed = 0;
                    start = current;
                    while (current != b) {
                        current.?.seen = true;
                        stashed += 1;
                        current = current.?.next;
                    }
                }
                matched += 1;
                prev = b;
                current = b.next;
                i += 1;
            }
            // In this synchronous subset there are no outro groups or
            // pending batches retaining the remaining skipped branches.
            var cursor = self.first;
            while (cursor) |b| {
                cursor = b.next;
                if (b == current or b.seen) {
                    if (b == current) current = b.next;
                    try self.destroy(b);
                }
            }
        }

        pub fn flush(self: *Self) !void {
            if (self.block.dirty) {
                const initial = self.block.runs == 0;
                self.block.begin(self.store);
                const tasks = self.store.get(self.collection, &self.block).tasks;
                var keys: std.AutoHashMapUnmanaged(u32, void) = .empty;
                defer keys.deinit(self.store.a);
                for (tasks) |task| {
                    if ((try keys.getOrPut(self.store.a, task.id)).found_existing) return error.DuplicateKey;
                }
                for (tasks) |task| {
                    if (self.items.get(task.id)) |b| {
                        self.store.setItem(b.item, task);
                    } else try self.createItem(task, initial);
                }
                if (!initial) try self.reconcile(tasks);
            }
            var cursor = self.first;
            while (cursor) |b| : (cursor = b.next) try b.templateEffect(self.store);
            try self.r.commit();
        }
    };
}
