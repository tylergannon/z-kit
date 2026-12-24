//! Adapt visitors that are either fallible or infallible without nesting errors.
pub fn Payload(comptime f: anytype) type {
    const R = @typeInfo(@TypeOf(f)).@"fn".return_type.?;
    return switch (@typeInfo(R)) {
        .error_union => |eu| eu.payload,
        else => R,
    };
}

pub fn call(comptime f: anytype, args: anytype) anyerror!Payload(f) {
    return @call(.auto, f, args);
}
