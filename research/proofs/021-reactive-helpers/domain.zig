//! The author sees only the value types. The host owns the observation context.
pub const Flags = struct { urgent: bool = false };
pub const Task = struct {
    done: bool = false,
    points: u32 = 0,
    flags: Flags = .{},
    backup: Flags = .{},
};

pub const Field = enum { done, points, flags_urgent, backup_urgent };
pub const Context = struct {
    rows: []Task,
    user: *anyopaque,
    notify: *const fn (*anyopaque, Access, usize, Field) void,

    pub const Access = enum { read, write };

    pub fn read(self: *Context, slot: usize, field: Field) void {
        self.notify(self.user, .read, slot, field);
    }

    pub fn assign(self: *Context, slot: usize, field: Field, dest: anytype, value: @TypeOf(dest.*)) void {
        if (dest.* == value) return;
        dest.* = value;
        self.write(slot, field);
    }

    pub fn write(self: *Context, slot: usize, field: Field) void {
        self.notify(self.user, .write, slot, field);
    }
};
