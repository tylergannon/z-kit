const std = @import("std");

pub const Flags = struct {
    done: bool = false,
    urgent: bool = false,
};

pub const Rejection = enum { conflict, invalid_title, unavailable };

pub const SaveState = union(enum) {
    idle,
    saving: u64,
    rejected: Rejection,
};

pub const SaveResult = union(enum) {
    accepted,
    rejected: Rejection,
};

pub const Issue = struct {
    id: u64,
    title: []u8,
    flags: Flags = .{},
    owner: ?[]const u8 = null,
    save: SaveState = .idle,
};

pub const Filter = enum { all, open, done, unassigned };

pub const Context = struct {
    selected: ?u64 = null,
    filter: Filter = .all,
    query: []const u8 = "",
    inspector_open: bool = false,
};

pub fn visible(issue: *const Issue, ctx: *const Context) bool {
    const matches_filter = switch (ctx.filter) {
        .all => true,
        .open => !issue.flags.done,
        .done => issue.flags.done,
        .unassigned => issue.owner == null,
    };
    return matches_filter and (ctx.query.len == 0 or
        std.mem.find(u8, issue.title, ctx.query) != null);
}

pub const Command = union(enum) {
    insert: struct { title: []const u8, owner: ?[]const u8 = null },
    move: struct { id: u64, to: usize },
    delete: u64,
    undo_delete,
    select: ?u64,
    set_filter: Filter,
    set_query: []const u8,
    set_inspector_open: bool,
    rename: struct { id: u64, title: []const u8 },
    set_owner: struct { id: u64, owner: ?[]const u8 },
    set_done: struct { id: u64, done: bool },
    set_urgent: struct { id: u64, urgent: bool },
    complete_visible,
    submit: u64,
    acknowledge: struct { id: u64, ticket: u64, result: SaveResult },
};

const Deletion = struct {
    issue: Issue,
    index: usize,
    was_selected: bool,
};

pub const Editor = struct {
    allocator: std.mem.Allocator,
    items: std.ArrayList(Issue) = .empty,
    context: Context = .{},
    deleted: ?Deletion = null,
    last_id: u64 = 0,
    last_ticket: u64 = 0,

    pub fn init(allocator: std.mem.Allocator) Editor {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Editor) void {
        for (self.items.items) |issue| self.freeIssue(issue);
        if (self.deleted) |deleted| self.freeIssue(deleted.issue);
        self.items.deinit(self.allocator);
        self.allocator.free(self.context.query);
        self.* = undefined;
    }

    pub fn find(self: *const Editor, id: u64) ?*const Issue {
        const index = self.indexOf(id) orelse return null;
        return &self.items.items[index];
    }

    pub fn apply(self: *Editor, command: Command) !void {
        switch (command) {
            .insert => |args| try self.insert(args.title, args.owner),
            .move => |args| try self.move(args.id, args.to),
            .delete => |id| try self.delete(id),
            .undo_delete => try self.undoDelete(),
            .select => |id| {
                if (id) |selected| _ = try self.requireIndex(selected);
                self.context.selected = id;
            },
            .set_filter => |filter| self.context.filter = filter,
            .set_query => |query| {
                const owned = try self.allocator.dupe(u8, query);
                self.allocator.free(self.context.query);
                self.context.query = owned;
            },
            .set_inspector_open => |open| self.context.inspector_open = open,
            .rename => |args| try self.rename(try self.edit(args.id), args.title),
            .set_owner => |args| {
                const issue = try self.edit(args.id);
                const owned = try self.copyOwner(args.owner);
                if (issue.owner) |owner| self.allocator.free(owner);
                issue.owner = owned;
            },
            .set_done => |args| (try self.edit(args.id)).flags.done = args.done,
            .set_urgent => |args| (try self.edit(args.id)).flags.urgent = args.urgent,
            .complete_visible => {
                for (self.items.items) |*issue| {
                    if (visible(issue, &self.context)) issue.flags.done = true;
                }
            },
            .submit => |id| {
                const issue = try self.edit(id);
                const ticket = std.math.add(u64, self.last_ticket, 1) catch return error.TicketExhausted;
                self.last_ticket = ticket;
                issue.save = .{ .saving = ticket };
            },
            .acknowledge => |ack| {
                const index = self.indexOf(ack.id) orelse return;
                const issue = &self.items.items[index];
                switch (issue.save) {
                    .saving => |ticket| if (ticket != ack.ticket) return,
                    else => return,
                }
                issue.save = switch (ack.result) {
                    .accepted => .idle,
                    .rejected => |reason| .{ .rejected = reason },
                };
            },
        }
    }

    fn indexOf(self: *const Editor, id: u64) ?usize {
        for (self.items.items, 0..) |issue, index| {
            if (issue.id == id) return index;
        }
        return null;
    }

    fn requireIndex(self: *const Editor, id: u64) error{UnknownIssue}!usize {
        return self.indexOf(id) orelse error.UnknownIssue;
    }

    fn edit(self: *Editor, id: u64) error{UnknownIssue}!*Issue {
        return &self.items.items[try self.requireIndex(id)];
    }

    fn copyOwner(self: *Editor, owner: ?[]const u8) !?[]const u8 {
        return if (owner) |name| try self.allocator.dupe(u8, name) else null;
    }

    fn freeIssue(self: *Editor, issue: Issue) void {
        self.allocator.free(issue.title);
        if (issue.owner) |owner| self.allocator.free(owner);
    }

    fn insert(self: *Editor, title: []const u8, owner: ?[]const u8) !void {
        const id = std.math.add(u64, self.last_id, 1) catch return error.IdExhausted;
        const owned_title = try self.allocator.dupe(u8, title);
        errdefer self.allocator.free(owned_title);
        const owned_owner = try self.copyOwner(owner);
        errdefer if (owned_owner) |name| self.allocator.free(name);
        try self.items.append(self.allocator, .{
            .id = id,
            .title = owned_title,
            .owner = owned_owner,
        });
        self.last_id = id;
    }

    fn move(self: *Editor, id: u64, to: usize) !void {
        const from = try self.requireIndex(id);
        if (to >= self.items.items.len) return error.InvalidPosition;
        if (from == to) return;
        const issue = self.items.orderedRemove(from);
        self.items.insertAssumeCapacity(to, issue);
    }

    fn delete(self: *Editor, id: u64) !void {
        const index = try self.requireIndex(id);
        if (self.deleted) |previous| self.freeIssue(previous.issue);
        var issue = self.items.orderedRemove(index);
        if (issue.save == .saving) issue.save = .idle;
        const was_selected = self.context.selected == id;
        self.deleted = .{ .issue = issue, .index = index, .was_selected = was_selected };
        if (was_selected) self.context.selected = null;
    }

    fn undoDelete(self: *Editor) !void {
        const deleted = self.deleted orelse return;
        try self.items.insert(self.allocator, deleted.index, deleted.issue);
        self.deleted = null;
        if (deleted.was_selected and self.context.selected == null) {
            self.context.selected = deleted.issue.id;
        }
    }

    fn rename(self: *Editor, issue: *Issue, title: []const u8) !void {
        if (std.mem.eql(u8, issue.title, title)) return;
        if (issue.title.len == title.len) {
            @memmove(issue.title, title);
        } else {
            const owned = try self.allocator.dupe(u8, title);
            self.allocator.free(issue.title);
            issue.title = owned;
        }
        issue.save = .idle;
    }
};
