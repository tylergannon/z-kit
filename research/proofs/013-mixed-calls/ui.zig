// Ordinary Zig control build. The source transformer recognizes the declaration.
pub fn State(comptime T: type) type {
    return T;
}
