//! Exercises generated mount lifetimes across graph and Document operations.
const std = @import("std");
const z = @import("zui_rt");
const g = @import("reactive_graph");
const stores = @import("reactive_stores");
const ui = @import("z_kit").native;
const a = std.testing.allocator;
const assert = std.testing.expect;
const eq = std.testing.expectEqual;

const Fixture = struct {
    rt: g.Runtime,
    doc: z.Document,
    owner: g.Owner = undefined,
    root: z.Node = undefined,

    fn init(self: *Fixture, alloc: std.mem.Allocator) !void {
        self.* = .{ .rt = .init(alloc), .doc = .init(alloc) };
        errdefer {
            self.doc.deinit();
            self.rt.deinit();
        }
        self.doc.hooks = z.hooks(&self.rt);
        self.owner = try g.Owner.new(&self.rt);
        errdefer self.owner.deinit();
        self.root = try self.doc.createElement(.column);
        try self.doc.mount(self.root);
    }

    fn at(self: *Fixture) z.Mount {
        return .{ .owner = self.owner, .doc = &self.doc, .parent = self.root };
    }

    fn close(self: *Fixture) !void {
        self.owner.deinit();
        try self.rt.executor.runUntilIdle();
        try eq(@as(usize, 0), self.rt.stats.owners);
        try eq(@as(usize, 0), self.rt.stats.nodes);
        try eq(@as(usize, 0), self.rt.stats.effects);
        try eq(@as(usize, 0), self.rt.stats.tasks);
        try eq(@as(usize, 0), self.rt.stats.guards);
    }

    fn deinit(self: *Fixture) void {
        self.owner.deinit();
        self.doc.deinit();
        self.rt.deinit();
    }
};

const Switch = struct {
    condition: g.RwSignal(usize),
    incidental: g.RwSignal(usize),
    mounts: usize = 0,
    selects: usize = 0,
    owner: g.Owner = undefined,
    node: z.Node = undefined,

    fn select(self: *Switch) !?usize {
        self.selects += 1;
        const value = try self.condition.get();
        return if (value == 0) null else if (value < 3) 0 else 1;
    }

    fn render(self: *Switch, arm: usize, at: z.Mount) !void {
        try assert(g.Owner.current(at.owner.rt).?.key.generation == at.owner.key.generation);
        _ = try self.incidental.get();
        self.mounts += 1;
        self.owner = at.owner;
        self.node = try at.doc.createText(if (arm == 0) "one" else "two");
        try at.insert(self.node);
        try at.insert(try at.doc.createComment("another"));
    }
};

test "if preserves the active arm and does not track incidental reads" {
    var f: Fixture = undefined;
    try f.init(a);
    defer f.deinit();
    var capture: Switch = .{
        .condition = try g.RwSignal(usize).new(f.owner, 1),
        .incidental = try g.RwSignal(usize).new(f.owner, 0),
    };
    try z.IfBlock.mount(f.at(), &capture, Switch.select, Switch.render);
    const first = capture.node;
    const first_owner = capture.owner;
    try capture.incidental.set(1);
    try f.rt.executor.runUntilIdle();
    try eq(@as(usize, 1), capture.selects);
    try capture.condition.set(2);
    try f.rt.executor.runUntilIdle();
    try eq(@as(usize, 1), capture.mounts);
    try eq(first, capture.node);
    try assert(first_owner.isActive());
    try capture.condition.set(3);
    try f.rt.executor.runUntilIdle();
    try assert(!first_owner.isActive());
    try std.testing.expectError(error.StaleNode, f.doc.getNodeType(first));
    try std.testing.expectEqualStrings("two", try f.doc.getText(capture.node));
    try capture.condition.set(0);
    try f.rt.executor.runUntilIdle();
    try eq(@as(usize, 2), f.doc.storage().live);
    try f.close();
    try eq(@as(usize, 1), f.doc.storage().live);
}

const Recorder = struct {
    nodes: [128]ui.sdk.Ref = undefined,
    count: usize = 0,
    values: usize = 0,
    batches: usize = 0,

    fn apply(raw: ?*anyopaque, _: u32, ops: [*]const ui.sdk.Op, count: usize) callconv(.c) c_int {
        const self: *Recorder = @ptrCast(@alignCast(raw.?));
        self.batches += 1;
        for (ops[0..count]) |op| switch (op.code) {
            .place => {
                self.nodes[self.count] = op.target;
                self.count += 1;
            },
            .attr => if (op.detail == @backingInt(ui.Attribute.value) or op.detail == @backingInt(ui.Attribute.checked)) {
                self.values += 1;
            },
            else => {},
        };
        return 0;
    }
};

const List = z.EachBlock(u32, u32);
const Rows = struct {
    ids: g.RwSignal([]const List.Entry),
    nodes: [5]z.Node = undefined,
    row: [5]List.Row = undefined,
    owners: [5]g.Owner = undefined,
    clicks: usize = 0,
    fallback: usize = 0,

    fn collect(self: *Rows, _: std.mem.Allocator) ![]const List.Entry {
        return self.ids.get();
    }

    fn click(self: *Rows, _: *z.Document, _: ui.Event) anyerror!void {
        self.clicks += 1;
    }

    fn render(self: *Rows, row: List.Row, at: z.Mount) anyerror!void {
        const index = row.key / 10;
        self.row[index] = row;
        self.owners[index] = at.owner;
        const node = try at.doc.createElement(.button);
        try at.insert(node);
        self.nodes[index] = node;
        try z.listen(at.owner, at.doc, node, .click, self, click);
        try at.insert(try at.doc.createComment(""));
    }

    fn empty(self: *Rows, at: z.Mount) anyerror!void {
        self.fallback += 1;
        try at.insert(try at.doc.createText("empty"));
    }
};

test "keyed each moves the Svelte tie winner and keeps listeners, generation and attachment" {
    var f: Fixture = undefined;
    try f.init(a);
    defer f.deinit();
    var recorder: Recorder = .{};
    try f.doc.bind(.{ .context = &recorder, .apply = Recorder.apply });
    const initial = &[_]List.Entry{ .{ .key = 10, .value = 1 }, .{ .key = 20, .value = 2 }, .{ .key = 30, .value = 3 } };
    var rows: Rows = .{ .ids = try g.RwSignal([]const List.Entry).new(f.owner, initial) };
    try List.mount(f.at(), &rows, Rows.collect, Rows.render, Rows.empty);
    try f.doc.commit();
    recorder.count = 0;
    const one = rows.nodes[1];
    const one_scope = rows.owners[1];
    const two = rows.nodes[2];
    const old_click = try f.doc.inputFor(one, .click);
    try rows.ids.set(&.{ .{ .key = 20, .value = 22 }, initial[0], initial[2] });
    try f.rt.executor.runUntilIdle();
    try f.doc.commit();
    try eq(@as(usize, 1), recorder.count);
    try assert(recorder.nodes[0].eql(one.nativeRef()));
    try eq(@as(usize, 0), try rows.row[2].index.getUntracked());
    try eq(@as(u32, 22), try rows.row[2].value.getUntracked());
    try f.doc.dispatch(old_click);
    try eq(@as(usize, 1), rows.clicks);
    recorder.count = 0;
    try rows.ids.set(initial);
    try f.rt.executor.runUntilIdle();
    try f.doc.commit();
    try eq(@as(usize, 1), recorder.count);
    try assert(recorder.nodes[0].eql(two.nativeRef()));
    try rows.ids.set(&.{ initial[0], initial[0] });
    try std.testing.expectError(error.DuplicateKey, f.rt.executor.runUntilIdle());
    try assert(one_scope.isActive());
    try rows.ids.set(&.{});
    try f.rt.executor.runUntilIdle();
    try assert(!one_scope.isActive());
    try eq(@as(usize, 1), rows.fallback);
    try rows.ids.set(initial);
    try f.rt.executor.runUntilIdle();
    try assert(rows.nodes[1] != one);
    try f.doc.dispatch(old_click);
    try eq(@as(usize, 1), rows.clicks);
    try f.close();
    try eq(@as(usize, 1), f.doc.storage().live);
}

test "keyed each owns text keys" {
    const Strings = z.EachBlock([]const u8, void);
    var f: Fixture = undefined;
    try f.init(a);
    defer f.deinit();
    var buf = [_]u8{'a'};
    const TextRows = struct {
        keys: g.RwSignal([]const u8),
        mounted: ?z.Node = null,

        fn collect(self: *@This(), scratch: std.mem.Allocator) ![]const Strings.Entry {
            const entries = try scratch.alloc(Strings.Entry, 1);
            entries[0] = .{ .key = try scratch.dupe(u8, try self.keys.get()), .value = {} };
            return entries;
        }

        fn render(self: *@This(), row: Strings.Row, at: z.Mount) !void {
            self.mounted = try at.doc.createText(row.key);
            try at.insert(self.mounted.?);
        }
    };
    var rows: TextRows = .{ .keys = try g.RwSignal([]const u8).new(f.owner, &buf) };
    try Strings.mount(f.at(), &rows, TextRows.collect, TextRows.render, null);
    const first = rows.mounted.?;
    buf[0] = 'b';
    try rows.keys.set(&buf);
    try f.rt.executor.runUntilIdle();
    try std.testing.expectError(error.StaleNode, f.doc.getNodeType(first));
    try std.testing.expectEqualStrings("b", try f.doc.getText(rows.mounted.?));
    try f.close();
}

test "scoped listener can end its own scope during dispatch" {
    var f: Fixture = undefined;
    try f.init(a);
    defer f.deinit();
    const node = try f.doc.createElement(.button);
    try f.at().insert(node);
    const child = try f.owner.child();
    const Counter = struct {
        owner: g.Owner,
        called: usize = 0,
        fn event(self: *@This(), _: *z.Document, _: ui.Event) anyerror!void {
            self.called += 1;
            self.owner.deinit();
        }
    };
    var counter: Counter = .{ .owner = child };
    try z.listen(child, &f.doc, node, .click, &counter, Counter.event);
    try z.listen(child, &f.doc, node, .click, &counter, Counter.event);
    const input = try f.doc.inputFor(node, .click);
    try f.doc.dispatch(input);
    try f.doc.dispatch(input);
    try eq(@as(usize, 1), counter.called);
    try f.close();
}

fn textIn(doc: *z.Document, node: z.Node, text: []const u8) !void {
    var input = try doc.inputFor(node, .{ .edit = text });
    input.source = @backingInt(ui.sdk.InputSource.native);
    try doc.dispatch(input);
}

const Owned = struct {
    allocator: std.mem.Allocator,
    bytes: []u8,

    pub fn fromSlice(allocator: std.mem.Allocator, text: []const u8) !Owned {
        return .{ .allocator = allocator, .bytes = try allocator.dupe(u8, text) };
    }
    pub fn slice(self: *const Owned) []const u8 {
        return self.bytes;
    }
    pub fn deinit(self: *Owned) void {
        self.allocator.free(self.bytes);
    }
};

test "bindings copy Vec and owned text, reject overflow, and avoid redundant model updates" {
    var f: Fixture = undefined;
    try f.init(a);
    defer f.deinit();
    const checkbox = try f.doc.createElement(.checkbox);
    try f.at().insert(checkbox);
    const check = try g.RwSignal(bool).new(f.owner, false);
    try z.bindChecked(f.owner, &f.doc, checkbox, check);
    try f.doc.dispatch(try f.doc.inputFor(checkbox, .{ .toggle = true }));
    try assert(try check.getUntracked());
    try check.set(false);
    try f.rt.executor.runUntilIdle();
    try eq(false, (try f.doc.getAttribute(checkbox, .checked)).?);

    const field = try f.doc.createElement(.field);
    try f.at().insert(field);
    const Vec = stores.Vec(u8, 3);
    const model = try stores.Store(Vec).new(f.owner, .{});
    try z.bindValue(f.owner, &f.doc, field, model);
    var text = [_]u8{ 'h', 'i' };
    try textIn(&f.doc, field, &text);
    text[0] = 'X';
    try std.testing.expectEqualStrings("hi", (try model.getUntracked()).slice());
    try textIn(&f.doc, field, "long");
    try std.testing.expectEqualStrings("hi", (try f.doc.getAttribute(field, .value)).?);

    const owned_field = try f.doc.createElement(.field);
    try f.at().insert(owned_field);
    const owned = try g.RwSignal(Owned).newWithDrop(f.owner, try Owned.fromSlice(a, "old"), Owned.deinit);
    try z.bindValue(f.owner, &f.doc, owned_field, owned);
    try textIn(&f.doc, owned_field, "new");
    try std.testing.expectEqualStrings("new", (try owned.getUntracked()).slice());
    try f.close();
}

fn callbackProbe(alloc: std.mem.Allocator) !void {
    var f: Fixture = undefined;
    try f.init(alloc);
    defer f.deinit();
    const author = try f.owner.child();
    const Context = struct {
        owner: g.Owner,
        count: *usize,

        fn add(self: @This(), value: z.Callback(usize).Payload) !void {
            self.owner.cleanup();
            self.count.* += value;
        }

        fn body(_: void, at: z.Mount) !void {
            try eq(at.owner, g.Owner.current(at.owner.rt).?);
            try at.insert(try at.doc.createText("received"));
        }
    };
    var count: usize = 0;
    const ctx = Context{ .owner = author, .count = &count };
    const callback = try z.Callback(usize).init(author, ctx, Context.add);
    const snippet = try z.Snippet.init(author, {}, Context.body);
    try snippet.render(f.at());
    try std.testing.expectEqualStrings("received", try f.doc.getText((try f.doc.getFirstChild(f.root)).?));
    try callback.call(7);
    try eq(7, count);
    try assert(author.isActive());
    const next = try z.Callback(usize).init(author, ctx, Context.add);
    try std.testing.expectError(error.Disposed, callback.call(3));
    try std.testing.expectError(error.Disposed, snippet.render(f.at()));
    author.deinit();
    try std.testing.expectError(error.Disposed, next.call(8));
    try std.testing.expectError(error.Disposed, z.Snippet.init(author, {}, Context.body));
    try eq(7, count);
    try f.close();
}

test "callback and snippet props expire on cleanup even after slot reuse" {
    try std.testing.checkAllAllocationFailures(a, callbackProbe, .{});
}

fn failureProbe(alloc: std.mem.Allocator) anyerror!void {
    var f: Fixture = undefined;
    try f.init(alloc);
    defer f.deinit();
    var state: Switch = .{
        .condition = try g.RwSignal(usize).new(f.owner, 1),
        .incidental = try g.RwSignal(usize).new(f.owner, 0),
    };
    try z.IfBlock.mount(f.at(), &state, Switch.select, Switch.render);
    const initial = &[_]List.Entry{ .{ .key = 10, .value = 1 }, .{ .key = 20, .value = 2 } };
    var rows: Rows = .{ .ids = try g.RwSignal([]const List.Entry).new(f.owner, initial) };
    try List.mount(f.at(), &rows, Rows.collect, Rows.render, Rows.empty);
    try f.doc.commit();
    try state.condition.set(3);
    try rows.ids.set(&.{ .{ .key = 20, .value = 20 }, .{ .key = 30, .value = 30 }, initial[0] });
    try f.rt.executor.runUntilIdle();
    try f.doc.commit();
    try f.close();
    if (f.doc.failure) |err| return err;
}

test "all allocation failure points release graph and Document allocations" {
    try std.testing.checkAllAllocationFailures(a, failureProbe, .{});
}

const Large = z.EachBlock(u8, void);
const Permutations = struct {
    entries: g.RwSignal([]const Large.Entry),
    nodes: [7]?z.Node = @splat(null),

    fn collect(self: *@This(), _: std.mem.Allocator) ![]const Large.Entry {
        return self.entries.get();
    }

    fn mount(self: *@This(), row: Large.Row, at: z.Mount) !void {
        const node = try at.doc.createText(&std.fmt.digits2(row.key));
        try at.insert(node);
        self.nodes[row.key] = node;
        try at.insert(try at.doc.createText("second"));
    }
};

test "500 keyed transitions preserve all surviving sibling ranges across inserts and removals" {
    var f: Fixture = undefined;
    try f.init(a);
    defer f.deinit();
    var state: Permutations = .{ .entries = try g.RwSignal([]const Large.Entry).new(f.owner, &.{}) };
    try Large.mount(f.at(), &state, Permutations.collect, Permutations.mount, null);
    var entries: [7]Large.Entry = undefined;
    var prev: [7]bool = @splat(false);
    var random = std.Random.DefaultPrng.init(6652);
    for (0..500) |_| {
        const len = random.random().intRangeAtMost(usize, 0, 7);
        var keys = [_]u8{ 0, 1, 2, 3, 4, 5, 6 };
        random.random().shuffle(u8, &keys);
        var live: [7]bool = @splat(false);
        const old = state.nodes;
        for (entries[0..len], keys[0..len]) |*entry, key| {
            entry.* = .{ .key = key, .value = {} };
            live[key] = true;
        }
        try state.entries.set(entries[0..len]);
        try f.rt.executor.runUntilIdle();
        var i: usize = 0;
        var cursor = try f.doc.getFirstChild(f.root);
        while (cursor) |node| : (cursor = try f.doc.getNextSibling(node)) {
            if (try f.doc.getNodeType(node) != .text) continue;
            const key = keys[i / 2];
            if (i % 2 == 0) {
                try eq(state.nodes[key].?, node);
                if (prev[key]) try eq(old[key].?, node);
            } else {
                try std.testing.expectEqualStrings("second", try f.doc.getText(node));
            }
            i += 1;
        }
        try eq(2 * len, i);
        for (prev, live, old) |was_live, is_live, node| {
            if (was_live and !is_live) try std.testing.expectError(error.StaleNode, f.doc.getNodeType(node.?));
        }
        prev = live;
        try f.doc.commit();
    }
    try f.close();
    try eq(@as(usize, 1), f.doc.storage().live);
}

test "a void cleanup that cannot reserve destroys through document shutdown and latches the error" {
    var alloc = std.testing.FailingAllocator.init(a, .{});
    var f: Fixture = undefined;
    try f.init(alloc.allocator());
    defer f.deinit();
    var state: Switch = .{
        .condition = try g.RwSignal(usize).new(f.owner, 1),
        .incidental = try g.RwSignal(usize).new(f.owner, 0),
    };
    try z.IfBlock.mount(f.at(), &state, Switch.select, Switch.render);
    try f.doc.commit();
    alloc.fail_index = alloc.alloc_index;
    try f.close();
    try eq(error.OutOfMemory, f.doc.failure.?);
    try std.testing.expectError(error.DocumentStopped, f.doc.commit());
}

test "duck-typed setter normalizes and identical native edits do not publish" {
    const Vec = stores.Vec(u8, 8);
    const Text = struct {
        signal: g.RwSignal(Vec),
        writes: usize = 0,

        pub fn read(self: *@This()) !g.ReadGuard(Vec) {
            return self.signal.read();
        }

        pub fn readUntracked(self: *@This()) !g.ReadGuard(Vec) {
            return self.signal.readUntracked();
        }

        pub fn setSlice(self: *@This(), bytes: []const u8) !void {
            self.writes += 1;
            var text: Vec = .{};
            for (bytes) |byte| try text.append(std.ascii.toLower(byte));
            try self.signal.set(text);
        }
    };
    var f: Fixture = undefined;
    try f.init(a);
    defer f.deinit();
    const field = try f.doc.createElement(.field);
    try f.at().insert(field);
    var recorder: Recorder = .{};
    try f.doc.bind(.{ .context = &recorder, .apply = Recorder.apply });
    var text: Text = .{ .signal = try g.RwSignal(Vec).new(f.owner, .{}) };
    try z.bindValue(f.owner, &f.doc, field, &text);
    try f.doc.commit();
    recorder = .{};
    try textIn(&f.doc, field, "ABC");
    try eq(1, recorder.batches);
    try eq(1, recorder.values);
    try assert(!f.rt.executor.hasWork());
    try std.testing.expectEqualStrings("abc", (try f.doc.getAttribute(field, .value)).?);
    try textIn(&f.doc, field, "abc");
    try eq(2, recorder.batches);
    try eq(1, recorder.values);
    try eq(@as(usize, 1), text.writes);
    try f.close();
}

test "nested ranges find their parent after the staging fragment is consumed" {
    const Outer = struct {
        inner: *Switch,
        visible: g.RwSignal(bool),

        fn select(self: *@This()) !?usize {
            return if (try self.visible.get()) 0 else null;
        }

        fn render(self: *@This(), _: usize, at: z.Mount) !void {
            try z.IfBlock.mount(at, self.inner, Switch.select, Switch.render);
        }
    };
    var f: Fixture = undefined;
    try f.init(a);
    defer f.deinit();
    var inner: Switch = .{
        .condition = try g.RwSignal(usize).new(f.owner, 1),
        .incidental = try g.RwSignal(usize).new(f.owner, 0),
    };
    var outer: Outer = .{ .inner = &inner, .visible = try g.RwSignal(bool).new(f.owner, true) };
    try z.IfBlock.mount(f.at(), &outer, Outer.select, Outer.render);
    try inner.condition.set(3);
    try f.rt.executor.runUntilIdle();
    try eq(f.root, (try f.doc.getParent(inner.node)).?);
    try std.testing.expectEqualStrings("two", try f.doc.getText(inner.node));
    try outer.visible.set(false);
    try f.rt.executor.runUntilIdle();
    try eq(@as(usize, 2), f.doc.storage().live);
    try f.close();
}

test "narrow setter errors restore native text before reporting and leave later input live" {
    const Vec = stores.Vec(u8, 8);
    const Model = struct {
        signal: g.RwSignal(Vec),
        pub fn read(self: @This()) !g.ReadGuard(Vec) {
            return self.signal.read();
        }
        pub fn readUntracked(self: @This()) !g.ReadGuard(Vec) {
            return self.signal.readUntracked();
        }
        pub fn setSlice(_: @This(), value: []const u8) error{ InvalidQuery, BindingRejected }!void {
            if (value.len == 0) return error.BindingRejected;
            return error.InvalidQuery;
        }
    };
    var f: Fixture = undefined;
    try f.init(a);
    defer f.deinit();
    const field = try f.doc.createElement(.field);
    try f.at().insert(field);
    var value: Vec = .{};
    try value.append('x');
    try z.bindValue(f.owner, &f.doc, field, Model{ .signal = try g.RwSignal(Vec).new(f.owner, value) });
    try f.doc.commit();
    const Capture = struct {
        cause: ?anyerror = null,
        fn report(raw: ?*anyopaque, err: anyerror) void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            self.cause = err;
        }
    };
    var capture: Capture = .{};
    f.doc.hooks = .{ .context = &capture, .report = Capture.report };
    try textIn(&f.doc, field, "no");
    try eq(error.InvalidQuery, capture.cause.?);
    try std.testing.expectEqualStrings("x", (try f.doc.getAttribute(field, .value)).?);
    capture.cause = null;
    try textIn(&f.doc, field, "");
    try assert(capture.cause == null);
    try std.testing.expectEqualStrings("x", (try f.doc.getAttribute(field, .value)).?);
    try f.close();
}

test "reporting hooks deliver subsequent input and still settle effects" {
    var f: Fixture = undefined;
    try f.init(a);
    defer f.deinit();
    const Action = struct {
        count: g.RwSignal(usize),
        rendered: usize = 0,
        var reported: ?anyerror = null;

        fn report(err: anyerror) void {
            reported = err;
        }

        fn click(self: *@This(), _: *z.Document, _: ui.Event) !void {
            const n = try self.count.getUntracked();
            try self.count.set(n + 1);
            if (n == 0) return error.Rejected;
        }

        fn show(self: *@This()) !void {
            self.rendered = try self.count.get();
        }
    };
    var action = Action{ .count = try .new(f.owner, 0) };
    f.doc.hooks = z.hooksWithReport(&f.rt, Action.report);
    const button = try f.doc.createElement(.button);
    try f.at().insert(button);
    try z.listen(f.owner, &f.doc, button, .click, &action, Action.click);
    _ = try g.RenderEffect.new(f.owner, &action, Action.show);
    const event = try f.doc.inputFor(button, .click);
    try f.doc.dispatch(event);
    try eq(error.Rejected, Action.reported.?);
    try eq(1, action.rendered);
    try f.doc.dispatch(event);
    try eq(2, action.rendered);
    try assert(f.doc.failure == null);
    try f.close();
}

test "closing a conditional arm wins over an earlier queued child read" {
    var f: Fixture = undefined;
    try f.init(a);
    defer f.deinit();
    const Model = struct {
        selected: g.RwSignal(?usize),
        count: g.RwSignal(usize),
        reads: usize = 0,

        fn select(self: *@This()) !?usize {
            return if (try self.selected.get() != null) 0 else null;
        }

        fn render(self: *@This(), _: usize, at: z.Mount) !void {
            _ = try g.RenderEffect.new(at.owner, self, read);
        }

        fn read(self: *@This()) !void {
            _ = try self.count.get();
            _ = try self.selected.get() orelse return error.StaleOptional;
            self.reads += 1;
        }
    };
    var model = Model{ .selected = try .new(f.owner, 1), .count = try .new(f.owner, 0) };
    try z.IfBlock.mount(f.at(), &model, Model.select, Model.render);
    try model.count.set(1);
    try model.selected.set(null);
    // Even a bounded host turn must dispose the arm before its queued read.
    try f.rt.executor.runFor(1);
    try eq(1, f.rt.stats.effects);
    try f.rt.executor.runUntilIdle();
    try eq(1, model.reads);
    try model.selected.set(2);
    try f.rt.executor.runUntilIdle();
    try eq(2, model.reads);
    try f.close();
}

test "nested keyed rows settle before their own branches in reverse enqueue order" {
    var f: Fixture = undefined;
    try f.init(a);
    defer f.deinit();
    const Model = struct {
        entries: g.RwSignal([]const List.Entry),
        count: g.RwSignal(usize),
        reads: usize = 0,
        selects: usize = 0,

        fn collect(self: *@This(), _: std.mem.Allocator) ![]const List.Entry {
            return self.entries.get();
        }

        fn row(self: *@This(), _: List.Row, at: z.Mount) !void {
            try z.IfBlock.mount(at, self, select, render);
        }

        fn select(self: *@This()) !?usize {
            _ = try self.count.get();
            if ((try self.entries.get()).len == 0) return error.RemovedRow;
            self.selects += 1;
            return 0;
        }

        fn render(self: *@This(), _: usize, at: z.Mount) !void {
            _ = try g.RenderEffect.new(at.owner, self, read);
        }

        fn read(self: *@This()) !void {
            _ = try self.count.get();
            if ((try self.entries.get()).len == 0) return error.RemovedRow;
            self.reads += 1;
        }
    };
    const rows = &[_]List.Entry{.{ .key = 1, .value = 1 }};
    var model = Model{ .entries = try .new(f.owner, rows), .count = try .new(f.owner, 0) };
    try List.mount(f.at(), &model, Model.collect, Model.row, null);
    try model.count.set(1);
    try model.entries.set(&.{});
    try model.entries.set(rows);
    try f.rt.executor.runUntilIdle();
    try eq(2, model.selects);
    try eq(2, model.reads);
    try model.count.set(2);
    try model.entries.set(&.{});
    try f.rt.executor.runUntilIdle();
    try eq(2, model.selects);
    try eq(2, model.reads);
    try f.close();
}

test "a void callback can capture a view pointer" {
    var f: Fixture = undefined;
    try f.init(a);
    defer f.deinit();
    const View = struct {
        closed: bool = false,
        fn close(self: *@This(), _: void) !void {
            self.closed = true;
        }
    };
    var view = View{};
    const cb = try z.Callback(void).init(f.owner, &view, View.close);
    try cb.call({});
    try assert(view.closed);
    try f.close();
}

test "failed branch selection or mount retires the invalid arm before queued reads" {
    const Model = struct {
        selected: g.RwSignal(?u32),
        count: g.RwSignal(u32),
        fail_select: bool,
        arm: g.Owner = undefined,
        reads: usize = 0,
        var reported: ?anyerror = null;

        fn report(err: anyerror) void {
            reported = err;
        }

        fn select(self: *@This()) !?usize {
            if (try self.selected.get() != null) return 0;
            if (self.fail_select) return error.SelectionFailed;
            return 1;
        }

        fn render(self: *@This(), tag: usize, at: z.Mount) !void {
            try at.insert(try at.doc.createText("content"));
            if (tag == 1) return error.MountFailed;
            self.arm = at.owner;
            _ = try g.RenderEffect.new(at.owner, self, read);
        }

        fn read(self: *@This()) !void {
            _ = try self.count.get();
            _ = try self.selected.get() orelse return error.StaleOptional;
            self.reads += 1;
        }

        fn click(self: *@This(), _: *z.Document, _: ui.Event) !void {
            try self.count.set(1);
            try self.selected.set(null);
        }
    };
    for ([_]bool{ false, true }) |fail_select| {
        var f: Fixture = undefined;
        try f.init(a);
        defer f.deinit();
        var model = Model{ .selected = try .new(f.owner, 1), .count = try .new(f.owner, 0), .fail_select = fail_select };
        Model.reported = null;
        f.doc.hooks = z.hooksWithReport(&f.rt, Model.report);
        const button = try f.doc.createElement(.button);
        try f.at().insert(button);
        try z.listen(f.owner, &f.doc, button, .click, &model, Model.click);
        try z.IfBlock.mount(f.at(), &model, Model.select, Model.render);
        try f.doc.commit();
        try f.doc.dispatch(try f.doc.inputFor(button, .click));
        try eq(if (fail_select) error.SelectionFailed else error.MountFailed, Model.reported.?);
        try assert(!f.doc.stopped);
        try f.rt.executor.runUntilIdle();
        try assert(model.arm.isDisposed());
        try eq(1, model.reads);
        try eq(3, f.doc.storage().live); // root, button and block anchor
        try model.selected.set(2);
        try f.rt.executor.runUntilIdle();
        try assert(model.arm.isActive());
        try eq(2, model.reads);
        try f.close();
    }
}
