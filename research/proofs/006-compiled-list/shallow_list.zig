//! Negative fixture. Only the task type should be needed to reject this edit.
pub const Task = struct { done: bool, points: u8, title: []u8 };
pub const Model = struct {};
pub const Id = usize;
