//! One immutable frame becomes a display list and its matching hit regions.
//! This module has no import of the model, compiler or controller.
const std = @import("std");
const view = @import("frame");
const Frame = view.Frame;
pub const width = 1100;
pub const height = 720;

const ink = 0x192737;
const dim = 0x5a6978;
const line = 0xdce1e3;
const paper = 0xffffff;
const faint = 0xf3f5f6;
const blue = 0x2756d9;
const sky = 0xe9efff;
const orange = 0xb64b16;
const peach = 0xffeee1;
const mint = 0xe0f5eb;
const green = 0x137455;

const bold = 1;
const mono = 2;
const center = 4;
const right = 8;

pub const Draw = extern struct {
    kind: u32,
    rgb: u32,
    x: i32,
    y: i32,
    w: i32,
    h: i32,
    size: i32,
    style: u32 = 0,
    text: [96]u8 = @splat(0),
};
comptime {
    if (@sizeOf(Draw) != 128 or @offsetOf(Draw, "text") != 32) @compileError("paint.c ABI changed");
}

pub const Rect = struct {
    x: i32,
    y: i32,
    w: i32,
    h: i32,

    fn contains(r: Rect, x: i32, y: i32) bool {
        return x >= r.x and y >= r.y and x < r.x + r.w and y < r.y + r.h;
    }
};

fn rect(x: i32, y: i32, w: i32, h: i32) Rect {
    return .{ .x = x, .y = y, .w = w, .h = h };
}

const Target = struct { box: Rect, key: u8 };

pub const Guide = struct {
    step: ?usize = null,
    pub const keys = "uf+i1tiabxav";
    const prompts = [_][]const u8{
        "Move task 02 up. The cursor stays on row 02.",
        "Toggle the pin. Only task 02 should change.",
        "Score the cursor. Neither status needs a read.",
        "Hide the pin to detach its binding.",
        "Select row 01, where the pinned task moved.",
        "Toggle that task while the pin is detached.",
        "Reopen the pin. It reads the current value.",
        "Add a fifth task to force storage to move.",
        "Queue a toggle addressed to task 02.",
        "Delete task 02 before delivering the toggle.",
        "Add a replacement in the recycled slot.",
        "Deliver the old toggle. It must be rejected.",
        "The replacement stayed open. Try your own edits.",
    };

    // The guide only selects commands. It never supplies a task or label.
    pub fn action(g: *Guide, key: u8) ?u8 {
        if (key == 'g') {
            if (g.step != null) {
                g.step = null;
                return null;
            }
            g.step = 0;
            return 'r';
        }
        if (g.step) |i| {
            if (i < keys.len and (key == 'n' or key == keys[i])) {
                g.step = i + 1;
                return keys[i];
            }
            g.step = null;
        }
        return if (key == 'n') null else key;
    }
};

pub const Scene = struct {
    // A fixed per-frame arena. Nothing here is retained by the native host.
    commands: [384]Draw = undefined,
    count: usize = 0,
    boundaries: [6]usize = @splat(0),
    targets: [40]Target = undefined,
    used: usize = 0,
    hover: u8 = 0,
    guide: Guide = .{},

    fn add(s: *Scene, d: Draw) void {
        std.debug.assert(s.count < s.commands.len);
        s.commands[s.count] = d;
        s.count += 1;
    }

    fn box(s: *Scene, r: Rect, rad: i32, color: u32) void {
        s.add(.{ .kind = 0, .rgb = color, .x = r.x, .y = r.y, .w = r.w, .h = r.h, .size = rad });
    }

    fn outline(s: *Scene, r: Rect, rad: i32, color: u32) void {
        s.add(.{ .kind = 1, .rgb = color, .x = r.x, .y = r.y, .w = r.w, .h = r.h, .size = rad });
    }

    fn stroke(s: *Scene, x: i32, y: i32, x2: i32, y2: i32, size: i32, color: u32) void {
        s.add(.{ .kind = 2, .rgb = color, .x = x, .y = y, .w = x2, .h = y2, .size = size });
    }

    fn text(s: *Scene, x: i32, y: i32, size: i32, style: u32, color: u32, comptime fmt: []const u8, args: anytype) void {
        var d: Draw = .{ .kind = 3, .rgb = color, .x = x, .y = y, .w = 0, .h = 0, .size = size, .style = style };
        _ = std.fmt.bufPrint(d.text[0..95], fmt, args) catch unreachable;
        s.add(d);
    }

    fn target(s: *Scene, area: Rect, key: u8) void {
        s.targets[s.used] = .{ .box = area, .key = key };
        s.used += 1;
    }

    // Overlapping controls (e.g. a checkbox inside a row) are topmost first.
    pub fn hit(s: *const Scene, x: i32, y: i32) u8 {
        var i = s.used;
        while (i > 0) {
            i -= 1;
            if (s.targets[i].box.contains(x, y)) return s.targets[i].key;
        }
        return 0;
    }

    pub fn find(s: *const Scene, key: u8) ?Rect {
        for (s.targets[0..s.used]) |item| if (item.key == key) return item.box;
        return null;
    }

    fn card(s: *Scene, area: Rect) void {
        s.box(rect(area.x, area.y + 2, area.w, area.h), 18, 0xe4e7e6);
        s.box(area, 18, paper);
        s.outline(area, 18, line);
    }

    fn button(s: *Scene, area: Rect, key: u8, label: []const u8, color: u32, active: bool) void {
        if (active) s.target(area, key);
        const hot = active and s.hover == key;
        const solid = color == blue and active;
        const fill: u32 = if (solid) (if (hot) 0x183db5 else blue) else if (hot) sky else faint;
        const fg: u32 = if (!active) 0x96a0ac else if (solid) paper else color;
        const hint: u8 = std.ascii.toUpper(key);
        const cy = area.y + @divTrunc(area.h, 2);
        s.box(area, 9, fill);
        s.text(area.x + 13, cy + 5, 14, bold, fg, "{s}", .{label});
        const x = area.x + area.w - 31;
        s.box(rect(x, cy - 10, 21, 20), 5, if (solid) 0x4c75e3 else paper);
        s.text(x + 10, cy + 4, 12, mono | bold | center, fg, "{c}", .{hint});
    }

    fn pinIcon(s: *Scene, x: i32, y: i32, color: u32) void {
        s.stroke(x - 5, y - 8, x + 5, y - 8, 2, color);
        s.stroke(x - 3, y - 7, x - 3, y - 2, 2, color);
        s.stroke(x + 3, y - 7, x + 3, y - 2, 2, color);
        s.stroke(x - 3, y - 2, x - 6, y + 2, 2, color);
        s.stroke(x + 3, y - 2, x + 6, y + 2, 2, color);
        s.stroke(x - 6, y + 2, x + 6, y + 2, 2, color);
        s.stroke(x, y + 3, x, y + 9, 2, color);
    }

    fn heading(s: *Scene, f: *const Frame) void {
        s.box(rect(32, 22, 38, 38), 10, blue);
        s.stroke(42, 36, 59, 36, 3, paper);
        s.stroke(54, 31, 59, 36, 3, paper);
        s.stroke(42, 46, 59, 46, 3, paper);
        s.stroke(42, 46, 47, 51, 3, paper);
        s.text(83, 51, 30, bold, ink, "Relay", .{});
        s.stroke(184, 29, 184, 53, 1, 0xc9d1d5);
        if (s.guide.step) |i| {
            s.text(204, 31, 12, mono | bold, blue, "WALKTHROUGH   {d:0>2} / {d}", .{ @min(i + 1, Guide.keys.len), Guide.keys.len });
            s.text(204, 55, 17, bold, ink, "{s}", .{Guide.prompts[i]});
            if (i < Guide.keys.len) s.button(rect(836, 22, 108, 38), 'n', "Next", blue, true);
            s.button(rect(954, 22, 114, 38), 'g', "Exit", ink, true);
        } else {
            s.text(202, 47, 16, 0, dim, "Reactive task board", .{});
            s.box(rect(645, 37, 8, 8), 4, 0x21956c);
            s.text(663, 46, 13, mono, dim, "FRAME  {d:0>4}", .{f.number});
            s.button(rect(801, 22, 147, 38), 'g', "Start tour", ink, true);
            s.button(rect(962, 22, 106, 38), 'r', "Reset", ink, true);
        }
    }

    fn board(s: *Scene, f: *const Frame) void {
        s.card(rect(32, 84, 636, 516));
        s.text(56, 128, 23, bold, ink, "Launch checklist", .{});
        var completed: usize = 0;
        for (f.rows[0..f.len]) |row| completed += @intFromBool(row.done);
        s.text(270, 126, 14, 0, dim, "{d} of {d} complete", .{ completed, f.len });
        s.button(rect(515, 100, 129, 38), 'a', "+ Add task", blue, f.len < view.capacity);
        s.box(rect(56, 151, 588, 5), 2, faint);
        if (completed > 0) s.box(rect(56, 151, @intCast(588 * completed / f.len), 5), 2, green);

        if (f.len == 0) {
            s.text(350, 330, 22, bold | center, ink, "No tasks yet", .{});
            s.text(350, 364, 15, center, dim, "Press A to add the next task.", .{});
        }
        const stride: i32 = @intCast(360 / @max(4, f.len));
        for (f.rows[0..f.len], 0..) |row, i| {
            const y: i32 = 170 + @as(i32, @intCast(i)) * stride;
            const cy = y + @divTrunc(stride, 2);
            const selected = f.pos == i;
            const pinned = f.pin_visible and row.ticket == f.pin_ticket;
            const key: u8 = @intCast('1' + i);
            const area = rect(46, y + 2, 608, stride - 4);
            s.target(area, key);
            if (selected or s.hover == key) s.box(area, 11, if (selected) sky else faint);
            if (selected) s.box(rect(46, cy - 13, 4, 26), 2, blue);
            s.text(65, cy + 5, 13, mono | bold, if (selected) blue else dim, "{d:0>2}", .{i + 1});
            const mark = rect(109, cy - 11, 22, 22);
            const check_key = @as(u8, @intCast(128 + i));
            s.target(rect(102, cy - 18, 36, 36), check_key);
            if (row.done) {
                s.box(mark, 7, green);
                s.stroke(114, cy, 118, cy + 4, 2, paper);
                s.stroke(118, cy + 4, 126, cy - 5, 2, paper);
            } else {
                s.box(mark, 7, paper);
                s.outline(mark, 7, if (s.hover == check_key) blue else 0x9aabba);
            }
            const title_y = if (stride > 56) cy - 2 else cy + 6;
            s.text(150, title_y, 17, bold, if (row.done) green else ink, "{s}", .{row.name()});
            if (stride > 56) {
                s.text(150, cy + 18, 12, mono, dim, "TASK {d:0>2}", .{row.ticket});
            } else {
                s.text(426, cy + 5, 12, mono, dim, "#{d:0>2}", .{row.ticket});
            }
            if (pinned) {
                s.box(rect(478, cy - 14, 30, 28), 8, peach);
                s.pinIcon(493, cy, orange);
            }
            s.text(630, cy + 5, 14, mono | right, if (selected) blue else dim, "{s} {s}", .{
                row.points, if (std.mem.eql(u8, row.points, "1")) "pt" else "pts",
            });
        }
        s.stroke(56, 537, 644, 537, 1, line);
        s.button(rect(56, 550, 128, 36), 'u', "Move up", ink, f.len > 0 and f.pos > 0);
        s.button(rect(194, 550, 149, 36), 'd', "Move down", ink, f.pos + 1 < f.len);
        s.button(rect(528, 550, 116, 36), 'x', "Delete", 0xb33340, f.len > 0);
    }

    fn inspector(s: *Scene, f: *const Frame, pinned: bool) void {
        const y: i32 = if (pinned) 350 else 84;
        const color: u32 = if (pinned) orange else blue;
        const row = if (pinned) f.pin() else f.cursor();
        const visible = !pinned or f.pin_visible;
        const cell: usize = if (pinned) view.pin_cell else view.cursor_cell;
        const label = if (pinned) f.pin_label else f.cursor_label;
        s.card(rect(688, y, 380, 250));
        s.box(rect(709, y + 20, 32, 32), 9, if (pinned) peach else sky);
        if (pinned) {
            s.pinIcon(725, y + 36, color);
        } else {
            s.stroke(719, y + 30, 726, y + 36, 2, color);
            s.stroke(719, y + 42, 726, y + 36, 2, color);
            s.stroke(730, y + 29, 730, y + 43, 2, color);
        }
        s.text(752, y + 42, 17, bold, ink, "{s}", .{if (pinned) "Pinned task" else "Cursor"});
        if (pinned) {
            s.button(rect(950, y + 19, 96, 34), 'i', if (visible) "Hide" else "Show", ink, true);
        } else {
            s.text(1044, y + 42, 14, mono | right, color, "ROW  {d:0>2}", .{if (row == null) 0 else f.pos + 1});
        }
        if (!visible) {
            s.text(710, y + 99, 21, bold, ink, "Inspector detached", .{});
            s.text(710, y + 128, 15, 0, dim, "Pin reads have stopped.", .{});
            s.text(710, y + 151, 15, 0, dim, "Show it to read the current value.", .{});
        } else if (row) |item| {
            s.text(710, y + 88, 21, bold, ink, "{s}", .{item.name()});
            s.box(rect(710, y + 102, 68, 25), 12, if (item.done) mint else faint);
            s.text(744, y + 119, 14, bold | center, if (item.done) green else ink, "{s}", .{label});
            s.text(791, y + 119, 14, 0, dim, "{s} {s}", .{
                item.points, if (std.mem.eql(u8, item.points, "1")) "pt" else "pts",
            });
            s.text(1044, y + 119, 12, mono | right, dim, "TASK {d:0>2}", .{item.ticket});
            if (pinned) {
                s.text(710, y + 156, 13, mono, color, "tasks[id #{d:0>2}].done", .{item.ticket});
            } else {
                s.text(710, y + 156, 13, mono, color, "tasks[{d}].done", .{f.pos});
            }
            const stamp: []const u8 = if (f.patched & bit(cell) != 0) "changed" else if (f.evaluatedCell(cell)) "rebound" else "skipped";
            s.text(1044, y + 156, 13, mono | right, dim, "flag {s}", .{stamp});
        } else {
            if (pinned) {
                s.text(710, y + 94, 22, bold, ink, "Task #{d:0>2} was deleted", .{f.pin_ticket});
                s.text(710, y + 124, 15, 0, dim, "New tasks cannot inherit this pin.", .{});
                s.text(710, y + 149, 15, 0, dim, "Select a row and press P to repin.", .{});
            } else {
                s.text(710, y + 102, 22, bold, ink, "No selection", .{});
            }
        }
        s.stroke(710, y + 178, 1045, y + 178, 1, line);
        if (pinned) {
            s.button(rect(710, y + 193, 141, 38), 'f', "Toggle pin", orange, visible and row != null);
            if (f.held) |ticket| {
                var buffer: [32]u8 = undefined;
                const send = std.fmt.bufPrint(&buffer, "Deliver #{d:0>2}", .{ticket}) catch unreachable;
                s.button(rect(862, y + 193, 184, 38), 'v', send, orange, true);
            } else {
                s.button(rect(862, y + 193, 184, 38), 'b', "Queue toggle", ink, visible and row != null);
            }
        } else {
            s.button(rect(710, y + 193, 109, 38), 't', "Toggle", blue, row != null);
            s.button(rect(829, y + 193, 107, 38), '+', "1 point", ink, row != null);
            s.button(rect(946, y + 193, 100, 38), 'p', "Pin", orange, row != null);
        }
    }

    fn bit(i: usize) u32 {
        return @as(u32, 1) << @intCast(i);
    }

    fn activity(s: *Scene, f: *const Frame) void {
        s.box(rect(32, 620, 1036, 78), 16, ink);
        s.text(54, 648, 12, mono | bold, 0x9eafc1, "LAST ACTION", .{});
        s.text(54, 676, 17, bold, paper, "{s}", .{f.message});
        s.text(442, 648, 12, mono | bold, 0x9eafc1, "TEXT BINDINGS", .{});
        for (0..view.cells) |i| {
            const mask = bit(i);
            const color: u32 = if (f.patched & mask != 0) 0x68e5b8 else if (f.evaluated & mask != 0) 0xa2b8ff else 0x445368;
            const x = 442 + @as(i32, @intCast(i)) * 13;
            if (i < f.attached) s.box(rect(x, 663, 9, 13), 2, color) else s.outline(rect(x, 663, 9, 13), 2, 0x526175);
        }
        s.text(736, 648, 12, mono | bold, 0xa2b8ff, "EVALUATED", .{});
        s.text(736, 677, 20, mono | bold, paper, "{d} / {d}", .{ @popCount(f.evaluated), f.attached });
        s.text(920, 648, 12, mono | bold, 0x68e5b8, "TEXT PATCHES", .{});
        s.text(920, 677, 20, mono | bold, paper, "{d}", .{@popCount(f.patched)});
    }

    pub fn draw(s: *Scene, f: *const Frame, hover: u8) void {
        s.count = 0;
        s.used = 0;
        s.hover = hover;
        // Regions clear their own pixels, including rounded corners and shadow.
        const regions = [_]Rect{
            rect(0, 0, width, 78),   rect(26, 78, 650, 532),
            rect(680, 78, 396, 264), rect(680, 342, 396, 268),
            rect(26, 612, 1050, 96),
        };
        s.add(.{ .kind = 4, .rgb = 0xf1f3f2, .x = 0, .y = 0, .w = width, .h = height, .size = 0 });
        for (regions, 0..) |area, i| {
            s.boundaries[i] = s.count;
            const start = s.used;
            s.box(area, 0, 0xf1f3f2);
            switch (i) {
                0 => s.heading(f),
                1 => s.board(f),
                2, 3 => s.inspector(f, i == 3),
                4 => s.activity(f),
                else => unreachable,
            }
            const step = s.guide.step orelse continue;
            if (step >= Guide.keys.len) continue;
            for (s.targets[start..s.used]) |item| {
                if (item.key != Guide.keys[step]) continue;
                const r = item.box;
                s.outline(rect(r.x - 3, r.y - 3, r.w + 6, r.h + 6), 12, blue);
                s.outline(rect(r.x - 4, r.y - 4, r.w + 8, r.h + 8), 13, blue);
            }
        }
        s.boundaries[5] = s.count;
    }

    fn region(s: *const Scene, i: usize) []const Draw {
        return s.commands[s.boundaries[i]..s.boundaries[i + 1]];
    }
};

// Layout runs on the retained frame. Only changed regions cross into Cairo.
// All 128 bytes of each command are initialized, including the text tail.
pub const Painter = struct {
    last: Scene = .{},
    commands: [384]Draw = undefined,
    count: usize = 0,
    mask: u8 = 0,

    pub fn prepare(p: *Painter, scene: *const Scene, force: bool) void {
        const full = force or p.last.count == 0;
        p.count = @intFromBool(full);
        if (full) p.commands[0] = scene.commands[0];
        p.mask = 0;
        for (0..5) |i| {
            const next = scene.region(i);
            if (!full and std.mem.eql(u8, std.mem.sliceAsBytes(next), std.mem.sliceAsBytes(p.last.region(i)))) continue;
            p.mask |= @as(u8, 1) << @intCast(i);
            @memcpy(p.commands[p.count..][0..next.len], next);
            p.count += next.len;
        }
        p.last.boundaries = scene.boundaries;
        p.last.count = scene.count;
        @memcpy(p.last.commands[0..scene.count], scene.commands[0..scene.count]);
    }
};
