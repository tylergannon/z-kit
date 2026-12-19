//! Generated generic functions see either a raw pointer or 011's tracked
//! reference. All representation decisions here are made at compile time.

pub fn check(comptime Expected: type, comptime P: type) void {
    if (P == *Expected) return;
    if (@typeInfo(P) != .@"struct" or !@hasDecl(P, "get") or
        @TypeOf(@as(P, undefined).get()) != Expected)
        @compileError("incompatible helper target");
}

fn Child(comptime P: type, comptime name: []const u8) type {
    return switch (@typeInfo(P)) {
        .pointer => |p| *@FieldType(p.child, name),
        else => @TypeOf(@as(P, undefined).child(name)),
    };
}
pub inline fn field(p: anytype, comptime name: []const u8) Child(@TypeOf(p), name) {
    if (comptime @typeInfo(@TypeOf(p)) == .pointer) return &@field(p.*, name);
    return p.child(name);
}
fn Value(comptime P: type) type {
    return switch (@typeInfo(P)) {
        .pointer => |p| p.child,
        else => @TypeOf(@as(P, undefined).get()),
    };
}
pub inline fn read(p: anytype) Value(@TypeOf(p)) {
    if (comptime @typeInfo(@TypeOf(p)) == .pointer) return p.*;
    return p.get();
}
pub inline fn write(p: anytype, value: Value(@TypeOf(p))) void {
    if (comptime @typeInfo(@TypeOf(p)) == .pointer) {
        p.* = value;
    } else {
        p.set(value);
    }
}
