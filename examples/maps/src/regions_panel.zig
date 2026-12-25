//! The "Regions" popover: offline packs, each with its own progress and button.
//! Every row is an effect on that region's status; the buttons only write `wanted`.
const std = @import("std");
const c = @import("c");
const g = @import("reactive_graph");
const regions = @import("regions.zig");
const ui = @import("ui.zig");

pub const RegionsPanel = struct {
    model: *regions.Regions,
    /// The header button that opens the popover.
    button: *c.GtkWidget,
    rows: [regions.count]Row,
    clear: *c.GtkWidget,
    /// What the header button shows: a spinner and a count while packs are being
    /// made, and for a few seconds the name of one that has just finished.
    spinner: *c.GtkWidget,
    caption: *c.GtkWidget,
    /// The region that just became ready. Written by the watch below and by the timer.
    just_ready: g.RwSignal(?u8),
    ready_timer: c.guint = 0,

    const Stage = enum { none, loading, ready, failed };

    const Row = struct {
        panel: *RegionsPanel,
        index: u8,
        status: *c.GtkWidget,
        bar: *c.GtkWidget,
        action: *c.GtkWidget,
    };

    /// `self` must stay at this address. Effects live in `owner`.
    pub fn build(self: *RegionsPanel, owner: g.Owner, model: *regions.Regions) !void {
        // First, while there is nothing yet to undo if it fails.
        const just_ready = try g.RwSignal(?u8).new(owner, null);
        self.* = .{
            .model = model,
            .button = ui.widget(c.gtk_menu_button_new()),
            .rows = undefined,
            .clear = undefined,
            .spinner = ui.widget(c.gtk_spinner_new()),
            .caption = ui.label("Regions", null),
            .just_ready = just_ready,
        };
        // Until the caller packs the button it belongs to nobody: on failure, let it go.
        errdefer c.g_object_unref(c.g_object_ref_sink(self.button));
        const face = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 6);
        ui.append(face, self.spinner);
        ui.append(face, self.caption);
        ui.append(face, ui.widget(c.gtk_image_new_from_icon_name("pan-down-symbolic")));
        c.gtk_menu_button_set_child(@ptrCast(self.button), face);
        c.gtk_widget_set_tooltip_text(self.button, "Keep parts of the map on this device");
        const popover = ui.widget(c.gtk_popover_new());
        c.gtk_menu_button_set_popover(@ptrCast(self.button), popover);
        const root = ui.box(c.GTK_ORIENTATION_VERTICAL, 0);
        ui.addClass(root, "regions");
        c.gtk_widget_set_size_request(root, 340, -1);
        c.gtk_popover_set_child(@ptrCast(popover), root);
        ui.append(root, ui.label("Offline Regions", "regions-title"));

        for (&self.rows, regions.list, 0..) |*row, region, i| {
            row.* = .{
                .panel = self,
                .index = @intCast(i),
                .status = ui.label("", "dim"),
                .bar = ui.widget(c.gtk_progress_bar_new()),
                .action = ui.widget(c.gtk_button_new()),
            };
            const line = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 10);
            ui.addClass(line, "region");
            const text = ui.box(c.GTK_ORIENTATION_VERTICAL, 2);
            c.gtk_widget_set_hexpand(text, 1);
            const name = ui.label("", "row-name");
            ui.setText(name, region.name);
            ui.append(text, name);
            const blurb = ui.label("", "dim");
            ui.setText(blurb, region.blurb);
            ui.append(text, blurb);
            c.gtk_progress_bar_set_fraction(@ptrCast(row.bar), 0.04);
            ui.append(text, row.bar);
            ui.append(text, row.status);
            ui.append(line, text);
            c.gtk_widget_set_valign(row.action, c.GTK_ALIGN_CENTER);
            c.gtk_widget_set_size_request(row.action, 92, -1);
            ui.connect(row.action, "clicked", onAction, row);
            ui.append(line, row.action);
            ui.append(root, line);
            _ = try g.RenderEffect.new(owner, row, showRow);
        }

        const foot = ui.box(c.GTK_ORIENTATION_HORIZONTAL, 10);
        ui.addClass(foot, "regions-foot");
        const note = ui.label("Packs are made from the map that ships with the app; nothing is fetched.", "dim");
        c.gtk_label_set_wrap(@ptrCast(note), 1);
        c.gtk_label_set_max_width_chars(@ptrCast(note), 30);
        c.gtk_label_set_xalign(@ptrCast(note), 0);
        c.gtk_widget_set_hexpand(note, 1);
        ui.append(foot, note);
        // Made here, after the rows' effects, and put in the tree at once: nothing that
        // can fail comes between a widget's creation and its getting a parent.
        self.clear = ui.widget(c.gtk_button_new_with_label("Clear Finished"));
        c.gtk_widget_set_valign(self.clear, c.GTK_ALIGN_CENTER);
        c.gtk_widget_set_tooltip_text(self.clear, "Remove every region that is ready or failed");
        ui.connect(self.clear, "clicked", onClear, self);
        ui.append(foot, self.clear);
        ui.append(root, foot);
        _ = try g.RenderEffect.new(owner, self, showClear);
        _ = try g.RenderEffect.new(owner, self, showButton);
        _ = try g.watch(owner, self, stages, noteReady, false);
        // Last, after everything that can fail: the cleanup points at `self`, so it may
        // only be registered once the caller is sure to keep `self` until the owner closes.
        // No timer can exist before this returns; the watch first runs on a later turn.
        try owner.onCleanup(self, stopTimer);
    }

    fn stages(self: *RegionsPanel) anyerror![regions.count]Stage {
        var out: [regions.count]Stage = undefined;
        for (self.model.status, &out) |status, *stage| stage.* = switch (try status.get()) {
            .none => .none,
            .loading => .loading,
            .ready => .ready,
            .failed => .failed,
        };
        return out;
    }

    /// A pack that was being made and is now ready gets named on the button for a while.
    fn noteReady(self: *RegionsPanel, now: [regions.count]Stage, before: ?[regions.count]Stage) anyerror!void {
        const was = before orelse return;
        for (now, was, 0..) |stage, old, i| {
            if (stage != .ready or old != .loading) continue;
            try self.just_ready.set(@intCast(i));
            if (self.ready_timer != 0) _ = c.g_source_remove(self.ready_timer);
            self.ready_timer = c.g_timeout_add(5000, onReadyShown, self);
        }
    }

    fn onReadyShown(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *RegionsPanel = @ptrCast(@alignCast(data.?));
        self.ready_timer = 0;
        ui.report(self.just_ready.set(null));
        return 0;
    }

    fn stopTimer(self: *RegionsPanel) void {
        if (self.ready_timer != 0) _ = c.g_source_remove(self.ready_timer);
        self.ready_timer = 0;
    }

    fn showButton(self: *RegionsPanel) anyerror!void {
        const busy = try self.model.busy.get();
        // Named only while that pack is still there: cleared or started again, it is no longer "ready".
        const ready: ?u8 = if (try self.just_ready.get()) |index| (if (try self.model.status[index].get() == .ready) index else null) else null;
        c.gtk_widget_set_visible(self.spinner, @intFromBool(busy != 0));
        c.gtk_spinner_set_spinning(@ptrCast(self.spinner), @intFromBool(busy != 0));
        if (ready) |index| {
            ui.setTextFmt(self.caption, "{s} ready", .{regions.list[index].name});
        } else if (busy != 0) {
            ui.setTextFmt(self.caption, "Packing {d} {s}", .{ busy, if (busy == 1) "region" else "regions" });
        } else ui.setText(self.caption, "Regions");
    }

    fn showRow(row: *Row) anyerror!void {
        const status = try row.panel.model.status[row.index].get();
        var buf: [96]u8 = undefined;
        // The bar keeps its place when idle, so rows and buttons never move under the pointer.
        c.gtk_widget_set_opacity(row.bar, if (status == .loading) 1 else 0);
        c.gtk_widget_remove_css_class(row.status, "problem");
        c.gtk_widget_remove_css_class(row.action, "suggested-action");
        const label: [*:0]const u8, const tip: [*:0]const u8 = switch (status) {
            .none => .{ "Download", "Keep this region on this device" },
            .loading => .{ "Cancel", "Stop packing this region" },
            .ready => .{ "Remove", "Take this region off this device" },
            .failed => .{ "Try Again", "Pack this region again" },
        };
        c.gtk_button_set_label(@ptrCast(row.action), label);
        c.gtk_widget_set_tooltip_text(row.action, tip);
        switch (status) {
            .none => {
                ui.setText(row.status, "Not on this device");
                c.gtk_widget_add_css_class(row.action, "suggested-action");
            },
            .loading => |p| {
                // Never quite empty: a sliver shows at once that the region has started.
                c.gtk_progress_bar_set_fraction(@ptrCast(row.bar), @max(0.04, @as(f64, @floatFromInt(p.done)) / @as(f64, @floatFromInt(p.total))));
                ui.setTextFmt(row.status, "Packing\u{2026} {d} of {d} parts", .{ p.done, p.total });
            },
            .ready => |pack| ui.setText(row.status, std.fmt.bufPrint(&buf, "Ready \u{00B7} {d} places, {d} streets \u{00B7} {d} KB", .{ pack.places, pack.streets, (pack.bytes + 512) / 1024 }) catch "Ready"),
            .failed => {
                ui.setText(row.status, "Could not be packed");
                c.gtk_widget_add_css_class(row.status, "problem");
            },
        }
    }

    fn showClear(self: *RegionsPanel) anyerror!void {
        c.gtk_widget_set_sensitive(self.clear, @intFromBool(try self.model.any_finished.get()));
    }

    fn onAction(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const row: *Row = @ptrCast(@alignCast(data.?));
        const model = row.panel.model;
        const status = model.status[row.index].getUntracked() catch |err| return ui.report(err);
        ui.report(switch (status) {
            .none, .failed => model.download(row.index),
            .loading, .ready => model.remove(row.index),
        });
    }

    fn onClear(_: ?*c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *RegionsPanel = @ptrCast(@alignCast(data.?));
        ui.report(self.model.clearFinished());
    }
};
