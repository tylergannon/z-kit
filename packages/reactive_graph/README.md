# reactive_graph

Single-threaded Zig 0.17.1 port of the synchronous graph and UI task model from
[Leptos 5385e26](https://github.com/leptos-rs/leptos/tree/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_graph/src).
Run `zig build test` here. Import the package's `reactive_graph` module.

```zig
var rt = g.Runtime.init(allocator);
defer rt.deinit();
const root = try g.Owner.new(&rt);
defer root.deinit();
const count = try g.RwSignal(i32).new(root, 0);
const Counter = struct {
    fn render(s: g.ReadSignal(i32)) anyerror!void {
        std.debug.print("{d}\n", .{try s.get()});
    }
};
const read, const write = count.split();
_ = try g.RenderEffect.new(root, read, Counter.render); // prints 0
try write.set(1);
try write.set(2);
try rt.executor.runUntilIdle(); // prints 2
```

## Ownership and dispatch

- Pin Runtime after initialization and release it last. Arena handles are
  copyable and generational. Disposing one invalidates its copies, including
  split halves. Owner.cleanup closes child scopes, runs cleanup callbacks in
  registration order, and drops arena items. Owner.deinit also retires the
  owner. Register new resources outside the scope being cleaned.
- Arc types take `*Runtime` in place of Owner. Explicitly deinit each strong
  handle, clone and shared split half. Counts are local to the UI thread.
  Zig values and callback contexts are shallow copies. Keep pointees alive
  through their last use. Use onCleanup for external resources.
- Use `try s.get()` to track, `try s.getUntracked()` to sample. Reads
  and writes report stale handles and borrow conflicts. Deinit each guard
  once. Its value pointer expires at that point. Write guard deinit releases
  exclusivity before publishing, even on error exits. Call untrack first to
  suppress publication. Reads in an observer can allocate when adding edges.
- Memo(T).new(owner, ctx, compute) takes a function returning anyerror!T.
  The default comparison is std.meta.eql. Pass a fourth argument to
  newWithCompare for custom equality. A memo's computation scope is cleaned
  before each run. Return values must outlive that cleanup.
- RenderEffect.new runs synchronously once. Effect.new starts deferred.
  Each takes an owner, context and function returning anyerror!void.
  A rerun uses a fresh set of reads, even for equal memo results. Failed
  runs retain the prior dependencies. User side effects are never rolled back.
- Attach a host with executor.setWake(ptr, wakeFn). The callback only
  signals the host on empty-to-nonempty transitions. Check hasWork and
  invoke drain (one bounded turn) or runUntilIdle on a neutral host turn.
  Handle errors and continue servicing pending work. Never dispatch inside
  a wake hook, computation or cleanup. Clear the hook before freeing its
  context. Closing a scope stops its effects synchronously. The next turn
  reclaims their terminal tasks. Runtime.deinit also drains terminal wakes.

## Scopes, selection and synchronous effects

- Use `Owner.current(&rt)` inside a callback to find its per-run scope.
  `try owner.provideContext(value)` stores a copy by exact Zig type.
  `owner.useContext(T)` returns the nearest copy, or null. The context
  survives soft cleanup. `owner.pause()` and `owner.unpause()` recurse
  through child scopes. Wakes consumed while paused are discarded. A new
  write after resume can wake the effect again.
- `StoredValue(T).new(owner, value)` and `ArcStoredValue(T).new(&rt, value)`
  hold nonreactive data. Use getValue, withValue, setValue and updateValue.
  Pass a destructor to newWithDrop for owned data. Ownership transfers
  after successful construction. getValue returns a shallow copy.
- `Selector(Key).new(owner, ctx, source)` requires a hashable value key.
  `try selector.selected(key)` tracks one key. After its first synchronous
  read, the selector updates on render turns, notifying only the previous
  and next keys. Use remove or clear to retire registrations.
- `try watch(owner, ctx, dependency, handler, immediate)` returns a deferred
  Effect. The dependency returns D. The handler receives (ctx, D, ?D) with
  the previous value. Only dependency reads track. The handler runs outside
  the dependency scope. Set immediate to include the first scheduled run.
  Use the caller context for any persistent handler state.
- `ImmediateEffect.new(owner, ctx, callback)` runs on creation and before a
  write returns. `try rt.batch(ctx, function)` delays immediate work to the
  outer exit, including error exits. Batches are local to one Runtime. A
  write from within an immediate effect queues another pass after the
  current one. Avoid infinite feedback. Scheduled effects remain deferred.
  For manual writes, `try guard.commit()` releases the guard and reports
  immediate failures. With `defer guard.deinit()`, check `rt.checkImmediate()`
  for pending errors. A failed callback can occur after a write took effect.
- Deferred dispatch rearms the host once if a bounded turn leaves work,
  including on errors. A failed pull waits for another write to a previous
  dependency. No task retries an error in a busy loop.
