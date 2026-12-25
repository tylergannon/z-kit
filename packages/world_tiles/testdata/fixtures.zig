//! Recorded OpenFreeMap tiles for offline tests.
pub fn bytes(comptime file: []const u8) []const u8 {
    return @embedFile(file);
}
