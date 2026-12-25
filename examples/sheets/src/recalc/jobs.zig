//! Owns the lifetime of scoped worker submissions when a calculation is superseded.
const g = @import("reactive_graph");

pub const Jobs = struct {
    worker: *g.Worker,
    scope: g.Owner,

    pub fn init(owner: g.Owner, worker: *g.Worker) !Jobs {
        if (owner.rt != worker.rt) return error.WrongRuntime;
        return .{ .worker = worker, .scope = try owner.child() };
    }

    /// All submitScoped callbacks belong to this scope. The app joins the pool.
    pub fn deinit(self: *Jobs) void {
        self.scope.deinit();
    }
};
