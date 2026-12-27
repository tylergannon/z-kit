const zui_ui = @import("z_kit").native;
const zui_rt = @import("zui_rt");
const zui_g = @import("reactive_graph");
pub const State = struct {
    props: Props,
    buffer: [48]u8 = undefined,
};
const Self = State;

const std = @import("std");
const g = @import("reactive_graph");
pub const Row = struct { id: []const u8, title: []const u8 };
pub const Props = struct {
    size: g.ReadSignal(u32),
    prefix: [5]u8 = "Using".*,
    rows: g.ReadSignal([]const Row),
    selected: *?Selection,
};
pub const Selection = struct { title: []const u8, index: usize, size: u32 };


fn usage(self: *Self, prefix: []const u8) ![]const u8 {
    if (std.mem.eql(u8, prefix, "Using") and prefix.ptr != self.props.prefix[0..].ptr)
        return error.UnpinnedProps;
    return std.fmt.bufPrint(&self.buffer, "{s} {d} KB", .{ prefix, try self.props.size.get() });
}
fn select(self: *Self, title: []const u8, index: usize, size: u32) !void {
    self.props.selected.* = .{ .title = title, .index = index, .size = size };
}
const zui_Slot = zui_g.ArenaItem(zui_g.Arc(State));
fn zui_init(zui_owner: zui_g.Owner, zui_props: Props) !zui_Slot {
    return zui_rt.pinState(zui_owner, State{ .props = zui_props });
}
const zui_Effect = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node };
fn zui_snippet_caption(comptime zui_Call_root_snippet_1: type) type {
    return struct {
const zui_Params_root_snippet_1 = struct {
    values: zui_Call.zui_Context,
    const zui_Call = zui_Call_root_snippet_1;
    const zui_names = .{ .id = 0, .words = 1, .size = 2, .limit = 3, };
    fn zui_Arg(comptime zui_i: usize) type {
        const zui_fields = @typeInfo(zui_Call.zui_Args).@"struct";
        const zui_static = zui_fields.field_attrs[zui_i].@"comptime";
        const zui_Value = zui_fields.field_types[zui_i];
        return struct {
            ctx: if (zui_static) void else zui_Call.zui_Context,
            fn init(zui_ctx: zui_Call.zui_Context) @This() {
                return .{ .ctx = if (comptime zui_static) {} else zui_ctx };
            }
            pub fn get(zui_arg: @This()) anyerror!zui_Value {
                if (comptime zui_static) return @as(zui_Call.zui_Args, undefined)[zui_i];
                return (try zui_Call.zui_eval(zui_arg.ctx))[zui_i];
            }
            pub fn getUntracked(zui_arg: @This()) anyerror!zui_Value {
                if (comptime zui_static) return zui_arg.get();
                const zui_runtime = zui_arg.ctx.state.rt;
                const zui_observer = zui_runtime.observer;
                zui_runtime.observer = null;
                defer zui_runtime.observer = zui_observer;
                return zui_arg.get();
            }
        };
    }
    pub fn get(zui_self: @This(), comptime zui_name: []const u8) zui_Arg(@field(zui_names, zui_name)) {
        return zui_Arg(@field(zui_names, zui_name)).init(zui_self.values);
    }
    pub fn enclosing(zui_self: @This(), comptime zui_T: type) zui_T {
        return zui_self;
    }
};
const zui_Effect_id_root_snippet_1_label_1 = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node, locals: zui_Params_root_snippet_1 };
fn effect_id_root_snippet_1_label_1(zui_ctx: zui_Effect_id_root_snippet_1_label_1) anyerror!void {
    const zui_locals = zui_ctx.locals;
    _ = &zui_locals;
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setAttribute(zui_ctx.node, .id, (try zui_locals.get("id").get()));
}
const zui_Effect_class_root_snippet_1_label_1 = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node, locals: zui_Params_root_snippet_1 };
fn effect_class_root_snippet_1_label_1(zui_ctx: zui_Effect_class_root_snippet_1_label_1) anyerror!void {
    const zui_locals = zui_ctx.locals;
    _ = &zui_locals;
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_rt.setClasses(zui_ctx.doc, zui_ctx.node, "", &.{
        .{ .name = "full", .enabled = (try zui_locals.get("size").get()) >= (try zui_locals.get("limit").get()) },
    });
}
const zui_Effect_text_root_snippet_1_label_1_expr_1 = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node, locals: zui_Params_root_snippet_1 };
fn effect_text_root_snippet_1_label_1_expr_1(zui_ctx: zui_Effect_text_root_snippet_1_label_1_expr_1) anyerror!void {
    const zui_locals = zui_ctx.locals;
    _ = &zui_locals;
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setText(zui_ctx.node, (try zui_locals.get("words").get()));
}
fn run(zui_ctx: zui_Call_root_snippet_1.zui_Context, zui_at: zui_rt.Mount) anyerror!void {
    if (@typeInfo(zui_Call_root_snippet_1.zui_Args).@"struct".field_types.len != 4) @compileError("expected 4 snippet arguments");
    const zui_state = zui_ctx.state;
    const zui_owner = zui_at.owner;
    const zui_doc = zui_at.doc;
    _ = &zui_owner;
    _ = &zui_doc;
    _ = &zui_state;
    const zui_locals = zui_Params_root_snippet_1{ .values = zui_ctx };
    _ = &zui_locals;
    const zui_root_snippet_1_label_1 = try zui_doc.createElement(.label);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_at.parent, .before = zui_at.before }).insert(zui_root_snippet_1_label_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect_id_root_snippet_1_label_1{ .state = zui_state, .doc = zui_doc, .node = zui_root_snippet_1_label_1, .locals = zui_locals }, effect_id_root_snippet_1_label_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect_class_root_snippet_1_label_1{ .state = zui_state, .doc = zui_doc, .node = zui_root_snippet_1_label_1, .locals = zui_locals }, effect_class_root_snippet_1_label_1);
    const zui_root_snippet_1_label_1_expr_1 = try zui_doc.createText("");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_snippet_1_label_1, .before = null }).insert(zui_root_snippet_1_label_1_expr_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect_text_root_snippet_1_label_1_expr_1{ .state = zui_state, .doc = zui_doc, .node = zui_root_snippet_1_label_1_expr_1, .locals = zui_locals }, effect_text_root_snippet_1_label_1_expr_1);
}
    };
}
fn zui_Thunk_root_render_1(comptime zui_Result: type) type {
    return struct {
    const zui_Args = zui_Result;
    const zui_Context = struct { state: zui_Slot };
    const zui_eval = zui_args_root_render_1;
    fn zui_args_root_render_1(zui_ctx: zui_Context) anyerror!zui_Args {
    const zui_state = zui_ctx.state;
    const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
    defer zui_pin.deinit();
    return .{ "usage", try usage(zui_pin.get(), zui_pin.get().props.prefix[0..]), try zui_pin.get().props.size.get(), 10 };
    }
    };
}
fn zui_Thunk_root_render_2(comptime zui_Result: type) type {
    return struct {
    const zui_Args = zui_Result;
    const zui_Context = struct { state: zui_Slot };
    const zui_eval = zui_args_root_render_2;
    fn zui_args_root_render_2(zui_ctx: zui_Context) anyerror!zui_Args {
    const zui_state = zui_ctx.state;
    const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
    defer zui_pin.deinit();
    return .{ "cache", try usage(zui_pin.get(), "Cache"), try zui_pin.get().props.size.get(), 20 };
    }
    };
}
fn zui_snippet_entry(comptime zui_Call_root_snippet_2: type) type {
    return struct {
const zui_Params_root_snippet_2 = struct {
    values: zui_Call.zui_Context,
    const zui_Call = zui_Call_root_snippet_2;
    const zui_names = .{ .id = 0, .title = 1, .index = 2, .bytes = 3, };
    fn zui_Arg(comptime zui_i: usize) type {
        const zui_fields = @typeInfo(zui_Call.zui_Args).@"struct";
        const zui_static = zui_fields.field_attrs[zui_i].@"comptime";
        const zui_Value = zui_fields.field_types[zui_i];
        return struct {
            ctx: if (zui_static) void else zui_Call.zui_Context,
            fn init(zui_ctx: zui_Call.zui_Context) @This() {
                return .{ .ctx = if (comptime zui_static) {} else zui_ctx };
            }
            pub fn get(zui_arg: @This()) anyerror!zui_Value {
                if (comptime zui_static) return @as(zui_Call.zui_Args, undefined)[zui_i];
                return (try zui_Call.zui_eval(zui_arg.ctx))[zui_i];
            }
            pub fn getUntracked(zui_arg: @This()) anyerror!zui_Value {
                if (comptime zui_static) return zui_arg.get();
                const zui_runtime = zui_arg.ctx.state.rt;
                const zui_observer = zui_runtime.observer;
                zui_runtime.observer = null;
                defer zui_runtime.observer = zui_observer;
                return zui_arg.get();
            }
        };
    }
    pub fn get(zui_self: @This(), comptime zui_name: []const u8) zui_Arg(@field(zui_names, zui_name)) {
        return zui_Arg(@field(zui_names, zui_name)).init(zui_self.values);
    }
    pub fn enclosing(zui_self: @This(), comptime zui_T: type) zui_T {
        return zui_self;
    }
};
const zui_Effect_id_root_snippet_2_button_1 = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node, locals: zui_Params_root_snippet_2 };
fn effect_id_root_snippet_2_button_1(zui_ctx: zui_Effect_id_root_snippet_2_button_1) anyerror!void {
    const zui_locals = zui_ctx.locals;
    _ = &zui_locals;
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setAttribute(zui_ctx.node, .id, (try zui_locals.get("id").get()));
}
fn zui_onclick_root_snippet_2_button_1(comptime zui_Context: type) type {
    return struct {
        fn call(zui_capture: zui_Context, _: *zui_ui.Document, zui_event: zui_ui.Event) anyerror!void {
            const zui_state = zui_capture.state;
            const zui_pin = (zui_state.get() orelse return).clone();
            defer zui_pin.deinit();
            const props = zui_pin.get().props;
            _ = &props;
            const event = zui_event;
            _ = &event;
            const zui_local_0 = zui_capture.v0.getUntracked() catch |zui_err| switch (@as(anyerror, zui_err)) { error.Absent, error.Disposed => return, else => return zui_err };
            const zui_local_1 = zui_capture.v1.getUntracked() catch |zui_err| switch (@as(anyerror, zui_err)) { error.Absent, error.Disposed => return, else => return zui_err };
            const zui_local_2 = zui_capture.v2.getUntracked() catch |zui_err| switch (@as(anyerror, zui_err)) { error.Absent, error.Disposed => return, else => return zui_err };
            return try select(zui_pin.get(), zui_local_0, zui_local_1, zui_local_2);
        }
    };
}
const zui_Effect_text_root_snippet_2_button_1_expr_1 = struct { state: zui_Slot, doc: *zui_ui.Document, node: zui_ui.Node, locals: zui_Params_root_snippet_2 };
fn effect_text_root_snippet_2_button_1_expr_1(zui_ctx: zui_Effect_text_root_snippet_2_button_1_expr_1) anyerror!void {
    const zui_locals = zui_ctx.locals;
    _ = &zui_locals;
    const zui_pin = (zui_ctx.state.get() orelse return).clone();
    defer zui_pin.deinit();
    const props = zui_pin.get().props;
    _ = &props;
    try zui_ctx.doc.setText(zui_ctx.node, (try zui_locals.get("title").get()));
}
fn run(zui_ctx: zui_Call_root_snippet_2.zui_Context, zui_at: zui_rt.Mount) anyerror!void {
    if (@typeInfo(zui_Call_root_snippet_2.zui_Args).@"struct".field_types.len != 4) @compileError("expected 4 snippet arguments");
    const zui_state = zui_ctx.state;
    const zui_owner = zui_at.owner;
    const zui_doc = zui_at.doc;
    _ = &zui_owner;
    _ = &zui_doc;
    _ = &zui_state;
    const zui_locals = zui_Params_root_snippet_2{ .values = zui_ctx };
    _ = &zui_locals;
    const zui_root_snippet_2_button_1 = try zui_doc.createElement(.button);
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_at.parent, .before = zui_at.before }).insert(zui_root_snippet_2_button_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect_id_root_snippet_2_button_1{ .state = zui_state, .doc = zui_doc, .node = zui_root_snippet_2_button_1, .locals = zui_locals }, effect_id_root_snippet_2_button_1);
    {
        const zui_capture = .{ .state = zui_state, .v0 = zui_locals.get("title"), .v1 = zui_locals.get("index"), .v2 = zui_locals.get("bytes") };
        try zui_rt.listen(zui_owner, zui_doc, zui_root_snippet_2_button_1, .click, zui_capture, zui_onclick_root_snippet_2_button_1(@TypeOf(zui_capture)).call);
    }
    const zui_root_snippet_2_button_1_expr_1 = try zui_doc.createText("");
    try (zui_rt.Mount{ .owner = zui_owner, .doc = zui_doc, .parent = zui_root_snippet_2_button_1, .before = null }).insert(zui_root_snippet_2_button_1_expr_1);
    _ = try zui_g.RenderEffect.new(zui_owner, zui_Effect_text_root_snippet_2_button_1_expr_1{ .state = zui_state, .doc = zui_doc, .node = zui_root_snippet_2_button_1_expr_1, .locals = zui_locals }, effect_text_root_snippet_2_button_1_expr_1);
}
    };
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
    values: struct { row: zui_Value_root_each_block_1, i: usize },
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
    for (zui_values, zui_entries, 0..) |zui_item, *zui_entry, zui_index| {
        const zui_locals = zui_Inputs_root_each_block_1{ .values = .{ .row = zui_item, .i = zui_index } };
        _ = &zui_locals;
        const zui_key = zui_locals.get("row").id;
        zui_entry.* = .{ .key = if (comptime zui_Key_root_each_block_1 == []const u8 or zui_Key_root_each_block_1 == []u8) try zui_scratch.dupe(u8, zui_key) else zui_key, .value = zui_item };
    }
    return zui_entries;
}
const zui_Row_root_each_block_1 = struct {
    values: struct { row: zui_g.ReadSignal(zui_Value_root_each_block_1), i: zui_g.ReadSignal(usize) },
    const zui_Values = @FieldType(@This(), "values");
    pub fn get(zui_self: @This(), comptime zui_name: []const u8) @FieldType(zui_Values, zui_name) {
        return @field(zui_self.values, zui_name);
    }
    pub fn enclosing(zui_self: @This(), comptime zui_T: type) zui_T {
        return zui_self;
    }
};
fn zui_snippet_item(comptime zui_Call_root_each_block_1_row_snippet_1: type) type {
    return struct {
const zui_Params_root_each_block_1_row_snippet_1 = struct {
    outer: zui_Row_root_each_block_1,
    values: zui_Call.zui_Context,
    const zui_Call = zui_Call_root_each_block_1_row_snippet_1;
    const zui_names = .{ .title = 0, };
    fn zui_Arg(comptime zui_i: usize) type {
        const zui_fields = @typeInfo(zui_Call.zui_Args).@"struct";
        const zui_static = zui_fields.field_attrs[zui_i].@"comptime";
        const zui_Value = zui_fields.field_types[zui_i];
        return struct {
            ctx: if (zui_static) void else zui_Call.zui_Context,
            fn init(zui_ctx: zui_Call.zui_Context) @This() {
                return .{ .ctx = if (comptime zui_static) {} else zui_ctx };
            }
            pub fn get(zui_arg: @This()) anyerror!zui_Value {
                if (comptime zui_static) return @as(zui_Call.zui_Args, undefined)[zui_i];
                return (try zui_Call.zui_eval(zui_arg.ctx))[zui_i];
            }
            pub fn getUntracked(zui_arg: @This()) anyerror!zui_Value {
                if (comptime zui_static) return zui_arg.get();
                const zui_runtime = zui_arg.ctx.state.rt;
                const zui_observer = zui_runtime.observer;
                zui_runtime.observer = null;
                defer zui_runtime.observer = zui_observer;
                return zui_arg.get();
            }
        };
    }
    pub fn get(zui_self: @This(), comptime zui_name: []const u8) if (@hasField(@TypeOf(zui_names), zui_name)) zui_Arg(@field(zui_names, zui_name)) else @TypeOf(@as(zui_Row_root_each_block_1, undefined).get(zui_name)) {
        if (comptime !@hasField(@TypeOf(zui_names), zui_name)) return zui_self.outer.get(zui_name);
        return zui_Arg(@field(zui_names, zui_name)).init(zui_self.values);
    }
    pub fn enclosing(zui_self: @This(), comptime zui_T: type) zui_T {
        if (comptime zui_T != @This()) return zui_self.outer.enclosing(zui_T);
        return zui_self;
    }
};
fn zui_Thunk_root_each_block_1_row_snippet_1_render_1(comptime zui_Result: type) type {
    return struct {
    const zui_Args = zui_Result;
    const zui_Context = struct { state: zui_Slot, locals: zui_Params_root_each_block_1_row_snippet_1 };
    const zui_eval = zui_args_root_each_block_1_row_snippet_1_render_1;
    fn zui_args_root_each_block_1_row_snippet_1_render_1(zui_ctx: zui_Context) anyerror!zui_Args {
    const zui_state = zui_ctx.state;
    const zui_locals = zui_ctx.locals;
    _ = &zui_locals;
    const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
    defer zui_pin.deinit();
    return .{ (try zui_locals.get("row").get()).id, (try zui_locals.get("title").get()), (try zui_locals.get("i").get()), try zui_pin.get().props.size.get() };
    }
    };
}
fn run(zui_ctx: zui_Call_root_each_block_1_row_snippet_1.zui_Context, zui_at: zui_rt.Mount) anyerror!void {
    if (@typeInfo(zui_Call_root_each_block_1_row_snippet_1.zui_Args).@"struct".field_types.len != 1) @compileError("expected 1 snippet arguments");
    const zui_state = zui_ctx.state;
    const zui_owner = zui_at.owner;
    const zui_doc = zui_at.doc;
    _ = &zui_owner;
    _ = &zui_doc;
    _ = &zui_state;
    const zui_locals = zui_Params_root_each_block_1_row_snippet_1{ .outer = zui_ctx.locals.enclosing(zui_Row_root_each_block_1), .values = zui_ctx };
    _ = &zui_locals;
    {
    const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
    defer zui_pin.deinit();
    try zui_snippet_entry(zui_Thunk_root_each_block_1_row_snippet_1_render_1(@TypeOf(.{ (try zui_locals.get("row").get()).id, (try zui_locals.get("title").get()), (try zui_locals.get("i").get()), try zui_pin.get().props.size.get() }))).run(.{ .state = zui_state, .locals = zui_locals }, .{ .owner = zui_owner, .doc = zui_doc, .parent = zui_at.parent, .before = zui_at.before });
    }
}
    };
}
fn zui_Thunk_root_each_block_1_row_render_1(comptime zui_Result: type) type {
    return struct {
    const zui_Args = zui_Result;
    const zui_Context = struct { state: zui_Slot, locals: zui_Row_root_each_block_1 };
    const zui_eval = zui_args_root_each_block_1_row_render_1;
    fn zui_args_root_each_block_1_row_render_1(zui_ctx: zui_Context) anyerror!zui_Args {
    const zui_state = zui_ctx.state;
    const zui_locals = zui_ctx.locals;
    _ = &zui_locals;
    const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
    defer zui_pin.deinit();
    return .{ (try zui_locals.get("row").get()).title };
    }
    };
}
fn zui_row_root_each_block_1(zui_ctx: zui_Slot, zui_row: zui_Each_root_each_block_1.Row, zui_at: zui_rt.Mount) anyerror!void {
    const zui_state = zui_ctx;
    const zui_locals = zui_Row_root_each_block_1{ .values = .{ .row = zui_row.value, .i = zui_row.index } };
    _ = &zui_locals;
    const zui_owner = zui_at.owner;
    const zui_doc = zui_at.doc;
    _ = &zui_owner;
    _ = &zui_doc;
    _ = &zui_state;
    {
    const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
    defer zui_pin.deinit();
    try zui_snippet_item(zui_Thunk_root_each_block_1_row_render_1(@TypeOf(.{ (try zui_locals.get("row").get()).title }))).run(.{ .state = zui_state, .locals = zui_locals }, .{ .owner = zui_owner, .doc = zui_doc, .parent = zui_at.parent, .before = zui_at.before });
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
    try zui_snippet_caption(zui_Thunk_root_render_1(@TypeOf(.{ "usage", try usage(zui_pin.get(), zui_pin.get().props.prefix[0..]), try zui_pin.get().props.size.get(), 10 }))).run(.{ .state = zui_state }, .{ .owner = zui_owner, .doc = zui_doc, .parent = zui_fragment, .before = null });
    }
    {
    const zui_pin = (zui_state.get() orelse return error.Disposed).clone();
    defer zui_pin.deinit();
    try zui_snippet_caption(zui_Thunk_root_render_2(@TypeOf(.{ "cache", try usage(zui_pin.get(), "Cache"), try zui_pin.get().props.size.get(), 20 }))).run(.{ .state = zui_state }, .{ .owner = zui_owner, .doc = zui_doc, .parent = zui_fragment, .before = null });
    }
    try zui_Each_root_each_block_1.mount(.{ .owner = zui_owner, .doc = zui_doc, .parent = zui_fragment, .before = null }, zui_state, zui_collect_root_each_block_1, zui_row_root_each_block_1, null);
    try zui_doc.insert(zui_parent, zui_fragment, zui_before);
}
