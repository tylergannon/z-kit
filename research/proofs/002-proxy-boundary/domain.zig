//! An ordinary domain module. No knowledge of proxies or signals.
pub const Task = struct {
    done: bool = false,
    priority: u8 = 0,

    pub fn finish(self: *Task) !void {
        self.done = true;
        self.priority = 0;
    }

    pub fn failAfterWrite(self: *Task) !void {
        self.done = true;
        return error.Rejected;
    }
};
