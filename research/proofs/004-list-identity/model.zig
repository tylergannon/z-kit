//! Research only (Q005). One state root owns a growable task collection,
//! two selections, and the views that read them. Views record what they read;
//! the owner decides at flush which views must rerun. No author bookkeeping.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Task = struct { done: bool = false, points: u8 = 0 };

/// Stable identity: a slot plus the generation of its current occupant.
pub const Id = struct { slot: u32, gen: u32 };

/// Choose once before mounting. The same bindings run under each policy.
pub const Policy = enum { always, revisions, values };
pub const Source = union(enum) {
    sel_id,
    sel_pos,
    position: usize,
    field: struct { id: Id, tag: std.meta.FieldEnum(Task) },
};

/// One recorded read: the source and the revision seen (null = absent item).
pub const Dep = struct { source: Source, seen: ?u64 };

pub const Text = []const u8;
pub const Binding = *const fn (*Reader) Allocator.Error!Text;

/// Receives render callbacks. Supplied by the host, not by the author.
pub const Sink = struct { calls: u32 = 0, last: Text = "" };

pub const Slot = struct { gen: u32, live: bool, rev: u64, task: Task };

const View = struct {
    live: bool = true,
    binding: Binding,
    sink: *Sink,
    deps: std.ArrayList(Dep) = .empty,
    scratch: std.ArrayList(Dep) = .empty,
    text: ?Text = null,
    evals: u32 = 0,

    fn deinit(v: *View, gpa: Allocator) void {
        v.deps.deinit(gpa);
        v.scratch.deinit(gpa);
        v.live = false;
    }
};

pub const ViewId = u32;

pub const Model = struct {
    gpa: Allocator,
    policy: Policy = .revisions,
    /// Slot storage. Grows by allocate-copy-free, so every growth relocates.
    slots: []Slot = &.{},
    slot_count: u32 = 0,
    /// Position -> slot index.
    order: std.ArrayList(u32) = .empty,
    views: std.ArrayList(View) = .empty,
    sel_id: ?Id = null,
    sel_pos: usize = 0,
    clock: u64 = 0,
    sel_id_rev: u64 = 0,
    sel_pos_rev: u64 = 0,
    structure_rev: u64 = 0,
    relocations: u32 = 0,

    pub fn init(gpa: Allocator) Model {
        return .{ .gpa = gpa };
    }

    pub fn deinit(m: *Model) void {
        for (m.views.items) |*v| if (v.live) v.deinit(m.gpa);
        m.views.deinit(m.gpa);
        m.order.deinit(m.gpa);
        m.gpa.free(m.slots);
    }

    fn tick(m: *Model) u64 {
        m.clock += 1;
        return m.clock;
    }

    fn slotOf(m: *const Model, id: Id) ?*Slot {
        if (id.slot >= m.slot_count) return null;
        const s = &m.slots[id.slot];
        return if (s.live and s.gen == id.gen) s else null;
    }

    // The small fixture can represent every observed scalar, including an
    // entire generational key, in one optional word. No hashing or addresses.
    fn key(id: ?Id) ?u64 {
        const i = id orelse return null;
        return (@as(u64, i.gen) << 32) | i.slot;
    }

    fn sample(m: *const Model, source: Source) ?u64 {
        const exact = m.policy == .values;
        return switch (source) {
            .sel_id => if (exact) key(m.sel_id) else m.sel_id_rev,
            .sel_pos => if (exact) m.sel_pos else m.sel_pos_rev,
            .position => |pos| if (exact) key(m.idAt(pos)) else m.structure_rev,
            .field => |f| blk: {
                const s = m.slotOf(f.id) orelse return null;
                if (!exact) break :blk s.rev;
                break :blk switch (f.tag) {
                    .done => @intFromBool(s.task.done),
                    .points => s.task.points,
                };
            },
        };
    }

    // ---- Untracked reads (event handlers, tests) ----

    pub fn len(m: *const Model) usize {
        return m.order.items.len;
    }

    pub fn idAt(m: *const Model, pos: usize) ?Id {
        if (pos >= m.order.items.len) return null;
        const slot = m.order.items[pos];
        return .{ .slot = slot, .gen = m.slots[slot].gen };
    }

    pub fn get(m: *const Model, id: Id) ?Task {
        return if (m.slotOf(id)) |s| s.task else null;
    }

    // ---- Writes. Each either fails with no change or publishes revisions ----

    pub fn insert(m: *Model, pos: usize, task: Task) !Id {
        if (pos > m.order.items.len) return error.OutOfRange;
        try m.order.ensureUnusedCapacity(m.gpa, 1);
        const slot = for (m.slots[0..m.slot_count], 0..) |s, i| {
            if (!s.live) break @as(u32, @intCast(i)); // recycle; gen was bumped on removal
        } else blk: {
            if (m.slot_count == m.slots.len) try m.grow();
            m.slots[m.slot_count] = .{ .gen = 1, .live = false, .rev = 0, .task = .{} };
            m.slot_count += 1;
            break :blk m.slot_count - 1;
        };
        const s = &m.slots[slot];
        s.live = true;
        s.rev = m.tick();
        s.task = task;
        m.order.insertAssumeCapacity(pos, slot);
        m.structure_rev = m.tick();
        return .{ .slot = slot, .gen = s.gen };
    }

    fn grow(m: *Model) !void {
        const next = try m.gpa.alloc(Slot, @max(2, m.slots.len * 2));
        @memcpy(next[0..m.slot_count], m.slots[0..m.slot_count]);
        m.gpa.free(m.slots);
        m.slots = next;
        m.relocations += 1;
    }

    pub fn remove(m: *Model, id: Id) !void {
        const s = m.slotOf(id) orelse return error.Missing;
        if (s.gen == std.math.maxInt(u32)) return error.GenerationExhausted;
        const pos = std.mem.indexOfScalar(u32, m.order.items, id.slot).?;
        _ = m.order.orderedRemove(pos);
        s.live = false;
        s.gen += 1; // every outstanding Id for this slot is now stale
        s.rev = m.tick();
        m.structure_rev = m.tick();
    }

    pub fn move(m: *Model, from: usize, to: usize) !void {
        const n = m.order.items.len;
        if (from >= n or to >= n) return error.OutOfRange;
        if (from == to) return;
        const slot = m.order.orderedRemove(from);
        m.order.insertAssumeCapacity(to, slot);
        m.structure_rev = m.tick();
    }

    /// Lowered form of `task.<field> = value`.
    pub fn set(m: *Model, id: Id, comptime field: []const u8, value: @FieldType(Task, field)) !void {
        const s = m.slotOf(id) orelse return error.Missing;
        if (@field(s.task, field) == value) return;
        @field(s.task, field) = value;
        s.rev = m.tick();
    }

    pub fn selectId(m: *Model, id: ?Id) void {
        if (std.meta.eql(m.sel_id, id)) return;
        m.sel_id = id;
        m.sel_id_rev = m.tick();
    }

    pub fn selectPos(m: *Model, pos: usize) void {
        if (m.sel_pos == pos) return;
        m.sel_pos = pos;
        m.sel_pos_rev = m.tick();
    }

    // ---- Views ----

    pub fn mount(m: *Model, binding: Binding, sink: *Sink) !ViewId {
        try m.views.ensureUnusedCapacity(m.gpa, 1);
        var v: View = .{ .binding = binding, .sink = sink };
        errdefer v.deinit(m.gpa);
        try m.run(&v);
        m.views.appendAssumeCapacity(v);
        return @intCast(m.views.items.len - 1);
    }

    pub fn dispose(m: *Model, id: ViewId) void {
        const v = &m.views.items[id];
        if (v.live) v.deinit(m.gpa);
    }

    pub fn evals(m: *const Model, id: ViewId) u32 {
        return m.views.items[id].evals;
    }

    pub fn deps(m: *const Model, id: ViewId) []const Dep {
        return m.views.items[id].deps.items;
    }

    /// Rerun every live view whose recorded reads changed. On allocation failure
    /// a view keeps its previous deps and output, so a later flush retries it.
    pub fn flush(m: *Model) !void {
        for (m.views.items) |*v| {
            if (!v.live) continue;
            const stale = for (v.deps.items) |d| {
                if (m.sample(d.source) != d.seen) break true;
            } else m.policy == .always;
            if (stale) try m.run(v);
        }
    }

    fn run(m: *Model, v: *View) !void {
        v.scratch.clearRetainingCapacity();
        var r: Reader = .{ .model = m, .gpa = m.gpa, .deps = &v.scratch };
        const text = try v.binding(&r);
        std.mem.swap(std.ArrayList(Dep), &v.deps, &v.scratch);
        v.evals += 1;
        if (v.text == null or !std.mem.eql(u8, v.text.?, text)) {
            v.text = text;
            v.sink.calls += 1;
            v.sink.last = text;
        }
    }
};

/// Read API for trusted pure bindings. A const model is only shallowly const.
pub const Reader = struct {
    model: *const Model,
    gpa: Allocator,
    deps: *std.ArrayList(Dep),

    fn track(r: *Reader, source: Source) !void {
        if (r.model.policy == .always) return;
        try r.deps.append(r.gpa, .{ .source = source, .seen = r.model.sample(source) });
    }

    pub fn selId(r: *Reader) !?Id {
        try r.track(.sel_id);
        return r.model.sel_id;
    }

    pub fn selPos(r: *Reader) !usize {
        try r.track(.sel_pos);
        return r.model.sel_pos;
    }

    /// Observe the order revision or the exact occupant, including absence.
    pub fn idAt(r: *Reader, pos: usize) !?Id {
        try r.track(.{ .position = pos });
        return r.model.idAt(pos);
    }

    /// Observe the item revision or the individual field.
    pub fn field(r: *Reader, id: Id, comptime name: []const u8) !?@FieldType(Task, name) {
        try r.track(.{ .field = .{ .id = id, .tag = @field(std.meta.FieldEnum(Task), name) } });
        return if (r.model.get(id)) |t| @field(t, name) else null;
    }
};

// ---- Hand-lowered bindings. Author source is shown above each. ----

fn doneText(done: bool) Text {
    return if (done) "done" else "open";
}

/// {#if model.tasks.get(model.sel_id)} |t| {t.done} {:else} missing
pub fn byId(r: *Reader) Allocator.Error!Text {
    const id = try r.selId() orelse return "none";
    const done = try r.field(id, "done") orelse return "missing";
    return doneText(done);
}

/// {#if model.sel_pos < model.tasks.len} {model.tasks[model.sel_pos].done} {:else} out-of-range
pub fn byPos(r: *Reader) Allocator.Error!Text {
    const id = try r.idAt(try r.selPos()) orelse return "out-of-range";
    return doneText((try r.field(id, "done")).?);
}
