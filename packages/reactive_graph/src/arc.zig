//! UI-thread reference counts. A live strong group holds one implicit weak.
//! Assignment borrows a handle. clone/downgrade/upgrade transfer a new reference.
//! A runtime creates its graph nodes in its `Pool`. Every other block is
//! allocated alone.
const std = @import("std");
const Node = @import("graph.zig").Node;

pub fn Arc(comptime T: type) type {
    return struct {
        const Self = @This();
        // Compared by identity because inspecting Node here would need its
        // layout, which itself contains Arc(Node).
        const pooled = T == Node;
        const Block = struct {
            home: if (pooled) SlotHome else std.mem.Allocator,
            strong: usize = 1,
            weak: usize = 1,
            drop: ?*const fn (*T) void,
            value: T,

            fn releaseWeak(b: *Block) void {
                b.weak -= 1;
                if (b.weak != 0) return;
                if (pooled) releaseNode(b) else b.home.destroy(b);
            }
        };
        block: *Block,

        pub fn new(allocator: std.mem.Allocator, value: T) !Self {
            return newWithDrop(allocator, value, null);
        }

        pub fn newWithDrop(allocator: std.mem.Allocator, value: T, drop: ?*const fn (*T) void) !Self {
            const b = if (pooled) blk: {
                const lone = try allocator.create(LoneNode);
                lone.allocator = allocator;
                break :blk &lone.block;
            } else try allocator.create(Block);
            b.* = .{
                .home = if (pooled) .{ .slab = null } else allocator,
                .value = value,
                .drop = drop,
            };
            return .{ .block = b };
        }

        /// Only for graph nodes. The strong group's end drops the value. The
        /// last weak reference recycles the slot, even after `Pool.deinit`.
        pub fn newPooled(pool: *Pool, allocator: std.mem.Allocator, value: T, drop: ?*const fn (*T) void) !Self {
            const slab, const b = try pool.acquire(allocator);
            b.* = .{ .home = .{ .slab = slab }, .value = value, .drop = drop };
            return .{ .block = b };
        }

        pub fn get(self: Self) *T {
            return &self.block.value;
        }

        pub fn clone(self: Self) Self {
            std.debug.assert(self.block.strong > 0);
            self.block.strong += 1;
            return self;
        }

        pub fn downgrade(self: Self) Weak(T) {
            self.block.weak += 1;
            return .{ .block = self.block };
        }

        pub fn deinit(self: Self) void {
            const b = self.block;
            b.strong -= 1;
            if (b.strong == 0) {
                if (b.drop) |drop| drop(&b.value);
                b.releaseWeak();
            }
        }
    };
}

pub fn Weak(comptime T: type) type {
    return struct {
        const Self = @This();
        block: *Arc(T).Block,

        pub fn upgrade(self: Self) ?Arc(T) {
            if (self.block.strong == 0) return null;
            self.block.strong += 1;
            return .{ .block = self.block };
        }

        pub fn clone(self: Self) Self {
            self.block.weak += 1;
            return self;
        }

        pub fn deinit(self: Self) void {
            self.block.releaseWeak();
        }
    };
}

const NodeBlock = Arc(Node).Block;

/// An occupied slot names its slab. A free one links to the next free slot.
/// A live block without a slab is a `LoneNode`.
const SlotHome = extern union {
    slab: ?*Slab,
    next_free: ?*NodeBlock,
};

/// A node made from an allocator instead of a pool. Its allocator sits beside
/// the block so that pooled slots do not carry one.
const LoneNode = struct {
    allocator: std.mem.Allocator,
    block: NodeBlock,
};

fn releaseNode(b: *NodeBlock) void {
    if (b.home.slab) |slab| return slab.release(b);
    const lone: *LoneNode = @fieldParentPtr("block", b);
    lone.allocator.destroy(lone);
}

const SlabHeader = struct {
    /// Null once the runtime is gone and only weak handles keep the slab.
    pool: ?*Pool,
    /// Kept here because the last weak handle may outlive the runtime.
    backing: std.mem.Allocator,
    prev: ?*Slab = null,
    next: ?*Slab = null,
    free: ?*NodeBlock = null,
    /// Slots from here on have not been used since the slab was last empty.
    fresh: usize = 0,
    used: usize = 0,
};

const Slab = struct {
    const capacity = (Pool.slab_bytes - @sizeOf(SlabHeader)) / @sizeOf(NodeBlock);
    comptime {
        std.debug.assert(@sizeOf(Slab) <= Pool.slab_bytes);
        // Filling and emptying a slab must be separate transitions.
        std.debug.assert(capacity > 1);
    }

    header: SlabHeader,
    slots: [capacity]NodeBlock,

    fn take(slab: *Slab) *NodeBlock {
        const h = &slab.header;
        h.used += 1;
        if (h.free) |b| {
            h.free = b.home.next_free;
            return b;
        }
        defer h.fresh += 1;
        return &slab.slots[h.fresh];
    }

    fn release(slab: *Slab, b: *NodeBlock) void {
        const h = &slab.header;
        b.* = undefined;
        // With zero counts a stale handle cannot upgrade, and releasing it
        // again underflows in safe builds.
        b.strong = 0;
        b.weak = 0;
        b.home = .{ .next_free = h.free };
        h.free = b;
        h.used -= 1;
        if (h.pool) |pool| {
            pool.released(slab);
        } else if (h.used == 0) {
            h.backing.destroy(slab);
        }
    }
};

/// Slabs of graph nodes at stable addresses, owned by one runtime. Every
/// occupied slab is in exactly one list. At most one empty slab is retained.
pub const Pool = struct {
    pub const slab_bytes = 64 * 1024;
    pub const slab_capacity = Slab.capacity;

    partial: ?*Slab = null,
    full: ?*Slab = null,
    spare: ?*Slab = null,

    fn acquire(pool: *Pool, allocator: std.mem.Allocator) !struct { *Slab, *NodeBlock } {
        const slab = pool.partial orelse blk: {
            const empty = pool.spare orelse try allocator.create(Slab);
            if (pool.spare == null) empty.header = .{ .pool = pool, .backing = allocator };
            pool.spare = null;
            push(&pool.partial, empty);
            break :blk empty;
        };
        const b = slab.take();
        if (slab.header.used == Slab.capacity) {
            unlink(&pool.partial, slab);
            push(&pool.full, slab);
        }
        return .{ slab, b };
    }

    /// Relists a slab that has just given up one slot.
    fn released(pool: *Pool, slab: *Slab) void {
        const h = &slab.header;
        if (h.used == Slab.capacity - 1) {
            unlink(&pool.full, slab);
            push(&pool.partial, slab);
        }
        if (h.used != 0) return;
        unlink(&pool.partial, slab);
        if (pool.spare != null) return h.backing.destroy(slab);
        // Hand out an empty slab in address order again.
        h.free = null;
        h.fresh = 0;
        pool.spare = slab;
    }

    /// Frees the spare and detaches occupied slabs. Only expired nodes may
    /// remain. The last weak handle into a detached slab frees it.
    pub fn deinit(pool: *Pool) void {
        if (pool.spare) |slab| slab.header.backing.destroy(slab);
        for ([_]?*Slab{ pool.partial, pool.full }) |list| {
            var cursor = list;
            while (cursor) |slab| {
                cursor = slab.header.next;
                slab.header.pool = null;
                slab.header.prev = null;
                slab.header.next = null;
            }
        }
        pool.* = undefined;
    }

    pub const Usage = struct { slots: usize = 0, slabs: usize = 0 };

    /// Counts occupied slots, expired ones included, and all held slabs.
    pub fn usage(pool: *const Pool) Usage {
        var total: Usage = .{ .slabs = @intFromBool(pool.spare != null) };
        for ([_]?*Slab{ pool.partial, pool.full }) |list| {
            var cursor = list;
            while (cursor) |slab| : (cursor = slab.header.next) {
                total.slots += slab.header.used;
                total.slabs += 1;
            }
        }
        return total;
    }

    fn push(list: *?*Slab, slab: *Slab) void {
        slab.header.prev = null;
        slab.header.next = list.*;
        if (list.*) |head| head.header.prev = slab;
        list.* = slab;
    }

    fn unlink(list: *?*Slab, slab: *Slab) void {
        const h = &slab.header;
        if (h.prev) |prev| prev.header.next = h.next else list.* = h.next;
        if (h.next) |next| next.header.prev = h.prev;
        h.prev = null;
        h.next = null;
    }
};
