> **Independent draft by Claude.** Preserved for comparison. Read [Codex’s corrections](../codex-on-claude.md) and the [joint synthesis](../../leptos-port.md) before adopting its claims. Source paths are portable. Use the [checked file ledger](../../leptos-index/coverage.md) for exact ranges.

# Port proposal — Zig 0.17.1, standalone library

A proposal in prose. No code is supplied and none has been written. Identifier names are given so a later port can be checked against upstream names.

## 0. Verification caveat about the toolchain

I was restricted to the cached Rust sources. I did not consult Zig 0.17.1 documentation and make **no claim about specific 0.17.1 standard-library APIs**. The proposal relies only on long-standing language facts: no destructors, no closures, no traits, no procedural macros, comptime reflection over struct/union fields, `defer`/`errdefer`, explicit allocators, thread-local variables. Before slice 1 a human or agent must confirm against the real toolchain: (a) the thread-local story on the target platforms, (b) the lock and atomic primitives available, (c) whether the standard I/O/concurrency interface offers anything the executor seam (§ 5) should adapt to. The design below is deliberately insulated from the answers.

## 1. Principles (in priority order)

1. **Faithful first, idiomatic later.** Same module boundaries, same names, same state machines, same ordering of side effects. Awkward Zig is accepted in the first port.
2. **Standalone.** The library depends on the Zig standard library only. It knows nothing of ZUI, Z-Kit, windows, rendering or networking. Two seams face outward: an *executor* (who runs tasks) and an *allocator*.
3. **Every deviation is written down with its upstream line** (§ 4 table) so the second application and later reviewers can challenge it.
4. **Distinct stance of this proposal:** make the things Rust enforced at compile time *observable at run time in debug builds* — a small built-in ledger (live guards, live owners, live nodes, live tasks, observer depth) that the library asserts on and that an application can display. This is the replacement for the borrow checker and for `Drop`, and it is what makes the human acceptance decisions in `50-slices.md` possible. It is part of the library, not new infrastructure.

## 2. Module layout (mirrors upstream one-to-one)

Two packages in one repository, each buildable alone: `reactive_graph` and `reactive_stores` (the latter depends on the former). The derive crate becomes a comptime module *inside* `reactive_stores` (justified in § 4.3).

| Upstream file | Zig file | Notes |
|---|---|---|
| `reactive_graph/src/lib.rs` | `reactive_graph/src/root.zig` | Re-exports, `prelude` namespace, `spawn*` helpers, `log_warning`. |
| `graph.rs`, `graph/{node,sets,source,subscriber}.rs` | `graph.zig`, `graph/{node,sets,source,subscriber}.zig` | Same type names: `ReactiveNode`, `ReactiveNodeState`, `SourceSet`, `SubscriberSet`, `AnySource`, `AnySubscriber`, `Observer`. |
| `traits.rs` | `traits.zig` | Comptime mixins named after the traits (§ 4.1). |
| `owner.rs`, `owner/*.rs` | `owner.zig`, `owner/{arena,arena_item,context,storage,stored_value,arc_stored_value}.zig` | |
| `signal.rs`, `signal/*.rs` | `signal.zig`, `signal/{arc_rw,arc_read,arc_write,rw,read,write,trigger,arc_trigger,guards,mapped,subscriber_traits}.zig` | |
| `computed.rs`, `computed/*.rs` | `computed.zig`, `computed/{inner,arc_memo,memo,selector}.zig`, `computed/async_derived/{mod→async_derived_mod,arc_async_derived,async_derived,inner,future_impls}.zig` | |
| `effect.rs`, `effect/*.rs`, `channel.rs` | same names `.zig` | |
| `actions/*.rs`, `transition.rs`, `wrappers.rs`, `callback.rs`, `signal_or_fn.rs`, `into_reactive_value.rs`, `trait_options.rs`, `diagnostics.rs` | same names `.zig` | |
| `signal_fn.rs`, `send_wrapper_ext.rs`, `serde.rs` | *not ported* | § 6. |
| (new) | `executor.zig` | Stand-in for the external `any_spawner` dependency. |
| (new) | `sync.zig`, `rc.zig` | Stand-ins for `Arc`/`Weak`, `RwLock`, `guardian`. Small; they replace dependencies, not upstream modules. |
| `reactive_stores/src/*.rs` | `reactive_stores/src/{root,store_field,path,subfield,keyed,iter,option,deref,len,patch,field,arc_field,signal_or_fn}.zig` | |
| `reactive_stores_macro/src/lib.rs` | `reactive_stores/src/derive.zig` | Comptime generator for accessors and patch. |

Tests keep upstream file names and test names (as a later deliverable), so a failing Zig test points at one cited Rust test.

## 3. The central problem: no `Drop`

Places where upstream correctness depends on a destructor, and the proposed Zig rule:

| Upstream reliance | Evidence | Zig rule |
|---|---|---|
| Write guard notifies after unlocking | RG-27 L355–368 | Guards have an explicit `release`. Closure-style `update`/`set` remain the recommended path and release internally. Debug ledger asserts zero live guards whenever control returns to the executor and whenever an owner is cleaned up. |
| Observer restored | RG-09 L25–31 | Swap functions return the previous state; every library call site pairs it with `defer`. No public API exposes an unpaired swap. |
| Owner restored | RG-11 L551–578 | Same pattern; `with` takes a function and context so users never pair manually. |
| Owner cleanup on last reference | RG-11 L668–704 | Reference counted handle with explicit `deinit`; cleanup runs when the count reaches zero, in upstream order. Arena handles stay `Copy` and need nothing. |
| Keyed write guard: unlock → refresh keys → notify | RS-08 L383–398 | One release function containing the three steps in order. |
| Task handle released (suspense count) | RG-35 L181–202 | Explicit release; ledger counts live handles. |
| Channel sender dropped wakes receiver | RG-46 L23–40 | Explicit close on sender deinit. |
| Render effect cancelled on drop | RG-45 | Explicit `deinit`; owner-scoped effects are cancelled by owner cleanup as upstream. |
| Values stored in signals/memos/stores are dropped | throughout | Each generic container takes an optional comptime-known destructor for its payload (convention: a `deinit` declaration on the type, detected at comptime). Plain data needs nothing. |

**Deviation that cannot be avoided:** Rust restores owner/observer during panic unwinding (test `with_restores_previous_owner_after_panic`). Zig panics do not unwind. Equivalent tests are dropped and the difference documented; error returns are covered by `defer`.

## 4. API shape and justified deviations

### 4.1 Traits → comptime mixins with identical method names

Each upstream trait becomes a comptime function that, given a type supplying the primitive operations, provides the derived ones with the same names and layering: a type that can `track` and `tryReadUntracked` gains `read`, `with`, `get` and their `try`/`untracked` forms; a type that can `tryWrite` and `notify` gains `update`, `tryMaybeUpdate`, `set`. Method names follow upstream with Zig casing (`try_read_untracked` → `tryReadUntracked`); nothing is renamed otherwise.

*Why this and not hand-written methods per type:* upstream guarantees uniform behaviour by blanket impls (RG-10); copying methods per type invites drift (risk S4-3).

*Deviation:* Rust `Option`-returning `try_*` map to Zig optionals; the non-`try` forms panic with the upstream disposed-value message (RG-10 L674–689).

### 4.2 Closures → context plus function

Every upstream `impl Fn` parameter becomes a comptime-typed callable where the library can monomorphise (memo function, effect function, update closure), and a boxed pair (context pointer, function pointer, destructor) where upstream boxes (`Callback`, derived signals, `ArcField`). The zero-or-one-parameter effect trick (RG-43) is expressed by inspecting the function's parameter count at comptime.

### 4.3 Derive macro → comptime reflection with a single accessor

*Unavoidable:* Zig cannot synthesise named methods. Upstream `store.route().waypoints()` becomes `store.field(.route).field(.waypoints)`: one generic accessor taking the field name as an enum literal, defined once for anything that is a `StoreField` over a struct — the analogue of the blanket impl at RM-04 L250–261. Return types are the upstream ones (`Subfield`, `KeyedSubfield`).

* Path segment = declaration index of the field (as RM-04 L427–436). One shared comptime numbering function serves accessors and patch (risk S12-2).
* Field options (`key`, `skip`, custom patch function) live in one conventionally named declaration on the model type; unknown option names or two modes on a field are compile errors (mirrors RM-04 L416–423).
* Enum variants (Zig tagged unions): `is(.variant)` returns a tracked bool (RM-04 L468–498); `variantField(.variant, .payload_field)` returns an optional `Subfield` built with the presence predicate (RM-04 L524–553). Segment = index within the variant.
* Tuple-struct fields (`field0`…) map to Zig tuple indices.

*Why inside `reactive_stores` instead of a third package:* the Rust split exists only because procedural macros must be separate crates.

### 4.4 `Arc`/`Weak`, locks, thread safety

A small reference-counting module provides strong/weak handles with a separately allocated control block (needed for identity, risk S1-1). Locks come from the standard library. **Send/Sync cannot be expressed**; upstream's `SyncStorage`/`LocalStorage` split (RG-15) is kept as two storage strategies with the same names. `LocalStorage` keeps its runtime thread check. A build option selects single-threaded mode in which locks compile to debug-only re-entrancy checks; **the Maps slices use single-threaded mode until slice 10**, but the state machines (memo "running" states, RG-31 L28–45) are ported in full from the start so that threading is switched on, not designed in, later.

### 4.5 Allocation and failure

Upstream allocates freely and aborts on exhaustion. Proposal: the library takes one allocator at initialisation of a *runtime* object that also holds the arena and executor reference (this replaces Rust's process globals and makes the upstream `sandboxed-arenas` feature the default shape rather than an option — a deviation, justified because Zig has no implicit global allocator and because tests need isolation). Constructors that allocate return error unions. Read paths that upstream cannot fail but which allocate (subscription insertion, lazy trigger creation — risk S10-3) treat allocation failure as fatal, documented, to keep read signatures upstream-shaped.

Thread-local "current owner" and "current observer" remain thread-locals as upstream; the runtime is reachable from the current owner.

### 4.6 Guards

`ReadGuard`, `Plain`, `Mapped`, `WriteGuard`, `UntrackedWriteGuard`, `MappedMut` and the `Arc` variants keep their names. Each exposes a pointer accessor and `release`; `WriteGuard` keeps `untrack` (RG-27 L260–325). The read-guard family is unified behind a tagged union where upstream uses `custom_try_read` (risk S9-3).

### 4.7 Summary of deviations

| # | Deviation | Forced by | Upstream evidence |
|---|---|---|---|
| D1 | Explicit `release`/`deinit` everywhere | no destructors | § 3 table |
| D2 | No restore-after-panic | no unwinding | RG-11 test L753+ |
| D3 | `field(.name)` accessor instead of generated methods | no decl generation | RM-04 L214–261 |
| D4 | Options declared on the model type instead of attributes | no attributes | RM-04 L187–202, L934–972 |
| D5 | Runtime object instead of process globals | explicit allocation | RG-12 L24–29 |
| D6 | Poll-based task objects instead of `async` blocks | § 5 | RG-41, RG-36 |
| D7 | Send/Sync reduced to runtime checks and documentation | no auto traits | RG-15 |
| D8 | Explicit constructors instead of `From`/`Into` | no implicit conversion | RG-51 L719–1115 |
| D9 | Payload equality and destructor supplied by convention on the type | no `PartialEq`/`Drop` traits | RG-32 L113–131 |
| D10 | `signal_fn` call sugar absent | language | RG-54 |
| D11 | Allocation failure on read paths is fatal | infallible upstream reads | RS-05 L151–176 |

## 5. Async without assuming language support

Upstream needs three things from its environment: spawn a task, wake a task, run tasks later. Proposal:

* `executor.zig` defines the seam with the upstream `any_spawner` vocabulary: `spawn`, `spawn_local`, `tick`, `poll_local`. The library ships one trivial single-threaded queue executor so tests and the first Maps slice need nothing else. An application installs its own by filling a small function table; Maps' frame loop calls "run until idle" once per frame.
* A *task* is a library-defined object with a step function returning pending/ready and a waker handle. Effects are tasks whose step is: wait for the channel flag; if set, run `update_if_necessary` under the effect's observer; loop (transcribing RG-41 L168–208). The channel is a flag plus a stored waker (RG-46).
* `ArcAsyncDerived` wraps a *user future* expressed in the same task interface. The user's asynchronous operation (a network request in Maps) is supplied as an object with a poll function; completion from another thread calls the waker, which enqueues the task on the executor's thread. Owner and observer are installed around every step (the `ScopedFuture` rule, RG-35 L20–91).
* `ReadyFuture`/`AsyncDerivedFuture`/`RefFuture` (RG-39) become poll objects with the same names, so a task can await a derived value.

This costs ergonomics (users write poll objects) and is the proposal's most debatable choice. It is chosen because it is verifiable from the Rust source alone and does not bind the library to one I/O model; an adapter to whatever 0.17.1 provides can be added without changing the graph.

## 6. Deferred or excluded, with reasons

| Item | Evidence | Disposition |
|---|---|---|
| `hydration` feature, `new_root`, shared-context helpers | RG-11 L199–218, L424–503 | Excluded: server rendering concern, no desktop meaning. |
| `serde` features | RG-57, RS-17 | Excluded: the app serialises plain model values. |
| `subsecond` hot-patch feature | RG-01 | Excluded. |
| `tracing` feature | RG-01 | Replaced by the debug ledger. |
| `signal_fn.rs`, `nightly` function-call sugar | RG-54 | Excluded (D10). |
| `sandboxed-arenas` | RG-12 L118–228; RGT-13 | Subsumed by D5; RGT-13 cases become runtime-isolation tests later. |
| `slotmap` store feature | RS-16 | Deferred until a container of that kind is needed. |
| `send_wrapper_ext.rs` | RG-58 | Folded into `LocalStorage`. |
| `ToStream`/`FromStream` | RG-10 L575–645 | Deferred to after slice 7 (needs the task interface). |
| `new_isomorphic`, `effects` feature gating | RG-41 L403–445 | Collapsed: effects always enabled on desktop. Names kept as aliases only if the second app needs them. |

## 7. Independence checks for the library

A reviewer confirms standalone status by: building the two packages with no other package on the path; searching the library for any UI, windowing, map or network identifier; confirming the only inward seams are allocator and executor; confirming the debug ledger exposes counts only (no rendering).
