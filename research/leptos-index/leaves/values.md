# Public values, callbacks and runtime boundaries

Use this leaf when a map control accepts several kinds of input, when state crosses a task or file boundary, or when an apparently correct screen hides missing subscriptions.

## Public surface and feature selection

The crate distinguishes writable sources, computations that both observe and publish, and effects. Its prelude exposes traits and conversions. Effects, serialization, sandboxed arenas, hydration and tracing are separate feature decisions. Nightly detection and the shared build recipe are packaging concerns. See `reactive_graph/README.md:L1-L14`, `reactive_graph/src/lib.rs:L75-L107`, `reactive_graph/Cargo.toml:L49-L57`, `reactive_graph/build.rs:L1-L8` and `reactive_graph/Makefile.toml:L1-L1`.

- [ ] **Maps review** Follow an actual zoom control through the public library boundary to the derived scale and visible scale bar. Confirm the graphical build enables the relevant effects, and that the application can obtain a derived scale for a saved preview without mounting that bar. Record the feature set being reviewed. A compiler flag or package recipe alone has no visual proof.
- **Zig risks** Feature selection can silently disable updates. Avoid a second graph instance when importing the same package through multiple modules.

## Value wrappers and input conversion

One readable wrapper can represent a read signal, a memo, a computed closure or a stored constant. Custom reads avoid invoking a derived closure twice. The guard can own the result. The arena path clones the inner handle before calling user code. Conversions accept ordinary values and other reactive inputs, including an explicit string ownership conversion. See `reactive_graph/src/wrappers.rs:L28-L40`, `reactive_graph/src/wrappers.rs:L382-L419`, `reactive_graph/src/wrappers.rs:L522-L541`, `reactive_graph/src/wrappers.rs:L1624-L1634`, `reactive_graph/src/wrappers.rs:L1181-L1204` and `reactive_graph/src/into_reactive_value.rs:L87-L127`.

A callable input can be a signal or closure. The Rust invocation shortcut depends on a layout assumption. The behavior to preserve is the underlying tracked read or write. See `reactive_graph/src/signal_or_fn.rs:L1-L24`, `reactive_graph/src/signal_fn.rs:L17-L40`, `reactive_graph/src/signal_fn.rs:L216-L218` and `reactive_graph/src/signal_fn.rs:L314-L329`.

- [ ] **Maps review** Use the same caption control for a static map credit, editable place name, memoized route length and formatted camera location. Pan, rename and change route separately. Inspect the common input path. Only relevant labels respond, a static label gains no dependencies and one tracked read evaluates its formatting closure once. Four specialized widgets would bypass this contract.
- **Zig risks** Distinguish owned formatting results from borrowed guards. Release arena borrows before callbacks. Keep closure context alive without relying on Rust closure layout.

## Optional input versus failed access

An absent optional reader is a successful read with no value. A present reader that fails is a failed outer read. An optional property may itself carry a signal whose current value is empty. The latter can still subscribe. See `reactive_graph/src/trait_options.rs:L19-L28`, `reactive_graph/src/trait_options.rs:L88-L99`, `reactive_graph/src/trait_options.rs:L207-L221` and `reactive_graph/src/wrappers.rs:L1342-L1346`, `reactive_graph/src/wrappers.rs:L1385-L1411`.

- [ ] **Maps review** Compare a static place card without arrival information to a route card awaiting an estimate. Both start blank. Only the latter fills in when the estimate arrives. Close the route card and inspect a delayed access through its old reader. Confirm it reports failed access separately from a valid empty estimate.
- **Zig risks** Flattening optional layers too early hides disposal. A temporary empty field must retain subscriptions when a live source exists.

## Setters, callbacks and identity

A setter may forward a write, invoke a mapped function or do nothing. Its fallible form can return the unused input. Nonreactive setters also return unused input on guard failure. Local and shared callbacks wrap stored functions and support fallible invocation. Matching uses underlying allocation identity. Shared signal, memo and stored value clones must compare and hash consistently. See `reactive_graph/src/wrappers.rs:L1805-L1846`, `reactive_graph/src/traits.rs:L824-L875`, `reactive_graph/src/callback.rs:L69-L95`, `reactive_graph/src/callback.rs:L154-L176`, `reactive_graph/src/callback.rs:L212-L230` and `reactive_graph/tests/hash_eq_contract.rs:L22-L72`.

- [ ] **Maps review** Reuse a place editor for a writable bookmark, a private draft with a mapped save command and a read-only shared route. Confirm the shared route ignores the edit and returns the unused title to the caller. Rebuild the toolbar, then use a copied handle to find an existing binding. Two equal-titled trips need distinct registrations. Retire one while its save dialog is open and confirm the old callback cannot run against the other.
- **Zig risks** A function pointer alone loses capture identity. Own rejected text exactly once. Hash the stable underlying identity even after moving handle copies.

## Serialization and reconstruction

The optional serializer reads current values through tracked access. An omitted property serializes as absent data. Decoding writable signals creates new sources, while decoding a generic readable signal yields a stored value. See `reactive_graph/src/serde.rs:L10-L46`, `reactive_graph/src/serde.rs:L76-L103` and `reactive_graph/src/serde.rs:L105-L139`.

- [ ] **Maps review** Keep a live share preview open, edit the title and route, export, then import into a second window. Inspect the preview’s dependencies acquired by serialization. The exported data contains values alone. The imported editable source is independent and a restored computed caption remains a snapshot until explicitly rebound. Check that the application exercised the library adapter instead of hand-copying fields.
- **Zig risks** Preserve borrowed data through serialization or copy it before yielding. On partial decoding failure, release newly registered values. Avoid accidentally persisting process-local identity.

## Streams into and out of signals

An incoming stream feeds a latest-value signal initially empty, with shared and local spawning variants. An outgoing stream uses an isomorphic effect, an unbounded channel and an owner cleanup that closes that channel. This is observation of current state, with no promise to record every intermediate write. See `reactive_graph/src/traits.rs:L585-L605` and `reactive_graph/src/traits.rs:L619-L645`.

- [ ] **Maps review** Start a recorded GPS feed, create the outgoing stream under a dedicated export owner, clean up that owner while a consumer is still listening and keep moving. Inspect the initial missing fix, subsequent marker updates and closure of the outgoing channel after any backlog drains. The marker continues. Confirm the exporter subscribes through the library and receives no direct feed from GPS. In a separate run drop just the receiver and inspect that the producer effect can still attempt a send until its owner is cleaned up. Track the input task’s own lifetime separately.
- **Zig risks** Live samples may reference reused input storage. Slow export can grow an unbounded queue. Closing a channel and cancelling an upstream producer are distinct operations.

## Task spawning, context and cancellation

A plain task can inherit an arena. A scoped local task also carries the owner and observer without promising cancellation. The cancellable variant registers an abort on cleanup and uses a weak existing owner or an owned fallback root. Each poll reenters its scope. See `reactive_graph/src/lib.rs:L133-L165`, `reactive_graph/src/lib.rs:L185-L221` and `reactive_graph/src/lib.rs:L223-L244`.

- [ ] **Maps review** Start a trip-level offline download and a pane-local preview. Switch to a second trip while both are waiting, then close only the first preview. Confirm the download finishes under the first trip’s context and no preview task remains alive solely through its own capture. Inspect cancellation and post-wait ownership. Ignoring a late painting callback while work keeps running is insufficient.
- **Zig risks** A continuation must own its inputs. Cancellation can race completion. Restoring only the owner can leave the wrong observer collecting dependencies.

## Diagnostics and intentional sampling

In debug builds with effects, a tracked access outside observation can warn with its definition and call sites. A scoped guard suppresses that warning, including during individual future polls. Resource-load suppression is a separate thread-local flag. See `reactive_graph/src/traits.rs:L112-L136`, `reactive_graph/src/traits.rs:L665-L689`, `reactive_graph/src/diagnostics.rs:L31-L53`, `reactive_graph/src/diagnostics.rs:L69-L95` and `reactive_graph/src/lib.rs:L112-L130`.

- [ ] **Maps review** In a diagnostic build compare a deliberate camera snapshot with an accidentally sampled live caption. Inspect a warning that identifies both the source and misuse. After the snapshot or an asynchronous export returns, verify a later accidental read still warns. Check the independent resource suppression flag during offline preview. Record any unexercised diagnostic path as open.
- **Zig risks** Preserve useful caller locations across adapters. Restore nested warning state on every exit. Warning suppression must never alter subscriptions.
