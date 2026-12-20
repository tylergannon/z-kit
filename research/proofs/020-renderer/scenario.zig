//! One script with literal expectations for both renderers. The native adapter
//! reads from widgets and the reference adapter reads from the logical tree.
const t = @import("std").testing;
const App = @import("examples.zig").App;

pub fn exercise(app: *App, driver: anytype) !void {
    try driver.text(app.count, "Count 0");
    try driver.click(app.increment);
    try driver.click(app.increment);
    try driver.text(app.count, "Count 2");

    try driver.sensitive(app.clear, false);
    try driver.typeText(app.entry, "red pear", 0);
    try driver.typeText(app.entry, "x", 4);
    try driver.text(app.entry, "red xpear");
    try driver.text(app.preview, "red xpear");
    try driver.sensitive(app.clear, true);
    try driver.click(app.clear);
    try driver.text(app.entry, "");
    try driver.text(app.preview, "");
    try driver.sensitive(app.clear, false);

    try driver.visible(app.panel, false);
    try driver.click(app.toggle);
    try driver.visible(app.panel, true);
    try driver.adjacent(app.toggle, app.panel);
    try driver.visible(app.summary.value, true);
    try driver.text(app.summary.value, "2");
    try driver.click(app.increment);
    try driver.text(app.summary.value, "3");
    try driver.click(app.toggle);
    try driver.visible(app.summary.value, false);
    try driver.click(app.increment);
    try driver.click(app.toggle);
    try driver.text(app.summary.value, "4");
    try driver.adjacent(app.toggle, app.panel);

    const a, const b, const c = app.rows;
    try driver.children(app.list, &.{ a.root, b.root, c.root });
    const identity = driver.identity(c.field);
    try driver.typeText(c.field, "Ripe ", 0);
    try driver.click(c.move);
    try driver.children(app.list, &.{ a.root, c.root, b.root });
    try driver.click(c.move);
    try driver.children(app.list, &.{ c.root, a.root, b.root });
    try driver.click(c.move);
    try driver.children(app.list, &.{ a.root, b.root, c.root });
    try t.expectEqual(identity, driver.identity(c.field));
    try driver.text(c.field, "Ripe Slice peaches");
    try driver.text(b.field, "Wash apples");
    try driver.text(a.field, "Pick pears");
}
