//! Ready-drawn pictures of the map's labels and pins.
//!
//! Drawing a street or place name with its white outline costs nine passes of
//! text. While the map slides the same names are drawn again every frame, so each
//! is drawn once into a small picture and stamped from then on. This module only
//! keeps the pictures and bounds their memory; `render.zig` draws them.
//!
//! One set per map view, used on the UI thread only.
const std = @import("std");
const c = @import("c");
const geo = @import("../geo.zig");

/// What makes one picture different from another.
pub const Key = struct {
    /// The text (its hash and length), or a pin's shape code with `font` 0.
    hash: u64,
    len: u32,
    /// The font, by address: the app's fonts live as long as it does.
    font: usize,
    rgb: u32,
    /// Outline width in tenths.
    halo: u16,
    /// Rotation in 1/512 radian.
    turn: i32,
    /// Display sharpness in 1/120.
    scale: u32,
};

pub const Sprite = struct {
    surface: *c.cairo_surface_t,
    /// Where the picture's corner sits from its anchor, in device pixels.
    dx: i32,
    dy: i32,
};

pub const Sprites = struct {
    gpa: std.mem.Allocator,
    /// Pictures used since the last turnover, and those from before it. A picture
    /// used again moves up; at a turnover the older set is dropped whole. So what
    /// is on screen is kept and what scrolled away long ago goes, with no per-frame
    /// bookkeeping.
    young: Map = .empty,
    old: Map = .empty,
    young_bytes: usize = 0,
    old_bytes: usize = 0,
    sizes: std.AutoHashMapUnmanaged(SizeKey, geo.Size) = .empty,
    /// Pictures drawn so far, for the stats line.
    made: u64 = 0,

    const Map = std.AutoHashMapUnmanaged(Key, Sprite);
    pub const SizeKey = struct { hash: u64, len: u32, font: usize };
    /// Most pixel memory the pictures may hold, half in each set. A hard limit:
    /// if more than half of it is on screen at once, the overflow is redrawn
    /// after each turnover instead of being kept.
    pub const budget = 32 << 20;
    const max_sizes = 8192;

    pub fn init(gpa: std.mem.Allocator) Sprites {
        return .{ .gpa = gpa };
    }

    pub fn deinit(sprites: *Sprites) void {
        drop(&sprites.young);
        drop(&sprites.old);
        sprites.young.deinit(sprites.gpa);
        sprites.old.deinit(sprites.gpa);
        sprites.sizes.deinit(sprites.gpa);
        sprites.* = undefined;
    }

    fn drop(map: *Map) void {
        var it = map.valueIterator();
        while (it.next()) |sprite| c.cairo_surface_destroy(sprite.surface);
        map.clearRetainingCapacity();
    }

    pub fn held(sprites: *const Sprites) usize {
        return sprites.young_bytes + sprites.old_bytes;
    }

    fn bytesOf(surface: *c.cairo_surface_t) usize {
        return @intCast(c.cairo_image_surface_get_stride(surface) * c.cairo_image_surface_get_height(surface));
    }

    pub fn get(sprites: *Sprites, key: Key) ?Sprite {
        if (sprites.young.get(key)) |sprite| return sprite;
        const sprite = sprites.old.get(key) orelse return null;
        // Still in use: move it up, while the newer set has room and there is memory
        // for the entry. Otherwise it stays where it is, usable until the next
        // turnover, so neither set ever passes half the budget.
        const bytes = bytesOf(sprite.surface);
        if (sprites.young_bytes + bytes > budget / 2) return sprite;
        sprites.young.put(sprites.gpa, key, sprite) catch return sprite;
        _ = sprites.old.remove(key);
        sprites.old_bytes -= bytes;
        sprites.young_bytes += bytes;
        return sprite;
    }

    /// Takes the surface. Returns null, having destroyed it, when it cannot be kept.
    pub fn put(sprites: *Sprites, key: Key, sprite: Sprite) ?Sprite {
        const bytes = bytesOf(sprite.surface);
        if (bytes > budget / 2) {
            c.cairo_surface_destroy(sprite.surface);
            return null;
        }
        if (sprites.young_bytes + bytes > budget / 2) {
            drop(&sprites.old);
            std.mem.swap(Map, &sprites.young, &sprites.old);
            sprites.old_bytes = sprites.young_bytes;
            sprites.young_bytes = 0;
        }
        sprites.young.put(sprites.gpa, key, sprite) catch {
            c.cairo_surface_destroy(sprite.surface);
            return null;
        };
        sprites.young_bytes += bytes;
        sprites.made += 1;
        return sprite;
    }

    pub fn size(sprites: *Sprites, key: SizeKey) ?geo.Size {
        return sprites.sizes.get(key);
    }

    pub fn putSize(sprites: *Sprites, key: SizeKey, value: geo.Size) void {
        if (sprites.sizes.count() >= max_sizes) sprites.sizes.clearRetainingCapacity();
        sprites.sizes.put(sprites.gpa, key, value) catch {};
    }
};

test "pictures in use are kept, old ones go, and memory stays bounded" {
    var sprites: Sprites = .init(std.testing.allocator);
    defer sprites.deinit();
    const blank: Key = .{ .hash = 0, .len = 0, .font = 0, .rgb = 0, .halo = 0, .turn = 0, .scale = 120 };
    var kept = blank;
    kept.hash = 1;
    // 256 x 256 ARGB is 256 KiB: a hundred fill the budget twice over.
    for (0..400) |i| {
        var key = blank;
        key.hash = 1000 + i;
        const surface = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, 256, 256).?;
        try std.testing.expect(sprites.put(key, .{ .surface = surface, .dx = 0, .dy = 0 }) != null);
        try std.testing.expect(sprites.held() <= Sprites.budget);
        // One picture is looked up every round, as a label on screen would be.
        if (i == 0) {
            const mine = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, 64, 16).?;
            try std.testing.expect(sprites.put(kept, .{ .surface = mine, .dx = 3, .dy = 4 }) != null);
        }
        try std.testing.expectEqual(3, sprites.get(kept).?.dx);
    }
    var first = blank;
    first.hash = 1000;
    try std.testing.expect(sprites.get(first) == null);
    try std.testing.expectEqual(401, sprites.made);
}

test "the budget holds even when more than fits is in use every frame" {
    var sprites: Sprites = .init(std.testing.allocator);
    defer sprites.deinit();
    const blank: Key = .{ .hash = 0, .len = 0, .font = 0, .rgb = 0, .halo = 0, .turn = 0, .scale = 120 };
    // Forty pictures of 1 MiB are wanted every frame, and two new ones arrive each frame.
    var next: u64 = 1000;
    for (0..60) |_| {
        for (0..40) |i| {
            var key = blank;
            key.hash = i;
            if (sprites.get(key) == null) {
                const surface = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, 512, 512).?;
                _ = sprites.put(key, .{ .surface = surface, .dx = 0, .dy = 0 });
            }
            try std.testing.expect(sprites.held() <= Sprites.budget);
        }
        for (0..2) |_| {
            var key = blank;
            key.hash = next;
            next += 1;
            const surface = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, 512, 512).?;
            _ = sprites.put(key, .{ .surface = surface, .dx = 0, .dy = 0 });
            try std.testing.expect(sprites.held() <= Sprites.budget);
        }
    }
}
