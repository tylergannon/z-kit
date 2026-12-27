const zui_ui = @import("z_kit").native;
const zui_rt = @import("zui_rt");
const zui_g = @import("reactive_graph");
pub const State = struct { props: Props };
const Self = State;

const g = @import("reactive_graph");
pub const Props = struct {
    adapter: Adapter,
    expected: *usize,
};
pub const Adapter = struct {
    amount: g.RwSignal(f64),
    actual: *usize,

    pub fn get(self: *const @This()) !f64 {
        self.actual.* = @intFromPtr(self);
        return self.amount.get();
    }

    pub fn getUntracked(self: *const @This()) !f64 {
        return self.amount.getUntracked();
    }

    pub fn set(self: *const @This(), value: f64) !void {
        try self.amount.set(value);
    }
};
fn init(self: *Self, _: g.Owner) !void {
    self.props.expected.* = @intFromPtr(&self.props.adapter);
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
    const zui_root_number_1 = try zui_doc.createElement(.number);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_fragment, .before = null }).insert(zui_root_number_1);
    {
        const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
        defer zui_pin.deinit();
        const props = zui_pin.get().props;
        _ = &props;
        const zui_target = &zui_pin.get().props.adapter;
        if (comptime zui_rt.scalarBindError(@TypeOf(zui_target), .amount)) |zui_message| @compileError(zui_message);
        try zui_rt.bindAmount(zui_owner, zui_doc, zui_root_number_1, zui_target);
    }
    try zui_doc.insert(zui_parent, zui_fragment, zui_before);
}
