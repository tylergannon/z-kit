> **Independent draft by Claude.** Preserved for comparison. Read [Codex’s corrections](../codex-on-claude.md) and the [joint synthesis](../../leptos-port.md) before adopting its claims. Source paths are portable. Use the [checked file ledger](../../leptos-index/coverage.md) for exact ranges.

# Routes through the corpus

Three independent walks, made after the by-source walk in `10-` and `11-`. Each route is a short ordered list of evidence leaves with the question it answers. Leaf ids resolve in the source maps. A route is "useful" if a porter can follow it top to bottom and know what to build and what to check; that is assessed in `60-coverage-and-gaps.md`.

---

## A. Behaviour routes (what a user of the library does)

### A1. Create a signal, read it in an effect, write it, see the effect rerun
1. `signal()` / `RwSignal::new` — RG-18 L115, RG-24 L124–163 → allocates an `ArcRwSignal` in the arena under the current owner (RG-13 L47–65).
2. Read inside an effect: `Get`/`With`/`Read` compose `Track` + `ReadUntracked` — RG-10 L186–224, L313–342, L379–409. `Track` adds the current observer to the signal's subscriber set and the signal to the observer's source set — RG-10 L104–152, RG-09 L33–99.
3. Write: `Set`/`Update`/`Write` — RG-10 L241–270, L465–572. `Write` returns a `WriteGuard`; the notification happens when the guard is dropped, after the lock is released — RG-27 L355–368.
4. Notify: signal `mark_dirty` walks subscribers — RG-29 L49–74.
5. Effect is woken through the channel and re-runs in its task — RG-42, RG-46 L52–77, RG-41 L168–208.
* Contract tests: RGT-01 `effect_runs`, `dynamic_dependencies`; RGT-05.

### A2. Derive a value and avoid redundant work
1. `Memo::new` — RG-33 L173; inner state starts Dirty, lazily computed — RG-31 L79–94.
2. Read → `update_if_necessary` — RG-31 L149–254; value compared; only a changed value dirties subscribers.
3. Diamond and nesting behaviour — RGT-02 `diamond_problem`, `nested_memos`, `memo_runs_only_when_inputs_change`, `effect_doesnt_rerun_if_memo_didnt_change`.
4. Variants: `Selector` for "is this key selected" at O(changed keys) — RG-34 L88–136; slices — RG-30.

### A3. Scope work to a region of the app and tear it down
1. `Owner::new` / `child` / `with` — RG-11 L152–190, L240–275.
2. Everything created inside registers with the owner — RG-11 L356–380; RG-13 L47–65.
3. `on_cleanup` — RG-11 L349–354.
4. `provide_context` / `use_context` walk the parent chain — RG-14 L10–65, L165–264.
5. Dispose: children → cleanups → arena nodes — RG-11 L668–751.
6. Handles outlive values safely: `try_*` returns `None`, plain accessors panic with a disposed message — RG-10 L68–92, L674–689; RG-13 L104–130.
* Contract tests: RG-11 L753–981; RGT-09.

### A4. React to something asynchronous
1. `AsyncDerived::new(|| future)` — RG-38 L157–250; machinery in `spawn_derived!` — RG-36 L264–458.
2. Reading before ready yields `None`/pending; awaiting gives the value — RG-36 L687–730; RG-39.
3. A dependency change bumps the version and reruns; superseded results are dropped — RG-36 L264–458; RG-37 L67–87.
4. Suspense/transition bookkeeping — RG-35 L94–219; RG-04.
5. Owner disposal cancels polling — RG-36 L229–258; RGT-03 `async_derived_stops_polling_when_owner_disposed`.

### A5. Perform a user-initiated async mutation
1. `Action::new` → `dispatch(input)` — RG-49 L199–226, L265–309.
2. Observe `pending`, `input`, `value`, `version` — RG-49 L446–544.
3. Overlapping dispatches: only the newest may publish — RGT-10.
4. Many concurrent submissions tracked individually — RG-50 L359–366, L492–519, L644–693.

### A6. Hold a nested model and react per field
1. Define a struct, derive accessors — RM-04 (`Store` derive).
2. `Store::new(model)` — RS-04 L712–896.
3. `store.field().subfield()` builds a path — RS-07 L56; RS-06.
4. Read tracks own path + ancestors — RS-05 L51–66.
5. Write notifies own path + ancestors' `children` — RS-05 L86–112; RS-07 L141.
* Contract tests: RS-04 L981–1519.

### A7. Keep a list whose rows have identity
1. `#[store(key: K = …)]` → `KeyedSubfield` — RM-04 L393–412; RS-08 L140–151.
2. Iterate keyed → `AtKeyed` rows with stable path segments — RS-08 L889–962; RS-04 L329–446.
3. Write the list → on guard release keys are refreshed, then notify — RS-08 L383–398, L869–886.
4. A row handle resolves its current index, and refuses when the key is gone — RS-08 L594–638.
* Contract tests: RST-05, RST-06, RST-08, RST-10.

### A8. Replace the model with fresh data but only wake what changed
1. `store.patch(new)` — RS-13 L27–57.
2. Recursion and notification kinds — RS-13 L108–193; derive expansion RM-04 L705–932.
3. Keyed diff — RS-13 L390–489; path resolver uses only existing keys — RM-04 L762–778.
* Contract tests: RST-01, RST-07, RST-09, RST-11; RS-04 L1144–1254.

### A9. Pass reactive things across component boundaries without naming their type
1. `Signal<T>` / `ArcSignal<T>` unify signal, memo, derived fn, stored constant — RG-51 L28–40, L117–209, L448–650.
2. `MaybeProp`, `SignalSetter`, `Callback` — RG-51 L1342, L1770–1838; RG-52.
3. Store fields erased as `Field`/`ArcField` — RS-14, RS-15; and convertible to `Signal` — RS-07 L243–274.

---

## B. Data-flow routes (how one change propagates)

### B1. Push phase: marking
| Step | Evidence |
|---|---|
| Source write releases lock, then calls `notify` | RG-27 L355–368 |
| Signal `mark_dirty` → for each subscriber `mark_dirty` | RG-29 L49–74 |
| Memo as subscriber: becomes Dirty, tells *its* subscribers `mark_check` | RG-31 L101–115 |
| Memo `mark_check`: Clean → Check, propagate check | RG-31 L117–140 |
| Effect as subscriber: set dirty/check flag, wake task via channel | RG-42; RG-46 L52 |
| Immediate effect: runs now (or is queued when inside `batch`) | RG-44 L156–183, L389–410 |

Key property: *only direct subscribers of a changed source become Dirty; everything further down becomes Check.* RGT-12 `dirty_mark_wins_over_check_mark` (L345) pins the precedence.

### B2. Pull phase: validation
| Step | Evidence |
|---|---|
| Effect task wakes, asks `update_if_necessary` under itself as observer | RG-41 L168–208; RG-42 |
| For a Check node: ask each source `update_if_necessary` in order, stop at first that changed | RG-31 L151–184 |
| For a Dirty memo: clear old sources, run function under its owner with cleanup and under itself as observer | RG-31 L207–211; RG-07 L39–43 |
| Compare old and new; if changed, mark subscribers Dirty (skipping the one currently running) | RG-31 L226–240 |
| Signals answer `false` (they have nothing to recompute) | RG-29 L49–74 |

Key property: *an effect downstream of a memo that recomputed to an equal value does not run* — RGT-02 L290, L338. *Source order matters*: RGT-01 L315 and RGT-04 L266 cover reading a derived memo before its source.

### B3. Dynamic dependency turnover
Sources are cleared and re-collected on each run (RG-07 L39–43; RG-31 L207–211; RG-42). Unsubscription uses order-preserving removal (RG-07 L84–93). Tests: RGT-01 L92; RGT-02 L208; RGT-04 L40.

### B4. Coalescing
The channel holds at most one pending wake (RG-46 L52–77); N writes before the task is polled produce one run. `ImmediateEffect` does not coalesce unless wrapped in `batch` (RG-44 L156–183; RGT-04 `test_batch` L231).

### B5. Async value flow
dependency change → `mark_dirty` on async inner (RG-37 L36–64) → wake task → version increment, `loading` true → future polled inside `ScopedFuture` (owner + observer restored on each poll, RG-35 L20–91) → on completion, if version still current, `set_inner_value` (RG-36 L461–471) → `notify_subs` and wake awaiting futures (RG-36 L473–515) → suspense task handle released (RG-35 L181–202).

### B6. Store write flow
field writer obtains root write guard through the parent chain, *untracked* (RS-07 L141) → on release, `triggers_for_path` yields triggers root-first: ancestors' `children`, then own `this` and `children` (RS-05 L86–112) → each trigger notifies as an ordinary `ArcTrigger` (RG-26) → B1.

Why root-first: a parent reader that decides a child no longer exists must run before the child's reader. RST-10 pins this ("removed row … does not run").

### B7. Store read flow
`track_field`: own `this` + own `children` + each ancestor's `this` (RS-05 L51–66). Consequence table:

| Write at | Reader at same path | Reader at descendant | Reader at ancestor | Reader at sibling |
|---|---|---|---|---|
| a path | wakes (`this`) | wakes (it tracks ancestors' `this`) | wakes (it tracks own `children`) | does not wake |

### B8. Keyed write flow
list write guard released → inner guard dropped → `update_keys` recomputes key→slot table (RS-08 L869–886; RS-04 L398–435) → notify (RS-08 L383–398). Rows subscribe on `path + slot`, so reordering does not change any row's path (RST-05 L46).

### B9. Patch flow
walk old and new together; unchanged leaves produce nothing; changed leaf → `Value` at its path; keyed membership/order change → `Structure` at the list path (RS-13 L108–162; RM-04 L780–785); enum discriminant change → replace and `Value` at the enum path (RM-04 L898–904).

---

## C. Lifetime routes (who owns what, and when it ends)

### C1. Value storage
`Arc*` types own their value by reference count (RG-19 L96–101; RG-32 L91–98). Arena types are `Copy` handles (`NodeId`) into a global slot map of boxed values (RG-12 L15–29; RG-13 L12–16); the *owner* that was current at creation holds the node id and removes it on cleanup (RG-11 L356–380, L706–751). A handle can therefore dangle logically; slot-map generations make that detectable (`try_*` → `None`).

### C2. Graph edges
Both directions are weak (RG-08 L26–31; RG-09 L162). A dropped effect or memo is not unsubscribed eagerly from every source; dead entries are pruned when a subscriber set grows past a threshold (RG-07 L71–82). Tests: RG-19 L281–335.

### C3. Owner tree
Parent holds children weakly; child holds parent weakly; whoever holds the `Owner` value keeps it alive (RG-11 L60–64, L629–654). Dead child entries are pruned amortised (RG-11 L356–380, L641–654; tests L753 onward). Dropping the last strong reference runs cleanup (RG-11 L668–704). Cleanup order: child owners, then registered cleanup functions, then arena nodes (RG-11 L706–751). A cleanup function may still read arena values belonging to that owner (test "dropping_owner_held_in_arena_runs_cleanups_accessing_arena").

### C4. Scoped dynamic state
Current owner and current observer are thread-locals restored by drop guards even on panic (RG-11 L551–578, test `with_restores_previous_owner_after_panic`; RG-09 L25–31). Across `await`, `ScopedFuture` re-installs both on every poll (RG-35 L20–91); `WeakScopedFuture` does so only if the owner still exists (RG-03 L167–221).

### C5. Re-run cleanup
Each memo and effect owns a private `Owner`; before each re-run the previous run's children and cleanups are disposed (`with_cleanup`, RG-11 L278–281). `RenderEffect` defers disposal of the previous run until the new run finishes so the new run can reuse old state (`with_deferred_cleanup` + `PreviousRun`, RG-11 L289–334, L587–615; RG-45 L137–247; test `with_deferred_cleanup_disposes_after_run`).

### C6. Guards
Read guards hold a shared lock on the value; write guards hold the exclusive lock and notify *after* releasing it (RG-27 L355–368). Mapped guards carry the parent guard plus a projection (RG-27 L187–228, L372–426). Holding a read guard while writing the same signal deadlocks or panics depending on lock; tests RGT-02 L478, L504 pin memo behaviour with held guards.

### C7. Tasks
Effect tasks end when the sender side is dropped (channel wakes the receiver on drop, RG-46 L23–40) or when the effect is stopped/disposed. `RenderEffect` cancels on drop (RG-45). Async-derived tasks are cancelled through owner cleanup, with special care if cleanup happens during the task's own poll (`POLLING`, RG-36 L224–258). Tests: RG-03 L246–299; RGT-03 L142.

### C8. Pause
`Owner::pause` / `resume` (RG-11 L511–544) stops effects under that owner from running while paused; they catch up on resume. Tests: RGT-01 L202; RGT-04 L130.

### C9. Store lifetime
`ArcStore` = value + trigger map + key map, all reference counted (RS-04 L588–701). Triggers are created lazily per path on first track (RS-05 L151–176) and — as far as the read portions show — live as long as the store. `Store` is an arena handle with owner-scoped disposal (RS-04 L712–896). Key slots of removed keys are not handed to new keys (RST-08 L111).

### C10. Threads
`SyncStorage` values must be sendable; `LocalStorage` values are pinned to their creating thread and refuse access elsewhere (RG-15 L125–197; RGT-11). Memos are designed to tolerate concurrent source changes during computation (RG-31 state variants L28–45; RGT-12). `ImmediateEffect` has a thread-id guard and a recursion run counter (RG-44 L218–387; RGT-04 L181).

---

## Cross-route checklist

| Subsystem | Behaviour route | Data-flow route | Lifetime route |
|---|---|---|---|
| S1 graph core | A1 | B1, B2, B3 | C2 |
| S2 owner/context | A3 | — | C3, C4, C5, C8 |
| S3 arena/storage | A3 | — | C1, C10 |
| S4 signals/guards | A1 | B1 | C6 |
| S5 memo/selector | A2 | B2 | C5 |
| S6 effects | A1 | B1, B2, B4 | C5, C7, C8 |
| S7 async | A4 | B5 | C4, C7 |
| S8 actions | A5 | (B5 by analogy) | C7 |
| S9 wrappers | A9 | — | C1 |
| S10 store core | A6 | B6, B7 | C9 |
| S11 keyed/shape | A7 | B8 | C9 |
| S12 patch | A8 | B9 | — |
| S13 erased fields | A9 | — | C9 |
| S14 derives | A6, A7, A8 | B9 | — |

Every subsystem is reached by at least two independent routes except S9, S13 (no data-flow route of their own; they forward) and S12, S14 (no lifetime of their own).
