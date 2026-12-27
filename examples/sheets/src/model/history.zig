//! History owns the bounded edit timeline and its saved-state identity.
const std = @import("std");
const t = @import("../types.zig");
const storage = @import("grid.zig");
const Grid = storage.Grid;
const Change = t.EditDelta.Change;

const Step = struct {
    prev: ?*Step = null,
    next: ?*Step = null,
    before_id: u64,
    after_id: u64,
    delta: t.EditDelta,
    data: []align(@alignOf(Change)) u8,

    fn create(allocator: std.mem.Allocator, limit: usize, delta: t.EditDelta, before_id: u64, after_id: u64) !*Step {
        // Charge all retained allocations, including links and selections.
        if (limit < @sizeOf(Step)) return error.HistoryLimit;
        const remaining = limit - @sizeOf(Step);
        if (delta.changes.len > remaining / @sizeOf(Change)) return error.HistoryLimit;
        var size = delta.changes.len * @sizeOf(Change);
        for (delta.changes) |*change| {
            inline for (.{ change.before, change.after }) |cell| {
                const len = storage.contentBytes(cell).len;
                if (len > remaining - size) return error.HistoryLimit;
                size += len;
            }
        }

        const step = try allocator.create(Step);
        errdefer allocator.destroy(step);
        const data = try allocator.alignedAlloc(u8, .of(Change), size);
        errdefer allocator.free(data);
        // Changes first for alignment, then the byte slices packed back to back.
        var buffer = std.heap.FixedBufferAllocator.init(data);
        const a = buffer.allocator();
        const changes = try a.dupe(Change, delta.changes);
        for (changes) |*change| {
            change.before = try storage.cloneCell(a, change.before);
            change.after = try storage.cloneCell(a, change.after);
        }
        std.debug.assert(buffer.end_index == size);
        step.* = .{
            .before_id = before_id,
            .after_id = after_id,
            .delta = delta,
            .data = data,
        };
        step.delta.changes = changes;
        return step;
    }

    fn cost(self: *const Step) usize {
        return @sizeOf(Step) + self.data.len;
    }

    fn destroy(self: *Step, allocator: std.mem.Allocator) void {
        allocator.free(self.data);
        allocator.destroy(self);
    }
};

pub const History = struct {
    allocator: std.mem.Allocator,
    max_bytes: usize,
    retained_bytes: usize = 0,
    dropped_steps: usize = 0,
    // The cursor is the last applied step. Its successor starts the redo
    // stack. Moving the cursor requires no allocation or new snapshot.
    oldest: ?*Step = null,
    cursor: ?*Step = null,
    generation: u64 = 0,
    current: u64 = 0,
    saved: u64 = 0,

    pub fn init(allocator: std.mem.Allocator, max_bytes: usize) !History {
        return .{ .allocator = allocator, .max_bytes = max_bytes };
    }

    pub fn deinit(self: *History) void {
        self.cursor = null;
        self.clearRedo();
        self.* = undefined;
    }

    pub fn droppedSteps(self: *const History) usize {
        return self.dropped_steps;
    }

    pub fn retainedBytes(self: *const History) usize {
        return self.retained_bytes;
    }

    /// Whether `undo` has a step to take.
    pub fn canUndo(self: *const History) bool {
        return self.cursor != null;
    }

    /// Whether `redo` has a step to take.
    pub fn canRedo(self: *const History) bool {
        return self.nextRedo() != null;
    }

    pub fn markSaved(self: *History) void {
        self.markSavedAt(self.current);
    }

    /// Names the workbook as it stands now. Undoing back to it gives the
    /// same name again, and every new edit gives one never used before.
    pub fn state(self: *const History) u64 {
        return self.current;
    }

    /// Records that `at`, taken from `state` when a save began, is what the
    /// file holds. Edits made while the file was written stay unsaved.
    pub fn markSavedAt(self: *History, at: u64) void {
        self.saved = at;
    }

    pub fn isDirty(self: *const History) bool {
        return self.saved != self.current;
    }

    fn nextRedo(self: *const History) ?*Step {
        return if (self.cursor) |step| step.next else self.oldest;
    }

    fn clearRedo(self: *History) void {
        var next = self.nextRedo();
        while (next) |step| {
            next = step.next;
            self.retained_bytes -= step.cost();
            step.destroy(self.allocator);
        }
        if (self.cursor) |step| step.next = null else self.oldest = null;
    }

    /// Callers supply each before image as of that change. Empty edits are
    /// inert. After commit, undo or redo the UI invalidates the engine once.
    pub fn commit(self: *History, grid: *Grid, delta: t.EditDelta) !void {
        if (delta.changes.len == 0) return;
        const id = std.math.add(u64, self.generation, 1) catch return error.HistoryLimit;
        const step = try Step.create(self.allocator, self.max_bytes, delta, self.current, id);
        errdefer step.destroy(self.allocator);
        try grid.apply(step.delta.changes);

        // No fallible work remains. Only now discard the old branch and
        // evict the minimum prefix necessary to fit the incoming step.
        self.clearRedo();
        while (self.retained_bytes > self.max_bytes - step.cost()) {
            const old = self.oldest.?;
            self.oldest = old.next;
            if (old.next) |next| next.prev = null else self.cursor = null;
            self.retained_bytes -= old.cost();
            self.dropped_steps +|= 1;
            old.destroy(self.allocator);
        }
        step.prev = self.cursor;
        if (self.cursor) |prev| prev.next = step else self.oldest = step;
        self.cursor = step;
        self.retained_bytes += step.cost();
        self.generation = id;
        self.current = id;
    }

    /// Restore selection_before. The original delta borrows history storage
    /// until the next mutation of this History.
    pub fn undo(self: *History, grid: *Grid) !?t.EditDelta {
        const step = self.cursor orelse return null;
        try grid.restore(step.delta.changes);
        self.cursor = step.prev;
        self.current = step.before_id;
        return step.delta;
    }

    /// Restore selection_after. The same borrowing rule as undo applies.
    pub fn redo(self: *History, grid: *Grid) !?t.EditDelta {
        const step = self.nextRedo() orelse return null;
        try grid.apply(step.delta.changes);
        self.cursor = step;
        self.current = step.after_id;
        return step.delta;
    }
};
