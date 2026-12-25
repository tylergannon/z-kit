//! The editor owns the transition between cell selection and text input.
const t = @import("../types.zig");

pub const Editor = struct {
    editing: ?t.Address = null,

    pub fn begin(self: *Editor, at: t.Address) !void {
        if (self.editing != null) return error.AlreadyEditing;
        self.editing = at;
    }

    pub fn cancel(self: *Editor) void {
        self.editing = null;
    }
};
