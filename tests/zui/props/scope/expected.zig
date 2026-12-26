const zui_ui = @import("z_kit").native;
const zui_rt = @import("zui_rt");
const zui_g = @import("reactive_graph");
pub const State = struct {
    props: Props,
    name: []const u8 = "state",
    optional: ?[]const u8 = null,
};
const Self = State;

pub const Props = struct { title: []const u8 = "prop" };
const Label = struct { name: []const u8 };


fn caption(self: *Self, text: []const u8) []const u8 {
        return if (self.optional != null) text else "missing";
    }
pub fn init(self: *Self, _: zui_g.Owner) !void {
        self.optional = self.props.title;
    }
fn identity(text: []const u8) []const u8 { return text; }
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
fn effect_text_root_column_1_label_1_expr_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setText(zui_ctx.node, name: {
        const name = Label{ .name = zui_pin.get().name };
        const tag: enum { name, title } = .name;
        break :name if (tag == .name) name.name else "name";
    });
}
fn effect_text_root_column_1_label_2_expr_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setText(zui_ctx.node, if (zui_pin.get().optional) |name| caption(zui_pin.get(), identity(name)) else zui_pin.get().name);
}
fn effect_text_root_column_1_label_3_expr_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setText(zui_ctx.node, zui_pin.get().props.title);
}
fn effect_text_root_column_1_label_4_expr_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setText(zui_ctx.node, zui_pin.get().@"name");
}
fn effect_text_root_column_1_label_5_expr_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setText(zui_ctx.node, block: {
        const @"name", const title = .{ zui_pin.get().props.title, zui_pin.get().name };
        break :block if (name.len == 4) title else name;
    });
}
fn effect_text_root_column_1_label_6_expr_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setText(zui_ctx.node, struct {
        fn get(name: []const u8) []const u8 { return name; }
    }.get(zui_pin.get().props.title));
}
fn effect_text_root_column_1_label_7_expr_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setText(zui_ctx.node, for ([_][]const u8{zui_pin.get().props.title}, 0..) |name, title| {
        if (title == 0) break name;
    } else zui_pin.get().name);
}
fn effect_text_root_column_1_label_8_expr_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setText(zui_ctx.node, switch (union(enum) { name: []const u8, none }{ .name = zui_pin.get().props.title }) {
        .none => zui_pin.get().name,
        .name => |name| name,
    });
}
fn effect_text_root_column_1_label_9_expr_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setText(zui_ctx.node, @as(error{Missing}![]const u8, error.Missing) catch |title|
        if (title == error.Missing) zui_pin.get().name else "title");
}
fn effect_text_root_column_1_label_10_expr_1(zui_ctx: zui_Effect) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setText(zui_ctx.node, block: {
        var left = zui_pin.get().optional;
        break :block while (left) |name| : (left = if (name.len != 0) null else left) {
            if (name.len == 0) break name;
        } else zui_pin.get().name;
    });
}
pub fn mount(zui_owner: zui_g.Owner, zui_doc: *zui_ui.Document, zui_parent: zui_ui.Node, zui_before: ?zui_ui.Node, zui_props: Props) anyerror!void {
    var zui_stage: ?zui_ui.Node = null;
    defer if (zui_stage) |zui_node| zui_doc.discardTree(zui_node);
    errdefer zui_owner.deinit();
    const zui_fragment = try zui_doc.createFragment();
    zui_stage = zui_fragment;
    const zui_state = try zui_init(zui_owner, zui_props);
    _ = &zui_state;
    const zui_root_column_1 = try zui_doc.createElement(.column);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_fragment, .before = null }).insert(zui_root_column_1);
    const zui_root_column_1_label_1 = try zui_doc.createElement(.label);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1, .before = null }).insert(zui_root_column_1_label_1);
    const zui_root_column_1_label_1_expr_1 = try zui_doc.createText("");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_label_1, .before = null }).insert(zui_root_column_1_label_1_expr_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_column_1_label_1_expr_1 }, effect_text_root_column_1_label_1_expr_1);
    const zui_root_column_1_label_2 = try zui_doc.createElement(.label);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1, .before = null }).insert(zui_root_column_1_label_2);
    const zui_root_column_1_label_2_expr_1 = try zui_doc.createText("");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_label_2, .before = null }).insert(zui_root_column_1_label_2_expr_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_column_1_label_2_expr_1 }, effect_text_root_column_1_label_2_expr_1);
    const zui_root_column_1_label_3 = try zui_doc.createElement(.label);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1, .before = null }).insert(zui_root_column_1_label_3);
    const zui_root_column_1_label_3_expr_1 = try zui_doc.createText("");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_label_3, .before = null }).insert(zui_root_column_1_label_3_expr_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_column_1_label_3_expr_1 }, effect_text_root_column_1_label_3_expr_1);
    const zui_root_column_1_label_4 = try zui_doc.createElement(.label);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1, .before = null }).insert(zui_root_column_1_label_4);
    const zui_root_column_1_label_4_expr_1 = try zui_doc.createText("");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_label_4, .before = null }).insert(zui_root_column_1_label_4_expr_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_column_1_label_4_expr_1 }, effect_text_root_column_1_label_4_expr_1);
    const zui_root_column_1_label_5 = try zui_doc.createElement(.label);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1, .before = null }).insert(zui_root_column_1_label_5);
    const zui_root_column_1_label_5_expr_1 = try zui_doc.createText("");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_label_5, .before = null }).insert(zui_root_column_1_label_5_expr_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_column_1_label_5_expr_1 }, effect_text_root_column_1_label_5_expr_1);
    const zui_root_column_1_label_6 = try zui_doc.createElement(.label);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1, .before = null }).insert(zui_root_column_1_label_6);
    const zui_root_column_1_label_6_expr_1 = try zui_doc.createText("");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_label_6, .before = null }).insert(zui_root_column_1_label_6_expr_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_column_1_label_6_expr_1 }, effect_text_root_column_1_label_6_expr_1);
    const zui_root_column_1_label_7 = try zui_doc.createElement(.label);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1, .before = null }).insert(zui_root_column_1_label_7);
    const zui_root_column_1_label_7_expr_1 = try zui_doc.createText("");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_label_7, .before = null }).insert(zui_root_column_1_label_7_expr_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_column_1_label_7_expr_1 }, effect_text_root_column_1_label_7_expr_1);
    const zui_root_column_1_label_8 = try zui_doc.createElement(.label);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1, .before = null }).insert(zui_root_column_1_label_8);
    const zui_root_column_1_label_8_expr_1 = try zui_doc.createText("");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_label_8, .before = null }).insert(zui_root_column_1_label_8_expr_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_column_1_label_8_expr_1 }, effect_text_root_column_1_label_8_expr_1);
    const zui_root_column_1_label_9 = try zui_doc.createElement(.label);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1, .before = null }).insert(zui_root_column_1_label_9);
    const zui_root_column_1_label_9_expr_1 = try zui_doc.createText("");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_label_9, .before = null }).insert(zui_root_column_1_label_9_expr_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_column_1_label_9_expr_1 }, effect_text_root_column_1_label_9_expr_1);
    const zui_root_column_1_label_10 = try zui_doc.createElement(.label);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1, .before = null }).insert(zui_root_column_1_label_10);
    const zui_root_column_1_label_10_expr_1 = try zui_doc.createText("");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_column_1_label_10, .before = null }).insert(zui_root_column_1_label_10_expr_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect{ .state = zui_state, .doc = zui_doc, .node = zui_root_column_1_label_10_expr_1 }, effect_text_root_column_1_label_10_expr_1);
    try zui_doc.insert(zui_parent, zui_fragment, zui_before);
}
