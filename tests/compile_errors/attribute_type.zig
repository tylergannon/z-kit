const ui = @import("z_kit").native;

export fn invalid(doc: *ui.Document, node: *const ui.Node, value: i32) void {
    doc.setAttribute(node.*, .disabled, value) catch {};
}
