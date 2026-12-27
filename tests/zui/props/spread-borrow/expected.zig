const zui_ui = @import("z_kit").native;
const zui_rt = @import("zui_rt");
const zui_g = @import("reactive_graph");
pub const State = struct { props: Props };
const Self = State;

const Child = @import("Child.zui");
pub const Props = struct {
    data: [4]u8 = "Home".*,
    address: usize = 0,
};
pub fn init(self: *Self, _: zui_g.Owner) !void {
    self.props.address = @intFromPtr(&self.props.data);
}
const zui_Slot = zui_g.ArenaItem(zui_g.Arc(State));
fn zui_init(zui_owner: zui_g.Owner, zui_props: Props) !zui_Slot {
    const zui_slot = try zui_rt.pinState(zui_owner, State{ .props = zui_props });
    const zui_pin = zui_slot.get().?.clone();
    defer zui_pin.deinit();
    try init(zui_pin.get(), zui_owner);
    if (!zui_owner.isActive()) return error.Disposed;
    return zui_slot;
}
const zui_Effect = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node };
pub fn mount(zui_owner: zui_g.Owner, zui_doc: *zui_ui.Document, zui_parent: zui_ui.Node, zui_before: ?zui_ui.Node, zui_props: Props) anyerror!void {
    var zui_stage: ?zui_ui.Node = null;
    defer if (zui_stage) |zui_node| zui_doc.discardTree(zui_node);
    errdefer zui_owner.deinit();
    const zui_fragment = try zui_doc.createFragment();
    zui_stage = zui_fragment;
    const zui_state = try zui_init(zui_owner, zui_props);
    _ = &zui_state;
    {
        const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
        defer zui_pin.deinit();
        const props = zui_pin.get().props;
        _ = &props;
        const zui_child = try zui_owner.child();
        errdefer zui_child.deinit();
        const zui_Props = Child.Props;
        var zui_args: zui_Props = undefined;
        const zui_spread_0 = zui_pin.get().props;
        if (comptime @typeInfo(@TypeOf(zui_spread_0)) != .@"struct") @compileError("spread requires a struct");
        inline for (@typeInfo(@TypeOf(zui_spread_0)).@"struct".field_names) |zui_field| {
            if (!@hasField(zui_Props, zui_field)) @compileError("spread field '" ++ zui_field ++ "' is not a prop of <Child>");
            @field(zui_args, zui_field) = @field(zui_spread_0, zui_field);
        }
        const zui_spread_1 = .{ .title = zui_pin.get().props.data[0..] };
        if (comptime @typeInfo(@TypeOf(zui_spread_1)) != .@"struct") @compileError("spread requires a struct");
        inline for (@typeInfo(@TypeOf(zui_spread_1)).@"struct".field_names) |zui_field| {
            if (!@hasField(zui_Props, zui_field)) @compileError("spread field '" ++ zui_field ++ "' is not a prop of <Child>");
            @field(zui_args, zui_field) = @field(zui_spread_1, zui_field);
        }
        zui_args.explicit = zui_pin.get().props.data[0..];
        zui_args.selected = .{ .bytes = &zui_pin.get().props.data };
        if (zui_rt.finishProps(zui_Props, &zui_args, &.{ @TypeOf(zui_spread_0), @TypeOf(zui_spread_1), @TypeOf(.{ .explicit = {}, .selected = {}, }) })) |zui_missing|
            @compileError("missing props on <Child> '" ++ zui_missing ++ "'");
        comptime {
            const zui_T = @TypeOf(zui_args.selected);
            if (@typeInfo(zui_T) != .@"struct" or !@hasDecl(zui_T, "get") or !@hasDecl(zui_T, "set"))
                @compileError("bind: requires a writable handle");
            const zui_V = @typeInfo(@typeInfo(@TypeOf(zui_T.get)).@"fn".return_type.?).error_union.payload;
            if (zui_T == zui_g.ReadSignal(zui_V) or zui_T == zui_g.Memo(zui_V) or
                zui_T == zui_g.ArcReadSignal(zui_V) or zui_T == zui_g.ArcMemo(zui_V))
                @compileError("bind: requires a writable handle");
        }
        try Child.mount(zui_child, zui_doc, zui_fragment, null, zui_args);
    }
    {
        const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
        defer zui_pin.deinit();
        const props = zui_pin.get().props;
        _ = &props;
        const zui_child = try zui_owner.child();
        errdefer zui_child.deinit();
        const zui_args = Child.Props{
            .data = zui_pin.get().props.data,
            .address = zui_pin.get().props.address,
            .title = zui_pin.get().props.data[0..],
            .explicit = zui_pin.get().props.data[0..],
            .selected = .{ .bytes = &zui_pin.get().props.data },
        };
        comptime {
            const zui_T = @TypeOf(zui_args.selected);
            if (@typeInfo(zui_T) != .@"struct" or !@hasDecl(zui_T, "get") or !@hasDecl(zui_T, "set"))
                @compileError("bind: requires a writable handle");
            const zui_V = @typeInfo(@typeInfo(@TypeOf(zui_T.get)).@"fn".return_type.?).error_union.payload;
            if (zui_T == zui_g.ReadSignal(zui_V) or zui_T == zui_g.Memo(zui_V) or
                zui_T == zui_g.ArcReadSignal(zui_V) or zui_T == zui_g.ArcMemo(zui_V))
                @compileError("bind: requires a writable handle");
        }
        try Child.mount(zui_child, zui_doc, zui_fragment, null, zui_args);
    }
    try zui_doc.insert(zui_parent, zui_fragment, zui_before);
}
