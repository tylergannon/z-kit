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
  and writes report stale handles and borrow conflicts. Keep guards in a
  single variable. Copying one does not acquire another borrow. The value
  pointer expires on commit or deinit, whichever comes first. Repeated
  releases of the same variable are harmless. Write guard deinit releases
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
- Attach a host with executor.setWake(ptr, wakeFn). The callback signals
  the host when an idle queue receives work and when a bounded turn leaves
  work pending, including on errors. Check hasWork on a neutral host turn.
  Call `try rt.executor.runFor(max_tasks)` to dispatch up to that many
  callbacks, capped at the queue length on entry. Use `drain()` for the
  full entry budget or `runUntilIdle()` to process successive turns.
  A task budget cannot interrupt a long-running callback.
  Handle errors and continue servicing pending work. Never dispatch inside
  a wake hook, computation or cleanup. Clear the hook before freeing its
  context. Closing a scope stops its effects synchronously. The next turn
  reclaims their terminal tasks. Runtime.deinit also drains terminal wakes.

## Scopes, selection and synchronous effects

- Use `Owner.current(&rt)` inside a callback to find its per-run scope.
  `try owner.provideContext(value)` stores a copy by exact Zig type.
  `owner.useContext(T)` returns the nearest copy, or null. The context
  survives soft cleanup. `owner.pause()` and `owner.unpause()` recurse
  through child scopes. Established subscriptions discard wakes consumed
  while paused and wait for another write after resume. One deliberate
  difference from Leptos is that an Effect or watch paused before its
  initial turn gets a deferred first run on resume. Otherwise it could
  never establish subscriptions. Closing it cancels this deferred start.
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
  If a handler fails, its completed dependency reads still subscribe so
  the next edit can retry. The previous value advances only on success.
  Use the caller context for any persistent handler state.
- `ImmediateEffect.new(owner, ctx, callback)` runs on creation and before a
  write returns. `try rt.batch(ctx, function)` delays immediate work to the
  outer exit, including error exits. Batches are local to one Runtime. A
  write from within an immediate effect queues another pass after the
  current one. Avoid infinite feedback. Scheduled effects remain deferred.
  If the batch body and immediate callbacks both fail, the batch consumes
  both errors and reports the body error. Otherwise the batch reports the
  first immediate failure. A failed callback can follow a successful write.
- A failed pull waits for another write to a previous dependency. The
  executor does not automatically retry failures.

## Manual writes

Install deferred cleanup immediately and commit explicitly to report
synchronous errors. If an early return skips commit, deinit still releases
and publishes the write. Use `rt.checkImmediate()` to consume any immediate
failure from that cleanup. Call untrack to suppress publication when needed.

```zig
var guard = try count.write();
defer guard.deinit();
guard.value.* += 1;
try guard.commit();
```

## Integrating lazy sources and write guards

Use `rt.isTracking()` to check whether a tracked read has an active
observer before allocating a trigger. This is local to the runtime and the
current computation. A memo pulled with `getUntracked()` still tracks its
own inputs. Watch handlers run without an observer.

When a guard's cleanup cannot return a publication error, call
`rt.recordImmediateFailure(err)`. The first pending error wins until
`try rt.checkImmediate()` consumes it. Fallible commits and batch exits
also perform this check.

## Owned signals

`RwSignal(T).newWithDrop(owner, initial, drop)` and its Arc counterpart
take ownership on successful construction. The destructor is `fn (*T) void`.
Use `guard.replace(value)` for replacement under an exclusive borrow. It
transfers ownership immediately and destroys the old value. A later
`commit()` failure does not undo the transfer. `set` also replaces, but can
return an error either before transfer (borrow or disposal) or after (an
immediate callback). Prefer an explicit guard for owned values. Use read
guards to pin data. A plain get is a shallow copy. Direct field mutation
and update are responsible for anything they overwrite themselves.

## Worker handoff

Keep the pool, runtime, worker and host context at stable addresses.

```zig
var pool = std.Io.Threaded.init(thread_safe_allocator, .{ .concurrent_limit = .unlimited });
defer pool.deinit();
var rt = g.Runtime.init(ui_allocator);
defer rt.deinit();
var worker = g.Worker{
    .rt = &rt, .io = pool.io(), .gpa = thread_safe_allocator, .limit = 4,
    .host = &host, .wake = wakeFromPool,
};
defer worker.deinit();
const root = try g.Owner.new(&rt);
defer root.deinit();
```

- The worker limits active jobs. Leave the Threaded pool unlimited so a
  retiring task can overlap its successor. A refused start delivers
  `error.ConcurrencyUnavailable` on the UI thread. Work never falls back
  to an inline call.
- Supply a thread-safe `fn (*anyopaque) void` wake hook that only signals
  the host loop. Test `worker.hasWork() or rt.executor.hasWork()` in the
  host readiness check. In dispatch, call `worker.pump()` before running
  the executor. Keep the wake context alive through worker shutdown.
- `worker.submit(I, O, input, ctx, work, done)` takes input on success.
  The pool calls `work(control, *const I) anyerror!O`. Pass only owned or
  independently synchronized data. Never access graph handles there.
  Poll `try control.check()` between chunks of CPU work or blocking I/O.
  Cancellation only sets a flag. A blocking operation can hold a lane.
- On the UI thread `done(ctx, anyerror!O) anyerror!void` consumes the
  result, including cancellation during shutdown. The job destroys its
  input after delivery. Use a struct with public `deinit(*T)` for owned
  buffers. Never return an alias into the input. The raw job pointer is
  valid only until delivery begins.
- For a view or bounded cache, use
  `const token = try worker.submitScoped(owner, I, O, input, ctx, work, done);`.
  The owner and worker share a runtime. The UI can copy the `CancelToken`
  and call either method repeatedly while the runtime lives.
  - Use `token.cancel()` when an active owner still needs to receive
    `error.Canceled` in `done`.
  - Use `token.cancelAndSuppress()` before removing a request and reusing
    its key. This cancels the job and skips `done`, even after `cancel()`
    or when the result is waiting in the executor. The worker drops any
    owned result and releases the job when it drains.

  Owner cleanup cancels and suppresses all its outstanding jobs. Token
  copies expire as soon as delivery starts or is suppressed. Stale copies
  do nothing, even if the slot is reused. Keep the borrowed context valid
  until the callback returns or delivery is suppressed.
  If submission fails, the caller still owns the input. On success the
  job owns it, so worker code must remain safe after the view closes.
  No completed-job history is retained.
- Close owners first. Worker.deinit cancels, joins and releases the queue
  at shutdown. Then release the runtime and finally the Threaded pool.

## Actions and asynchronous values

All high-level handles, tickets and submissions are copyable on the UI
thread. Their generational checks work through owner disposal while the
runtime remains alive. Closing an owner requests cooperative cancellation.
Use one runtime for the owner and worker. Cleanup can synchronously run
immediate effects. Readers of an Action or AsyncDerived that may already
be closing should handle `error.Disposed`.

**Ownership.** Action dispatch, begin, ticket resolution, multi-action
dispatch, AsyncDerived.set and Stream.send consume the input or result
even on error. A successful tracked source hands its return value to the
loader. Use plain data or types with a public `deinit(self: *T) void`.
Action inputs that own memory also need `pub fn clone(self: *const T) !T`
because the UI and worker each keep a copy. A struct containing pointers
is responsible for their lifetimes, cloning and thread safety. Use independent
storage for outputs. Async signal reads are **borrowed**, including get.
Keep a read guard for the duration of use, release it before writes and
before returning to the event loop.

### Latest dispatch

```zig
const Search = g.Action(Query, Results);
const search = try Search.new(owner, &worker, find);
const ticket = try search.dispatch(query);
// May be ignored, or cancel this dispatch with try ticket.abort().
// In a view callback:
var result = try (try search.value()).read();
defer result.deinit();
if (result.value.*) |outcome| switch (outcome) {
    .ok => |items| show(items),
    .err => |err| showError(err),
};
```

- `find` takes `(g.Control, *const Query)` and returns `anyerror!Results`.
  `try search.input()`, `try search.value()` and `try search.version()`
  return read signals of `?Query`, `?g.Outcome(Results)` and `usize`.
  `try search.pending()` tracks whether any dispatch is unsettled.
- Each accepted dispatch permanently supersedes older publications.
  Older work may overlap and remains pending until it settles or is
  aborted. Abort never restores an older dispatch's right to publish.
  Input clears when the last ticket settles. Only the winning outcome
  advances version on settlement. `error.Canceled` is reserved for cancellation.
- Use `const t = try search.begin(input)` to complete work from a UI
  callback. Call `try t.resolve(result)` or `try t.abort()`. Late or
  duplicate resolutions drop their result.

For searches and other replaceable work, `dispatchLatest(input)` and
`beginLatest(input)` retire **all** older tickets on the same action and
request cooperative cancellation of their workers. A rejected submission
leaves earlier work alone. Once accepted, the replacement is the only
pending ticket, even while old workers drain. An edit or close without
a replacement can still call `ticket.abort()`.

The last published value stays readable during a retry and after an abort.
Use `try search.clear()` to release it without dispatching another request.
Clearing a success runs its normal output destructor. Clearing either a
success or an error sets the value and published ID to null and increments
version once in the same batch. Clearing an empty action sends no updates.
Release read guards on the value and version first. A conflicting borrow
returns `error.Borrowed` with the publication intact. An immediate observer
can report an error after the clear has committed.

Clearing leaves the input, pending tickets and dispatch sequence unchanged.
An in-flight winner can still publish. To retire a request and release the
previous answer, call `try ticket.abort()` on the latest ticket before
`try search.clear()`. Older tickets remain unable to publish.

`try search.publishedId()` tracks that value and returns its ticket ID for
both success and failure, or null when the action has no value. IDs are
local to one action. Keep the ticket for the current request, clearing it
if submission fails or the view leaves. To display only its own answer,
check the ID before interpreting either branch of the outcome.

```zig
const published = try search.publishedId();
const ticket = current_ticket orelse return;
if (published != ticket.id) return;
var result = try (try search.value()).read();
defer result.deinit();
switch (result.value.*.?) {
    .ok => |items| show(items),
    .err => |err| showError(err),
}
```

### Independent submissions

`const jobs = try g.MultiAction(I, O).new(owner, &worker, work)` uses the
same work signature. `const sub = try jobs.dispatch(input)` returns a
submission with input, value, pending and canceled read signals.
`try sub.cancel()` suppresses publication and asks the worker to stop.
Settlement clears input and pending and advances `jobs.version`, including
on cancellation. Read the ordered history under a guard.

```zig
var history = try jobs.submissions.read();
defer history.deinit();
for (history.value.slice()) |entry| {
    if (try entry.pending.get()) showPending(entry);
}
```

Release the history guard before dispatching or retiring entries. The
history retains results until removed or disposed. `try jobs.remove(sub)`
returns false for an absent or stale entry. `try jobs.clear()` retires all
entries. Both cancel unfinished jobs and invalidate the retired handles.
Late delivery drops its output without incrementing the version. Retire
finished entries regularly to bound retained memory.

An immediate history observer can fail after dispatch has already accepted
a job. The error propagates to the caller. Check the history before retrying
an operation that must run only once.

### Derived loads, suspense and transitions

```zig
const route = try g.AsyncDerived(Route).new(owner, &worker, ctx, source, load);
const pane = try owner.child();
const busy = try g.Suspense.provide(pane);
// In a render effect under pane:
var previous = try route.read();
defer previous.deinit();
const pending = try busy.pending();
```

- The initial tracked `source(ctx)` runs synchronously on the UI thread.
  It returns an owned I or !I. The pool calls
  `load(g.Control, *const I) anyerror!Route`. Signal reads after handoff
  cannot be tracked from worker code.
- `read()` guards `?g.Outcome(Route)`. `loading()` is a tracked bool.
  One load runs at a time. Edits during the load replace a single waiting
  input. The active load publishes before the next one starts. The previous
  value stays readable and loading stays true across the handoff. A failed
  submission settles loading and releases suspense holds. A later edit
  can retry. `try route.set(value)` overrides the running result and
  releases current holds. Queued and future inputs can start a fresh load.
- A read registers its nearest Suspense context. `count()` tracks distinct
  pending loads there. Closing a pane retires its counter. A shared load
  continues for the remaining readers. Cancellation keeps the previous
  result and the registrations for the next load without rerunning readers.
- `try g.transition(owner, ctx, action, done)` runs action synchronously
  and schedules done after derived loads started during the call settle
  or close. It cannot capture reloads first started on a later executor
  turn. A queued reload keeps suspense pending without extending the
  original transition. Owner closure or action failure suppresses done.

### Sample streams

`const samples = try g.Stream(Point).new(owner)` creates an ordered,
single-consumer UI queue. `try samples.send(point)` accepts one sample.
In an effect use `while (try samples.next()) |point| { ... }` to consume
every point even if notifications coalesced. The consumer owns each
returned point. `try samples.close()` wakes the reader and rejects further
sends. Check `try samples.closed()` after draining. Teardown drops unread
samples. The queue grows with unread data. Use Worker to cross threads.
