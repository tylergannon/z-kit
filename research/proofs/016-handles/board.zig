//! Proof 013's model held in the handle store. Rows keep their positions, so
//! a row's key is its index.
const d = @import("domain");
const h = @import("store");

pub const Root = struct { selected: usize = 0, open: bool = true };
pub const Board = h.Store(Root, d.Task);
pub const Task = h.Handle(d.Task);
pub const Flags = h.Handle(d.Flags);

pub fn fill(board: *Board, rows: []const d.Task) !void {
    for (rows, 0..) |row, i| _ = try board.append(@intCast(i), row);
}

// Views, written by hand in the form a compiler would emit.
pub fn done(board: *Board, i: u32) u16 {
    return @intFromBool(board.at(i).child("flags").child("done").get());
}

pub fn archived(board: *Board, i: u32) u16 {
    return @intFromBool(board.at(i).child("backup").child("done").get());
}

pub fn points(board: *Board, i: u32) u16 {
    return board.at(i).child("points").get();
}

pub fn urgent(board: *Board, i: u32) u16 {
    return @intFromBool(board.at(i).child("flags").child("urgent").get());
}
