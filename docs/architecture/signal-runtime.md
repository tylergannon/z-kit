# Signal runtime for Z-Kit Native

**Proposed synchronous contract.** One host-owned store serves both compiled
components and hand-written native views. The first test is adding a second
reader without changing a writer. One command changes the model once, and
every live reader sees a consistent result at commit.

## Where the code belongs

| Owner | Responsibility |
| --- | --- |
| Compiler | Resolve declarations in `.zui` scripts and expressions and opt-in `.zui.zig` modules. Instrument supported reads and writes, generate computations and register each with its owner. Preserve ordinary local snapshots. Diagnose unsupported mutable escapes at the original source location. |
| Signal runtime | Own source values, track reads, invalidate subscribers, validate lazy results, order pending work and cancel it on disposal. |
| UI runtime | Match keys, create and move branches, update the current item for a retained row, own listeners and nodes, and submit one renderer batch. |
| Host | Own the store, drive event batches and manage model lifetimes across mounts. |

The concurrent Q027 keyed editor already implements a specialized
`SignalStore`. Its `get(id, reader)` tracks reads and `get(id, null)` handles
events. Generalize that distinction and its generational slots. Replace its
single reader per source and two dependencies per effect with many-to-many
tracking. Keep its keyed list and renderer as the integration client.

## Operations generated code needs

These are roles and behaviors. Exact Zig signatures and storage layout are open.

| Concept | Contract |
| --- | --- |
| `SignalStore` | One owner thread. Check store identity, slot, generation and type on access. Reject stale and foreign handles, including pending work. |
| `SignalId(T)` | Identifies a writable source. Reading in a computation records a dependency. An event can read without subscribing. A changed write advances its version and invalidates all subscribers. |
| `DerivedId(T)` | Identifies a pure, cached computation. Evaluate on demand, including when read after a write in the same event. An equal result retains its version. |
| `EffectScope` | Owns child scopes, local slots and registered effects. Dependencies are non-owning. A host model may outlive its view. |
| Effect | A scoped callback for structural work, a binding or a post-commit action. Queue each live effect at most once per batch. Registering two readers of one source requires no change to the source. |
| Batch | One outer event may contain nested edits. Writes are visible immediately. Defer publication to the outermost flush. Batching alone provides no rollback. |

Start with scalar equality. Require an explicit equality and ownership policy for
other types. A borrowed pointer into a live row lasts only for the synchronous
operation. Capture stable identity and own any retained bytes when queuing an
edit. A replaceable save also needs a policy for superseding older commands
on the same object, as the [autosave test](../../research/reviews/023-scenarios/events/REVIEW.md) shows.

## One flush

1. **Invalidate.** Mark direct readers dirty and transitive readers possibly
   dirty. A later indirect invalidation cannot downgrade a dirty reader.
2. **Validate on demand.** For a possibly dirty reader, check dependencies in
   their previous read order, refreshing upstream derived values as needed.
   Stop at the first changed version and rerun. A successful run replaces
   the whole dependency set even when the result stays equal. Restore the
   enclosing tracker on every exit. Reject cycles and writes in pure readers.
3. **Resolve structure before binding values.** Let the UI update parent
   branches and their item sources before visiting children. Skip retired
   scopes. Recheck liveness before invoking any queued callback. Evaluate
   remaining bindings against the settled model and suppress equal outputs.
4. **Commit once.** Give the UI one coherent set of changes. Run user effects
   after a successful commit. Schedule any writes from those effects for a
   subsequent batch. Avoid recursive flushes.

On a failed tracked read, discard partial dependencies, keep the last successful
set, leave the reader retryable and publish no partial result. A failed first
mount must release its allocations. Disposal first marks the whole subtree
inactive, then cleans up children before parents while their inputs are valid,
disconnects edges and retires owned slots. UI cleanup releases native resources.

## First acceptance tests

| Sequence | Required observation |
| --- | --- |
| Run [Counts.zui](../../research/proofs/028-binding-baseline/Counts.zui) with the bindings in either order | One toggle of an urgent task publishes both counts together. Two cancelling toggles publish nothing. Compare each batch with the full recomputation control. |
| Switch between equal titles, then edit each title | Zero publications on switch. Only the new title triggers a rerun. |
| Feed one source through two derived paths into one binding | A batch changing the source twice produces one consistent final result. An unused derived remains unevaluated. |
| In the keyed editor, replace a task under the same key, then edit | The retained field and a second independent title reader follow the replacement. The retired title has no readers. |
| Delete a dirty row, reuse a slot, then flush and remount | No retired callback runs. View subscriptions disappear on unmount. The host model survives. |
| Fail allocation during mount and dependency replacement | No leaked edges or values under `std.testing.allocator`. Retry sees the current model. |

Use the [Svelte graph](../../research/svelte-index/reactivity/graph.md),
[effect lifetime](../../research/svelte-index/reactivity/effects.md) and
[batch](../../research/svelte-index/reactivity/batches.md) references to check
ordering and dependency changes. Keep asynchronous overlapping batches, concrete
edge storage, pointer instrumentation strategy and incremental loop optimization
open. None is required to run these tests.
