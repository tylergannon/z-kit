const zui_ui = @import("z_kit").native;
const zui_rt = @import("zui_rt");
const zui_g = @import("reactive_graph");
pub const State = struct { props: Props };
const Self = State;

const Child = @import("Child.zui");
pub const Row = struct { id: []const u8, title: []const u8 };
pub const Props = struct {
    full: Child.Props,
    selected: zui_g.RwSignal(bool),
    rows: zui_g.ReadSignal([]const Row),
    order: *usize,
    clicked: *bool,
    changed: *?[]const u8,
};
fn record(self: *Self, step: usize, value: anytype) @TypeOf(value) {
    self.props.order.* = self.props.order.* * 10 + step;
    return value;
}
fn on_click(self: *Self, next: bool) !void {
    self.props.clicked.* = next;
}
fn change(self: *Self, name: []const u8, next: bool) !void {
    self.props.changed.* = if (next) name else null;
}
const zui_Slot = zui_g.ArenaItem(zui_g.Arc(State));
fn zui_init(zui_owner: zui_g.Owner, zui_props: Props) !zui_Slot {
    return zui_rt.pinState(zui_owner, State{ .props = zui_props });
}
const zui_Effect = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node };
const zui_Capture_root_Child_2 = struct { state: zui_Slot };
const zui_Field_root_Child_2_on_click = @FieldType(Child.Props, "on_click");
const zui_Callback_root_Child_2_on_click = switch (@typeInfo(zui_Field_root_Child_2_on_click)) { .optional => |zui_opt| zui_opt.child, else => zui_Field_root_Child_2_on_click };
fn zui_call_root_Child_2_on_click(zui_ctx: zui_Capture_root_Child_2, event: zui_Callback_root_Child_2_on_click.Payload) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return error.Disposed).clone();
    defer zui_pin.deinit();
    try on_click(zui_pin.get(), event);
}
fn zui_Items_root_each_block_1_type() anyerror!type {
    const zui_pin: zui_g.Arc(State) = undefined;
    _ = &zui_pin;
    const props: Props = undefined;
    _ = &props;
    return @TypeOf(try zui_pin.get().props.rows.get() );
}
const zui_Items_root_each_block_1 = zui_Items_root_each_block_1_type() catch unreachable;
const zui_vec_root_each_block_1 = @typeInfo(zui_Items_root_each_block_1) == .@"struct" and @hasDecl(zui_Items_root_each_block_1, "store_vec");
const zui_Value_root_each_block_1 = if (zui_vec_root_each_block_1) zui_Items_root_each_block_1.Element else @import("std").meta.Elem(zui_Items_root_each_block_1);
const zui_Inputs_root_each_block_1 = struct {
    values: struct { row: zui_Value_root_each_block_1 },
    const zui_Values = @FieldType(@This(), "values");
    pub fn get(zui_self: @This(), comptime zui_name: []const u8) @FieldType(zui_Values, zui_name) {
        return @field(zui_self.values, zui_name);
    }
    pub fn enclosing(zui_self: @This(), comptime zui_T: type) zui_T {
        return zui_self;
    }
};
fn zui_Key_root_each_block_1_type() anyerror!type {
    const zui_pin: zui_g.Arc(State) = undefined;
    _ = &zui_pin;
    const props: Props = undefined;
    _ = &props;
    const zui_locals: zui_Inputs_root_each_block_1 = undefined;
    _ = &zui_locals;
    return @TypeOf(zui_locals.get("row").id);
}
const zui_Key_root_each_block_1 = zui_Key_root_each_block_1_type() catch unreachable;
const zui_Each_root_each_block_1 = zui_rt.EachBlock(if (zui_Key_root_each_block_1 == []u8) []const u8 else zui_Key_root_each_block_1, zui_Value_root_each_block_1);
fn zui_collect_root_each_block_1(zui_ctx: zui_Slot, zui_scratch: @import("std").mem.Allocator) anyerror![]const zui_Each_root_each_block_1.Entry {
    const zui_state = zui_ctx;
    const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    const zui_items = zui_collection: {
        break :zui_collection try zui_pin.get().props.rows.get() ;
    };
    const zui_values = if (comptime zui_vec_root_each_block_1) zui_items.slice() else zui_items;
    const zui_entries = try zui_scratch.alloc(zui_Each_root_each_block_1.Entry, zui_values.len);
    for (zui_values, zui_entries) |zui_item, *zui_entry| {
        const zui_locals = zui_Inputs_root_each_block_1{ .values = .{ .row = zui_item } };
        _ = &zui_locals;
        const zui_key = zui_locals.get("row").id;
        zui_entry.* = .{ .key = if (comptime zui_Key_root_each_block_1 == []const u8 or zui_Key_root_each_block_1 == []u8) try zui_scratch.dupe(u8, zui_key) else zui_key, .value = zui_item };
    }
    return zui_entries;
}
const zui_Row_root_each_block_1 = struct {
    values: struct { row: zui_g.ReadSignal(zui_Value_root_each_block_1) },
    const zui_Values = @FieldType(@This(), "values");
    pub fn get(zui_self: @This(), comptime zui_name: []const u8) @FieldType(zui_Values, zui_name) {
        return @field(zui_self.values, zui_name);
    }
    pub fn enclosing(zui_self: @This(), comptime zui_T: type) zui_T {
        return zui_self;
    }
};
const zui_Capture_root_each_block_1_row_Child_1 = struct { state: zui_Slot, locals: zui_Row_root_each_block_1 };
const zui_Field_root_each_block_1_row_Child_1_on_change = @FieldType(Child.Props, "on_change");
const zui_Callback_root_each_block_1_row_Child_1_on_change = switch (@typeInfo(zui_Field_root_each_block_1_row_Child_1_on_change)) { .optional => |zui_opt| zui_opt.child, else => zui_Field_root_each_block_1_row_Child_1_on_change };
fn zui_call_root_each_block_1_row_Child_1_on_change(zui_ctx: zui_Capture_root_each_block_1_row_Child_1, event: zui_Callback_root_each_block_1_row_Child_1_on_change.Payload) anyerror!void {
    const zui_pin = (zui_ctx.state.get() orelse return error.Disposed).clone();
    defer zui_pin.deinit();
    const zui_locals = zui_ctx.locals;
    _ = &zui_locals;
    const props = zui_pin.get().props;
    _ = &props;
    _ = &event;
    const title = (try zui_locals.enclosing(zui_Row_root_each_block_1).get("row").getUntracked()).title;
    return try change(zui_pin.get(), title, event);
}
const zui_Effect_text_root_each_block_1_row_Child_1_label_1_expr_1 = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node, locals: zui_Row_root_each_block_1 };
fn effect_text_root_each_block_1_row_Child_1_label_1_expr_1(zui_ctx: zui_Effect_text_root_each_block_1_row_Child_1_label_1_expr_1) anyerror!void {
    const zui_locals = zui_ctx.locals;
    _ = &zui_locals;
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    const title = (try zui_locals.enclosing(zui_Row_root_each_block_1).get("row").get()).title;
    try zui_ctx.doc.setText(zui_ctx.node, title);
}
fn zui_children_root_each_block_1_row_Child_1(zui_ctx: zui_Capture_root_each_block_1_row_Child_1, zui_at: zui_rt.Mount) anyerror!void {
    const zui_owner = zui_at.owner;
    const zui_doc = zui_at.doc;
    const zui_state = zui_ctx.state;
    if (zui_state.get() == null) return error.Disposed;
    const zui_locals = zui_ctx.locals;
    _ = &zui_locals;
    const zui_root_each_block_1_row_Child_1_label_1 = try zui_doc.createElement(.label);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_at.parent, .before = zui_at.before }).insert(zui_root_each_block_1_row_Child_1_label_1);
    try zui_doc.setAttribute(zui_root_each_block_1_row_Child_1_label_1, .id, "body");
    const zui_root_each_block_1_row_Child_1_label_1_expr_1 = try zui_doc.createText("");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_each_block_1_row_Child_1_label_1, .before = null }).insert(zui_root_each_block_1_row_Child_1_label_1_expr_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect_text_root_each_block_1_row_Child_1_label_1_expr_1{ .state = zui_state, .doc = zui_doc, .node = zui_root_each_block_1_row_Child_1_label_1_expr_1, .locals = zui_locals }, effect_text_root_each_block_1_row_Child_1_label_1_expr_1);
}
fn zui_row_root_each_block_1(zui_ctx: zui_Slot, zui_row: zui_Each_root_each_block_1.Row, zui_at: zui_rt.Mount) anyerror!void {
    const zui_state = zui_ctx;
    const zui_locals = zui_Row_root_each_block_1{ .values = .{ .row = zui_row.value } };
    _ = &zui_locals;
    const zui_owner = zui_at.owner;
    const zui_doc = zui_at.doc;
    _ = &zui_owner;
    _ = &zui_doc;
    _ = &zui_state;
    {
        const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
        defer zui_pin.deinit();
        const props = zui_pin.get().props;
        _ = &props;
        const zui_child = try zui_owner.child();
        errdefer zui_child.deinit();
        const defaults = zui_pin.get().props.full;
        const extras = .{ .children = defaults.children };
        const zui_const_root_each_block_1_row_on_click = defaults.on_click;
        const zui_Props = Child.Props;
        var zui_args: zui_Props = undefined;
        const zui_spread_0 = (try zui_locals.enclosing(zui_Row_root_each_block_1).get("row").get());
        if (comptime @typeInfo(@TypeOf(zui_spread_0)) != .@"struct") @compileError("spread requires a struct");
        inline for (@typeInfo(@TypeOf(zui_spread_0)).@"struct".field_names) |zui_field| {
            if (!@hasField(zui_Props, zui_field)) @compileError("spread field '" ++ zui_field ++ "' is not a prop of <Child>");
            @field(zui_args, zui_field) = @field(zui_spread_0, zui_field);
        }
        const zui_spread_1 = extras;
        if (comptime @typeInfo(@TypeOf(zui_spread_1)) != .@"struct") @compileError("spread requires a struct");
        inline for (@typeInfo(@TypeOf(zui_spread_1)).@"struct".field_names) |zui_field| {
            if (!@hasField(zui_Props, zui_field)) @compileError("spread field '" ++ zui_field ++ "' is not a prop of <Child>");
            @field(zui_args, zui_field) = @field(zui_spread_1, zui_field);
        }
        zui_args.selected = zui_pin.get().props.selected;
        zui_args.on_click = zui_const_root_each_block_1_row_on_click;
        zui_args.on_change = try zui_Callback_root_each_block_1_row_Child_1_on_change.init(zui_child, zui_Capture_root_each_block_1_row_Child_1{ .state = zui_state, .locals = zui_locals }, zui_call_root_each_block_1_row_Child_1_on_change);
        zui_args.children = try zui_rt.Snippet.init(zui_child, zui_Capture_root_each_block_1_row_Child_1{ .state = zui_state, .locals = zui_locals }, zui_children_root_each_block_1_row_Child_1);
        if (zui_rt.finishProps(zui_Props, &zui_args, &.{ @TypeOf(zui_spread_0), @TypeOf(zui_spread_1), @TypeOf(.{ .selected = {}, .on_click = {}, .on_change = {}, .children = {}, }) })) |zui_missing|
            @compileError("missing props on <Child> '" ++ zui_missing ++ "'");
        try Child.mount(zui_child, zui_doc, zui_at.parent, zui_at.before, zui_args);
    }
}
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
        const zui_spread_0 = zui_pin.get().props.full;
        if (comptime @typeInfo(@TypeOf(zui_spread_0)) != .@"struct") @compileError("spread requires a struct");
        inline for (@typeInfo(@TypeOf(zui_spread_0)).@"struct".field_names) |zui_field| {
            if (!@hasField(zui_Props, zui_field)) @compileError("spread field '" ++ zui_field ++ "' is not a prop of <Child>");
            @field(zui_args, zui_field) = @field(zui_spread_0, zui_field);
        }
        if (zui_rt.finishProps(zui_Props, &zui_args, &.{ @TypeOf(zui_spread_0), @TypeOf(.{ }) })) |zui_missing|
            @compileError("missing props on <Child> '" ++ zui_missing ++ "'");
        try Child.mount(zui_child, zui_doc, zui_fragment, null, zui_args);
    }
    {
        const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
        defer zui_pin.deinit();
        const props = zui_pin.get().props;
        _ = &props;
        const zui_child = try zui_owner.child();
        errdefer zui_child.deinit();
        const target = zui_pin.get().props.selected;
        const zui_Props = Child.Props;
        var zui_args: zui_Props = undefined;
        const zui_spread_0 = record(zui_pin.get(), 1, zui_pin.get().props.full);
        if (comptime @typeInfo(@TypeOf(zui_spread_0)) != .@"struct") @compileError("spread requires a struct");
        inline for (@typeInfo(@TypeOf(zui_spread_0)).@"struct".field_names) |zui_field| {
            if (!@hasField(zui_Props, zui_field)) @compileError("spread field '" ++ zui_field ++ "' is not a prop of <Child>");
            @field(zui_args, zui_field) = @field(zui_spread_0, zui_field);
        }
        zui_args.id = record(zui_pin.get(), 2, "mixed");
        zui_args.under_title = true;
        zui_args.selected = target;
        zui_args.on_click = try zui_Callback_root_Child_2_on_click.init(zui_child, zui_Capture_root_Child_2{ .state = zui_state }, zui_call_root_Child_2_on_click);
        if (zui_rt.finishProps(zui_Props, &zui_args, &.{ @TypeOf(zui_spread_0), @TypeOf(.{ .id = {}, .under_title = {}, .selected = {}, .on_click = {}, }) })) |zui_missing|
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
        const zui_Props = Child.Props;
        var zui_args: zui_Props = undefined;
        const zui_spread_0 = record(zui_pin.get(), 3, .{ .id = "partial", .title = "first" });
        if (comptime @typeInfo(@TypeOf(zui_spread_0)) != .@"struct") @compileError("spread requires a struct");
        inline for (@typeInfo(@TypeOf(zui_spread_0)).@"struct".field_names) |zui_field| {
            if (!@hasField(zui_Props, zui_field)) @compileError("spread field '" ++ zui_field ++ "' is not a prop of <Child>");
            @field(zui_args, zui_field) = @field(zui_spread_0, zui_field);
        }
        zui_args.selected = zui_pin.get().props.selected;
        zui_args.title = record(zui_pin.get(), 4, "middle");
        const zui_spread_1 = record(zui_pin.get(), 5, .{ .title = "last", .on_click = zui_pin.get().props.full.on_click });
        if (comptime @typeInfo(@TypeOf(zui_spread_1)) != .@"struct") @compileError("spread requires a struct");
        if (comptime @hasField(@TypeOf(zui_spread_1), "selected")) @compileError("spread overrides 'bind:selected'");
        inline for (@typeInfo(@TypeOf(zui_spread_1)).@"struct".field_names) |zui_field| {
            if (!@hasField(zui_Props, zui_field)) @compileError("spread field '" ++ zui_field ++ "' is not a prop of <Child>");
            @field(zui_args, zui_field) = @field(zui_spread_1, zui_field);
        }
        if (zui_rt.finishProps(zui_Props, &zui_args, &.{ @TypeOf(zui_spread_0), @TypeOf(zui_spread_1), @TypeOf(.{ .selected = {}, .title = {}, }) })) |zui_missing|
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
    try zui_Each_root_each_block_1.mount(.{ .owner = zui_owner, .doc = zui_doc, .parent = zui_fragment, .before = null }, zui_state, zui_collect_root_each_block_1, zui_row_root_each_block_1, null);
    try zui_doc.insert(zui_parent, zui_fragment, zui_before);
}
