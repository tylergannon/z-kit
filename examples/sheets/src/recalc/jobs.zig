//! Owns the lifetime of scoped worker submissions when a calculation is superseded.
const g = @import("reactive_graph");

/// One slot. A new job replaces the one before it, so a late result can
/// never land after a newer one.
pub const Jobs = struct {
    worker: *g.Worker,
    scope: g.Owner,
    current: ?g.CancelToken = null,

    pub fn init(owner: g.Owner, worker: *g.Worker) !Jobs {
        if (owner.rt != worker.rt) return error.WrongRuntime;
        return .{ .worker = worker, .scope = try owner.child() };
    }

    /// Cancels the running job and skips its callback. The app joins the pool.
    pub fn deinit(self: *Jobs) void {
        self.current = null;
        self.scope.deinit();
    }

    /// Runs `work` on the pool and delivers to `done` on the UI thread, with
    /// the ownership rules of `Worker.submitScoped`. Give long work regular
    /// `Control.check` calls. On error the caller keeps `input` and the
    /// earlier job goes on.
    pub fn start(
        self: *Jobs,
        comptime I: type,
        comptime O: type,
        input: I,
        ctx: anytype,
        comptime work: fn (g.Control, *const I) anyerror!O,
        comptime done: fn (@TypeOf(ctx), anyerror!O) anyerror!void,
    ) !void {
        const next = try self.worker.submitScoped(self.scope, I, O, input, ctx, work, done);
        self.cancel();
        self.current = next;
    }

    /// Stops the job and skips its callback. Harmless when nothing runs.
    pub fn cancel(self: *Jobs) void {
        if (self.current) |token| token.cancelAndSuppress();
        self.current = null;
    }
};
