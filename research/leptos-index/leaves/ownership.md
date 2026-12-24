# Ownership, arenas and ambient context

Follow the owner that created the value, even when the visible widget moves elsewhere. The walks below deliberately distinguish hiding, replacing, closing and transferring a view. Treat sandboxed arenas and hydration as feature-specific contracts.

## Entering and leaving a scope

The current owner is thread-local and weak. A new owner attaches to the current parent if present. Scoped entry restores the previous owner and optional arena, including during Rust unwinding. Unsetting only clears a matching current owner. Forced cleanup works even with surviving holders. See `reactive_graph/src/owner.rs:L66-L101`, `reactive_graph/src/owner.rs:L152-L189`, `reactive_graph/src/owner.rs:L398-L421` and `reactive_graph/src/owner.rs:L547-L578`.

- [ ] **Maps review** Open a nested route editor inside a trip, cancel a failed import there, then add a bookmark in the trip window. Close the editor. The bookmark survives. Follow creation back to the restored trip owner and check that a queued editor callback cannot keep a closed owner alive. A permanent global owner could pass the visible half alone.
- **Zig risks** Restore the previous scope on every error path. Treat a weak reference as fallible. Avoid cycles between an owner and its registered callbacks.

## Immediate cleanup and deferred replacement

Ordinary cleanup drains children first, then callbacks, then removes owned entries and drops payloads outside the arena lock. Deferred replacement runs the old callbacks first while holding the old children and values for the rebuild. A retained previous run can extend this overlap. See `reactive_graph/src/owner.rs:L668-L703`, `reactive_graph/src/owner.rs:L710-L750`, `reactive_graph/src/owner.rs:L283-L334`, `reactive_graph/src/owner.rs:L590-L614` and `reactive_graph/src/owner.rs:L946-L962`. Reentrant disposal and release of nested values appear in `reactive_graph/tests/cleanup.rs:L31-L64` and `reactive_graph/tests/cleanup.rs:L67-L88`.

- [ ] **Maps review** Replace a selected stop’s detail view while retaining cursor selection. Observe the old input listener disconnect before replacement, then follow the new view reading the earlier selection before release. On closing the whole pane, observe the nested editor disconnect while its parent resources are live. Confirm both previous generations eventually release and the trip remains usable. A permanent selection cache would bypass deferred cleanup.
- **Zig risks** Allow callbacks to reenter without holding collection locks or invalidated iterators. Reserve teardown capacity before it is needed. On failed replacement, account separately for old and partially created resources.

## Pause, resume and descendants

Pause and resume walk descendants. Missed effect notifications do not automatically replay on resume. Explicit child creation inherits the paused flag, while ordinary construction initializes it to false. See `reactive_graph/src/owner.rs:L505-L544`, `reactive_graph/src/owner.rs:L240-L261` and `reactive_graph/src/owner.rs:L168-L185`.

- [ ] **Maps review** Pause spoken navigation in a split window while keeping the silent map live. Pass two turns, resume during a quiet stretch and then pass a third. Only the third instruction sounds in the resumed pane. Inspect the paused owner and nested instruction effects. A muted speaker that continues generating announcements would fail this review.
- **Zig risks** Distinguish pause from retirement. Handle descendants created during suspension. A partially completed traversal must not leave inconsistent effective state.

## Arena registration, typed access and reuse

The arena is a slot map of erased values. Insertion registers the key with a live current owner when available. Explicit disposal removes it directly. Owner lists prune dead keys and weak children at capacity boundaries. Synchronized storage downcasts on access. See `reactive_graph/src/owner/arena.rs:L15-L29`, `reactive_graph/src/owner/arena_item.rs:L47-L64`, `reactive_graph/src/owner/arena_item.rs:L126-L145`, `reactive_graph/src/owner/storage.rs:L65-L95`, `reactive_graph/src/owner.rs:L356-L380` and `reactive_graph/src/owner.rs:L640-L654`.

- [ ] **Maps review** Open and discard pin popovers in a long-lived trip. Deliberately revisit a slot that held an earlier popover. A delayed rename from the old popover cannot alter the new one. Inspect the generation check and the owner’s retained keys after repeated churn. A never-reused pool or unlimited dead-key list masks a lifetime failure.
- **Zig risks** Handle failed registration after allocation. Check type, generation and arena before casting. Ensure erased allocations retain correct destruction and alignment information.

## Sandboxed arenas during asynchronous work

With sandboxing enabled, futures and streams reinstall the captured arena for each poll. Two independent arenas may contain equal keys. Correct cleanup restores the caller even when callbacks own values from the other arena. See `reactive_graph/src/owner/arena.rs:L145-L154`, `reactive_graph/src/owner/arena.rs:L197-L227`, `reactive_graph/tests/sandboxed_arena.rs:L19-L46` and `reactive_graph/tests/sandboxed_arena.rs:L235-L265`.

- [ ] **Maps review** Open independent trip workspaces with the same first slot occupied by different place names. Alternate delayed imports, then close the second workspace during a callback originating in the first. Inspect the active arena during each continuation and destructor and again upon return. The first name must remain intact. Separate windows using one global store cannot establish sandbox parity.
- **Zig risks** Restoring only a thread-local owner can leave the wrong arena installed. An async continuation may outlive its arena. Same index and generation can collide across arenas.

## Local storage and thread affinity

Local storage checks the origin thread before fallible borrow, replacement and removal. A failed off-thread take leaves the value in place. The optional local wrapper has a stricter contract for occupied updates and takes, which can panic on the wrong thread. See `reactive_graph/src/owner/storage.rs:L131-L196`, `reactive_graph/src/send_wrapper_ext.rs:L116-L148` and `reactive_graph/tests/local_storage_off_thread.rs:L13-L56`.

- [ ] **Maps review** Decode map tiles in the background while closing and reopening a layer. Follow the worker’s handoff to the UI thread. Inspect a refused off-thread lookup of a live local preview and verify the UI can still retrieve the same value. Merely routing all work onto one thread leaves the refusal behavior unproven.
- **Zig risks** Preserve creator-thread checks during destruction as well as lookup. Queue owned results independently of renderer objects. Recheck target liveness on receipt.

## Nonreactive stored values and typed context

Shared and arena stored values support guarded reads, writes and consuming extraction without graph edges. Typed contexts support lookup, borrowing, change and removal at the nearest matching owner. Explicit bidirectional lookup can also search descendants breadth-first. See `reactive_graph/src/owner/arc_stored_value.rs:L91-L134`, `reactive_graph/src/owner/stored_value.rs:L127-L177`, `reactive_graph/src/owner/context.rs:L10-L94` and `reactive_graph/src/owner/context.rs:L438-L459`.

- [ ] **Maps review** Give one pane a local distance-unit override. Compare scale bars, remove the override, then request a fresh measurement. It inherits the trip default. Follow the nearest provider, and inspect a parent export command finding a child-provided legend. Update an internal tile cache held as a stored value. No view should subscribe merely by reading that cache. A manually threaded global preference cannot demonstrate lookup semantics.
- **Zig risks** Use consistent type identity across components. A borrowed context cannot escape a provider being destroyed. Releasing the last parent during lookup must not deadlock.

## Hydration context boundary

Optional shared contexts provide scoped serialization IDs during hydration and restore the prior mode after a normal nested call. See `reactive_graph/src/owner.rs:L192-L207`, `reactive_graph/src/owner.rs:L440-L476` and `reactive_graph/src/owner.rs:L481-L502`.

- [ ] **Maps review** If a compatible shared route preview is ever hydrated, open two nested panes that consume the same kinds of records. Check scoped IDs during hydration and ordinary allocation inside an excluded subview, then confirm the original mode resumes. Native file import alone cannot demonstrate this. Record this scope as excluded or unproven for the standalone desktop application.
- **Zig risks** Avoid ID collisions across requests. Restore context after failed nesting. Keep browser-specific ownership outside the native graph.
