# zig-ui · A language for reactive native interfaces

**Preliminary specification.** Port the parts of Svelte 5 that let an author
describe a component, its changing values, and the lifetime of its children.
The first target is a native executable built with stock Zig 0.17.1. The Web
platform continues to use Svelte and SvelteKit in the browser.

## What would Zig simplify?

**Declare a state root once. A binding can then depend on any part of it.**
Adding a view of a nested field should require no edits to the domain type,
existing writers, or a list of dependencies. Removing that view should release
its subscriptions. This is the authoring contract to preserve from Svelte.

Our hypothesis is that a Zig library can implement the reactive graph and
that Zig's type system can check the generated accessors. The component
compiler still has real work to do. It must recognize reads and writes through
state roots, including in handlers. The explicit calls below describe the
runtime interface we can test by hand.

| Author intent | Runtime mechanism | What the implementation must do |
| --- | --- | --- |
| `$state` | Create a scoped `Signal(T)` and use explicit reads and writes | Validate the handle, compare values, and invalidate subscribers |
| `$derived` | Register a function and its context | Track reads and cache the result until a dependency changes |
| `$effect` | Register a scoped callback with optional cleanup | Schedule after a batch and clean up before rerun or disposal |
| `$props` | Pass a typed struct with values or signal handles | Distinguish a snapshot from a live input and preserve its owner |
| Conditional markup | Mount or dispose a child scope | Retain unaffected siblings and detach the removed branch |

## The authoring test

Suppose a task editor already changes a nested boolean. A second developer
adds a status badge in the inspector. The only change should be the badge.
The following is candidate component syntax. The model types contain ordinary
data, including a list of tasks with stable IDs.

```svelte
<script lang="zig">
    var model = $state(initial_model);

    fn toggle() void {
        model.tasks[model.selected].flags.done =
            !model.tasks[model.selected].flags.done;
    }
</script>

<Button onclick={toggle}>Toggle</Button>
{#if model.inspector_open}
    <Badge checked={model.tasks[model.selected].flags.done} />
{/if}
```

Here `selected` is a **position**. Assume a valid selection for this example.
For a selection that should follow a task through a reorder, store its ID
and look it up by ID instead. Those two expressions have different dependencies.

Svelte uses proxies for arrays and simple objects. Its runtime can create a
source for a property on access. Recursive observability does not require
eager allocation of one signal per field of every task. See
[Svelte's state semantics](https://svelte.dev/docs/svelte/$state#Deep-state)
and [the proxy implementation](https://github.com/sveltejs/svelte/blob/main/packages/svelte/src/internal/client/proxy.js).

### How to implement the contract

1. **Own the data.** Import the initial value into store-owned state. Begin
   with value structs, scalars, and a managed list. Copy supported nested
   storage or transfer exclusive ownership. A shallow copy of a Zig slice
   would let the original writer mutate the backing data behind the store.
   Diagnose unsupported mutable pointers and external storage at the boundary.
2. **Compile access through the root.** Lower a state expression to typed
   operations. A tracked read records dependencies, an event read just obtains
   the current value, and a write publishes a change. Evaluate indices once
   per occurrence in source order. Zig can check field names and types.
   Reflection alone cannot intercept a write through an arbitrary `*Task`.
3. **Track the path actually taken.** With the inspector visible and index 0
   selected, observe the selection, the mapping from position 0 to a task, and
   that task's `flags.done`. Track replacements of containing values as well.
   Use stable identities across list reallocations. On the next successful
   evaluation, remove dependencies the binding no longer reads.
4. **Publish at the right granularity.** A leaf write can invalidate a single
   binding. Replacing `flags`, replacing the root, or reordering a list must
   also reach affected descendants. A first implementation may conservatively
   invalidate a whole subtree. Record redundant evaluations separately from
   incorrect or redundant renderer operations.

### Where ordinary Zig takes over

Choose explicit semantics at the component boundary. A scalar copied out of
state is a snapshot. A helper that takes a plain value can receive a snapshot
and return a replacement. If a binding passes an entire task to an opaque
helper, track the whole task, including changes below it. Passing only
`task.flags.done` lets that helper stay independent of the rest of the task.

For the first trial, reject attempts to take an escaping mutable pointer into
tracked storage. A helper that needs to mutate a task in place can work on an
isolated draft whose result is committed through the store. A draft that
shares writable backing storage with the live value would violate that rule.
Live references passed to child components need a checked handle with a
defined lifetime. A stale handle must never silently select a replacement row.

### Acceptance cases

| Change | Required behavior |
| --- | --- |
| Start with the inspector closed | The conditional observes visibility. The badge owns no subscriptions |
| Open on task A and toggle its nested flag | The badge reflects A's new value without a notification in the handler |
| Edit the title of unrelated task B | The badge emits no update. Count any unnecessary reevaluation |
| Select B with the same flag value as A | Rebind even though the displayed value is equal. A later toggle of B updates the badge |
| Replace B's entire `flags` value | The badge reflects the replacement |
| Swap A and B while keeping the selected index fixed | The badge follows the new occupant. An ID-based selection follows the original task |
| Insert a task after mount and select it | Its nested fields have the same behavior as the initial tasks |
| Close the inspector with an update queued | Release subscriptions and suppress the stale callback |

Run this fixture with two implementations of the same authoring contract.
First, reevaluate pure display bindings of a changed root and compare their
outputs. Then try tracking field reads and list structure. Restrict this
comparison to pure bindings. Rerunning a user effect can repeat an external
action even if the rendered output stays identical. Compare binding evaluations,
render operations, retained metadata, and update time as the list grows with
a fixed number of visible rows. A renderer can redraw a whole terminal frame
with either strategy. Presentation cost and dependency tracking are separate
decisions.

## Bring up the runtime with a counter

Build a counter with an increment button and a toggle for an inspector that
shows twice the count. Hiding the inspector leaves the counter mounted.
This small example exercises lazy evaluation, dynamic ownership, event
dispatch, and fine-grained updates.

The following is a handwritten reference for the generated Zig. API names
are illustrative. The host supplies the contexts when it invokes a callback.

```zig
const State = struct {
    count: Signal(u32),
    show_inspector: Signal(bool),
    doubled: Derived(u64),
};

fn double(ctx: *ReadContext, state: *const State) !u64 {
    const count = try ctx.read(state.count);
    return @as(u64, count) * 2;
}

fn increment(ctx: *EventContext, state: *const State) !void {
    const count = try ctx.read(state.count);
    try ctx.write(state.count, count +| 1);
}

fn toggleInspector(ctx: *EventContext, state: *const State) !void {
    const visible = try ctx.read(state.show_inspector);
    try ctx.write(state.show_inspector, !visible);
}
```

Mount creates the two signals, registers `double` as a lazy computation, and
binds the buttons to `increment` and a boolean toggle. The counter owns all
three handles. The inspector owns only its text binding and nodes. The host
keeps the callback context stable until the owning scope has finished cleanup.

In the second version, generate the mount and binding functions from markup.
One possible spelling follows. The language still needs a decision on how to
associate the Zig declarations with the template.

```svelte
<Column>
    <Button onclick={increment}>Increment</Button>
    <Text>{count}</Text>
    <Button onclick={toggleInspector}>Inspector</Button>
    {#if show_inspector}
        <Text>{doubled}</Text>
    {/if}
</Column>
```

### Observable behavior

Run the same input script against both versions using a recording renderer.
Compare live node identity, text, operation order, and computation counts.
The two buttons and the count node retain their identities throughout.

| Action | Expected renderer change | Total calls to `double` |
| --- | --- | ---: |
| Mount at zero with inspector visible | Create the controls and show `0` and `0` | 1 |
| Increment twice in one batch | One commit updates the two labels to `2` and `4` | 2 |
| Hide inspector | Remove its text node and dispose its subscription | 2 |
| Increment once | Only the count label changes to `3` | 2 |
| Show inspector | Create a fresh child displaying `6` | 3 |
| Unmount | Remove the subtree and release all component-owned resources | 3 |

## Signals and ownership

The signals library should run in a headless Zig test. Its public surface needs
no knowledge of components, routes, or renderers.

- **Storage.** A host-owned `SignalStore` owns slots. A typed handle selects a
  slot by index and generation within that store. Check store identity and
  generation before access. A recycled slot must reject its old handles.
  A signal holding a slice needs an explicit lifetime or an owned copy.
- **Tracking.** A tracked read records a non-owning edge to the current
  computation. Each successful run replaces the previous dependency set.
  Nested evaluations restore the enclosing tracker, including on error.
  Event handlers can read the current value without subscribing.
- **Invalidation.** A changed write marks direct dependents `DIRTY` and downstream
  consumers `MAYBE_DIRTY`. A read validates upstream versions before recomputing.
  A derived value whose output compares equal keeps its version. Start with
  scalar equality and require an explicit comparison policy for richer values.
- **Scheduling.** Start with one owner thread per store. Batch writes during
  event dispatch. At the outermost commit, validate pending effects against
  their dependencies, run each affected binding once, then flush its operations.
  Derived computations are pure. Detect recursive reads and reject writes
  during evaluation in the first prototype.
- **Disposal.** An `EffectScope` owns child scopes, callbacks, and local slots.
  Mark a closing subtree inactive before draining any more work. Dispose
  children first, run each cleanup while its inputs are still valid, unlink edges,
  and retire owned slots. Queued work checks liveness before calling user code.
  A child may borrow an ancestor's signal. The reverse needs a longer-lived owner.

The dependency graph answers *what might need updating?* The scope tree
answers *who releases it?* A shared dependency can have hundreds of readers
without acquiring a single additional owner.

## Custom renderers and the compiler

Start with a renderer that records semantic operations and maintains a small
node tree. Give it stable node IDs, create/insert/remove operations, text and
property updates, and event dispatch back to the owning scope. A second host
should display the same component in a terminal without edits to the component.

Follow the [renderer contract](../../ARCHITECTURE.md) at the host boundary.
Submit one `ZvOp` buffer through `apply_ops` per changed commit. A retained
tree can consume those operations, perform layout, and deliver one `ZvDrawCmd`
buffer through `submit_frame` per frame. Both buffers and their borrowed data
expire on return. Hosts copy anything they retain. Verify the C and Zig layouts
with size and offset assertions before introducing a foreign host.

Compile markup with a native Zig build tool using `Step.Run` and
`addOutputFileArg`. Emit a nominal `State` declaration separately from
stateless `mount` and binding functions. Lower supported state accesses and
map diagnostics to their original source locations. Use `comptime` for type
checks and specialization. Keep parsing and source generation in the build tool.

This separation also gives [hot reload](../../COMPILER_AND_HMR.md) a stable
place to retain values. At a safe point the host can retire old subscriptions,
rebind new callbacks to compatible slots, and rebuild dependencies. Preserving
a slot alone cannot make a pointer into old guest-owned storage safe.

## How to evaluate the proposal

1. **Signals first.** Test a diamond graph for consistent reads, switch a
   dependency between two sources, dispose a queued effect, and reuse a slot.
   Inject allocation failures during mount and dependency replacement. A failed
   operation must leave a usable graph and release partial allocations.
2. **Handwritten component.** Freeze the trace above as a golden fixture.
   Repeat mount and teardown under `std.testing.allocator`. Measure allocations
   separately for mount, stable updates, branch changes, and teardown. Try
   disabling allocations after warm-up for fixed-size updates with reserved
   capacity. Record the result and capacity limits.
3. **Compiled component.** Match the same trace, compile the emitted Zig,
   and check a malformed template's file, line, and column. Change a label
   and verify that the generated `State` declaration stays identical.
4. **Nested state.** Run the task editor acceptance cases. Add a binding
   after the handlers are written. Verify that it works without editing a
   writer, changing a model type, or registering a dependency by hand.
5. **Independent renderer.** Exercise the same handlers on a terminal. Check
   which host assumptions, if any, escaped into the component or runtime.

Run the suite through `zig build test` on Linux and macOS with zero warnings
and zero leaks. For the comparison with Svelte, pin an upstream version and
run an equivalent component through the same user actions. Compare visible
results and effect lifetimes across platforms. The native operation trace is
specific to our renderer.

For each version, trace one binding from source to a rendered update. List the
source rewrites, generated functions, runtime bookkeeping, and cleanup code it
requires. Include work the component author has to do by hand.

The counter establishes that the graph works. The editor establishes whether
authors can rely on it without maintaining their own change accounting. Report
unsupported aliasing and mutation patterns alongside any reduction in compiler
or runtime complexity. Count a restriction that forces application code to
maintain subscriptions manually as a cost of the design.
