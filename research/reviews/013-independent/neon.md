> [Review overview](README.md) · Neon · Independent reviewer assessment. See the overview for follow-up checks and editorial notes.

# Independent Review: Z-Kit Native Reactive UI Experiment (`013-mixed-calls` + `011-observed-writes`)

Reviewed against architectural intent in [zig-ui.md](../../../docs/architecture/preliminary/zig-ui.md) and [README.md](../../../docs/architecture/preliminary/README.md), covering [013-mixed-calls](../../../research/proofs/013-mixed-calls/README.md), its generated outputs ([generic.zig](../../../research/proofs/013-mixed-calls/zig-out/generic.zig), [concrete.zig](../../../research/proofs/013-mixed-calls/zig-out/concrete.zig)), and the shared [011-observed-writes/runtime.zig](../../../research/proofs/011-observed-writes/runtime.zig).

Throughout this review, **Observations** are facts directly verified in the read source/generated files; **Predictions** are inferences about scaling, integration, or unmeasured behavior.

---

## Top 3 Most Effective Design Choices (Ranked)

### 1. Compile-Time Path-Specialized `Ref(T, path)` + `anytype` Generic Helper Lowering with Direct-Call Verification
- **Concrete Local Evidence (Observations):**
  - [runtime.zig](../../../research/proofs/011-observed-writes/runtime.zig#L183-L237): `span()` and `childId()` assign preorder field IDs at `comptime`, encoding the entire ancestor path in `Ref(T, path)` with zero runtime path hashing or reflection.
  - [access.zig](../../../research/proofs/013-mixed-calls/access.zig#L4-L37) and [lower.zig](../../../research/proofs/013-mixed-calls/lower.zig#L104-L120): Generic mode emits `anytype` parameters guarded by `comptime Access.check(Expected, @TypeOf(p))`, reducing generated helper declarations from 10 ([concrete.zig](../../../research/proofs/013-mixed-calls/zig-out/concrete.zig#L85-L135)) to 4 ([generic.zig](../../../research/proofs/013-mixed-calls/zig-out/generic.zig#L85-L103)).
  - [ui.zig](../../../research/proofs/013-mixed-calls/ui.zig#L2-L3) and [inspect_calls.py](../../../research/proofs/013-mixed-calls/inspect_calls.py#L17-L70): The same [mixed.ui.zig](../../../research/proofs/013-mixed-calls/mixed.ui.zig) compiles as ordinary Zig (`State(T) = T`), and LLVM IR inspection verifies 10 direct-call definitions with a deliberately indirect `probe.calibration` control ([probe.zig](../../../research/proofs/013-mixed-calls/probe.zig#L22-L24)).
- **Reasoning:** Delegating monomorphization to Zig's `anytype` keeps the compiler emitter small and readable while preserving zero-overhead static dispatch for mixed reactive/draft calls. Keeping the source valid plain Zig directly satisfies the "ordinary Zig control" evaluation model in [zig-ui.md](../../../docs/architecture/preliminary/zig-ui.md#L113-L121).
- **Prediction:** For multi-parameter helpers called across many distinct nested paths, `anytype` monomorphization will still multiply compiled LLVM bodies combinatorially (as already seen with `movePoint` producing 4 definitions in [inspect_calls.py](../../../research/proofs/013-mixed-calls/inspect_calls.py#L9)).
- **Test That Could Change Conclusion:** Benchmark compile latency, incremental `Zcu` rebuild time, and release binary size on a 50-helper component with 3-parameter mixed helpers across 8 nested struct paths; if compile time or code bloat exceeds a runtime-tagged `FieldPath` / dynamic-offset alternative by >2x without a measurable runtime win, path-in-type specialization should be relaxed.

### 2. Symmetric Ancestor/Descendant Notification Keys (`children: bool`) with Lazy Edge Allocation and Spare-Edge Reuse
- **Concrete Local Evidence (Observations):**
  - [runtime.zig](../../../research/proofs/011-observed-writes/runtime.zig#L7), [L219-L236](../../../research/proofs/011-observed-writes/runtime.zig#L219-L236): A leaf read subscribes to every ancestor's replacement key plus its own key; an aggregate struct read also subscribes to `{slot, id, children: true}`. A write notifies `{slot, ancestor, children: true}` and `{slot, id, children: false}`.
  - [runtime.zig](../../../research/proofs/011-observed-writes/runtime.zig#L107-L140): `detach()` recycles edges into `cell.spare` instead of freeing them; `attach()` pops from `cell.spare` before allocating.
- **Reasoning:** This solves the core Svelte deep-reactivity problem in [zig-ui.md](../../../docs/architecture/preliminary/zig-ui.md#L56-L83) without eager per-field signal allocation. siblings (`flags.done` vs `flags.urgent`, `flags` vs `backup`) can share ancestor replacement keys without waking each other on leaf writes, whole-struct replacements wake leaf readers, and leaf writes wake whole-struct readers, with edge reuse for steady subscriptions.
- **Test That Could Change Conclusion:** Measure memory overhead and hash-map probe cost under high fan-in (e.g., 100k idle cells observing deeply nested 6-level structs, where each leaf read inserts 6+ `Edge` nodes into one global `AutoHashMapUnmanaged`). If per-edge memory or hash-table resizing dominates idle RAM, a compact per-slot bitset or arena-backed edge pool would outperform per-edge `s.a.create(Edge)`.

### 3. Differential Oracle Testing Paired with Explicit Counterexample and Negative-Fixture Discipline
- **Concrete Local Evidence (Observations):**
  - [tests.zig](../../../research/proofs/013-mixed-calls/tests.zig#L129-L190): Replays 4,096 deterministic batches across 16 commands, asserting exact parity of drafts, model state, return values, 32 cell outputs, and exact patch counts against the plain-Zig `raw` build.
  - [tests.zig](../../../research/proofs/013-mixed-calls/tests.zig#L221-L264): Explicitly encodes the soundness counterexample (`ui.both(&s, &s.data.tasks[1], 0)` leaving `right` stale) alongside the by-value `isolated()` boundary.
  - [lower.zig](../../../research/proofs/013-mixed-calls/lower.zig#L432-L488): Tests 14 negative compiler fixtures (pointer escapes, mutable alias rebinding, writes in `*const` views, opaque calls, unused-function escapes).
- **Reasoning:** Documenting and testing exact failure modes prevents prototype assumptions from silently calcifying into production invariants.
- **Test That Could Change Conclusion:** Run mutation testing (like `011`'s `mutants.py`) against `013`'s `lower.zig` and `access.zig`—specifically injecting a fault that drops `comptime Access.check` or swaps `Access.read`/`Access.write`—to verify whether the current 16-op differential suite catches compiler-lowering regressions as reliably as runtime regressions.

---

## Top 3 Most Significant Departures from Sound Practice (Ranked)

### 1. Unprotected Raw Storage (`Store.data` is accessible to callers) and Raw `*T` Pointers in `Ref` Without Generational Handles
- **Concrete Local Evidence (Observations):**
  - [runtime.zig](../../../research/proofs/011-observed-writes/runtime.zig#L40): `data: d.Model` is a public struct field on `Store`, enabling [tests.zig](../../../research/proofs/013-mixed-calls/tests.zig#L230) to pass `&s.data.tasks[1]` as a plain `*d.Task`, silently mutating live storage and leaving subscribers stale.
  - [runtime.zig](../../../research/proofs/011-observed-writes/runtime.zig#L171-L177), [L210-L212](../../../research/proofs/011-observed-writes/runtime.zig#L210-L212): `Ref(T, path)` stores a raw `ptr: *T` alongside positional `slot: usize` with no generation counter or store identity check. `grow()` ([L62-L70](../../../research/proofs/011-observed-writes/runtime.zig#L62-L70)) reallocates and frees `s.data.tasks`.
- **Reasoning:** This directly departs from [zig-ui.md](../../../docs/architecture/preliminary/zig-ui.md#L64-L78), [L97-L98](../../../docs/architecture/preliminary/zig-ui.md#L97-L98), and [L196-L199](../../../docs/architecture/preliminary/zig-ui.md#L196-L199), which require store-owned private data, generational handles that reject stale/recycled slots, and safe stable identity across list reallocations and reorders.
- **Prediction:** Once handlers can insert/delete/reorder rows (or pass live handles to child components), any local `const old = &board.tasks[i]` held across `grow()` would risk a use-after-free on `old.ptr` if dereferenced after relocation, and any slot reuse will silently mutate the wrong task.
- **Test That Could Change Conclusion:** Add a handler that binds `const old = &board.tasks[0]`, triggers `grow()` (or `swapRemove` + reinsert), and writes `old.points = 1`. Under `std.testing.allocator` / AddressSanitizer, `Ref.ptr` will trigger use-after-free or silent cross-item corruption unless `Ref` resolves through a generational handle instead of caching `*T`.

### 2. Flat Single-Tier `Cell` Flush Loop with No `Derived` Memoization, No `EffectScope` Hierarchy, No Glitch Prevention, and Non-Transactional OOM Failure
- **Concrete Local Evidence (Observations):**
  - [runtime.zig](../../../research/proofs/011-observed-writes/runtime.zig#L16-L28), [L92-L105](../../../research/proofs/011-observed-writes/runtime.zig#L92-L105): Only leaf `Cell` views (`fn (*Store, usize) u16`) exist, scheduled onto a LIFO stack (`s.first`). There are no `Derived` nodes (`DIRTY`/`MAYBE_DIRTY`), no `EffectScope` tree for parent-before-child disposal, and `attach()` ([L131-L132](../../../research/proofs/011-observed-writes/runtime.zig#L131-L132)) explicitly assumes `"No nested evaluation"`.
  - [runtime.zig](../../../research/proofs/011-observed-writes/runtime.zig#L152-L169): During `flush()`, `s.detach(cell)` runs *before* `cell.view()` executes; if `attach()` hits OOM, `s.failed = true` aborts `flush()` mid-queue after earlier cells already published and leaves the failed cell queued for retry with potentially partial subscriptions.
- **Reasoning:** This departs from the core reactive graph contract in [zig-ui.md](../../../docs/architecture/preliminary/zig-ui.md#L200-L221) and [L250-L253](../../../docs/architecture/preliminary/zig-ui.md#L250-L253) (diamond consistency, nested evaluation restoration, `EffectScope` teardown, and OOM leaving a usable graph).
- **Prediction:** Adding conditional markup (`{#if show_inspector}`) or a `$derived` value on top of `011`'s flat `Cell` queue will cause stale-child execution on branch teardown, diamond glitches, and broken deduplication in `attach()` when nested reads interleave.
- **Test That Could Change Conclusion:** Implement the `zig-ui.md` counter/inspector diamond + conditional teardown fixture ([zig-ui.md](../../../docs/architecture/preliminary/zig-ui.md#L125-L190)) plus an OOM-injection test on the 2nd edge of a 2-cell flush; verify zero stale child callbacks, exactly 3 `double` calls, and a consistent post-OOM graph.

### 3. Fragile String-Concatenation AST Rewriting, Flat Per-Function Symbol Table, Statement-Tail Duplication, and `const` Erasure
- **Concrete Local Evidence (Observations):**
  - [lower.zig](../../../research/proofs/013-mixed-calls/lower.zig#L9-L10), [L85-L94](../../../research/proofs/013-mixed-calls/lower.zig#L85-L94), [L383-L390](../../../research/proofs/013-mixed-calls/lower.zig#L383-L390): Matches exact source text for preamble/marker/types (`eq(ty, "*d.Task")`), emits code via `std.fmt.allocPrint` strings, and re-parses the output with `Ast.parse` ([L408](../../../research/proofs/013-mixed-calls/lower.zig#L408)).
  - [lower.zig](../../../research/proofs/013-mixed-calls/lower.zig#L51), [L123-L126](../../../research/proofs/013-mixed-calls/lower.zig#L123-L126), [L311-L337](../../../research/proofs/013-mixed-calls/lower.zig#L311-L337): `locals` is a flat per-function map (no lexical block scopes), and `block()` resolves mixed runtime aliases by duplicating the entire remaining statement tail into both `if`/`else` arms (visible in [generic.zig](../../../research/proofs/013-mixed-calls/zig-out/generic.zig#L66-L78)).
  - [lower.zig](../../../research/proofs/013-mixed-calls/lower.zig#L349-L353): Both `.state` (`*Board`) and `.observer` (`*const Board`) are lowered to `*Store` ([generic.zig](../../../research/proofs/013-mixed-calls/zig-out/generic.zig#L48-L59)), erasing read-only constness at the Zig type boundary.
- **Reasoning:** Statement-tail duplication does not compose with nested control flow (`if`/`while`/`for` blocks) or multiple mixed aliases (already hard-capped at 1 split via `error.SecondMixedAlias`), and string-splicing loses source-location fidelity for downstream Zig compiler errors.
- **Test That Could Change Conclusion:** Attempt to lower a realistic component handler containing a `for` loop, an inner `{ const x = ...; }` block shadowing a name, and two sequential mixed-origin `if` bindings; if `lower.zig` requires exponential tail duplication or rejects idiomatic Zig block scoping, the pass must move to a real scoped IR + runtime-tagged union or explicit draft-commit boundary.

---

## What to Keep vs. Replace

- **Keep:**
  1. **`anytype` + `comptime Access.check` generic lowering** ([access.zig](../../../research/proofs/013-mixed-calls/access.zig)) — cleanest way to let one Zig helper serve both tracked references and plain drafts with zero runtime dispatch.
  2. **Preorder `comptime` field-ID numbering + `{slot, field, children}` key protocol + per-cell spare-edge reuse** ([runtime.zig](../../../research/proofs/011-observed-writes/runtime.zig#L183-L236)) — strong foundation for deep observability without eager signal-per-field allocation.
  3. **Plain-Zig control build + seeded differential oracle + LLVM IR direct-call inspection** ([ui.zig](../../../research/proofs/013-mixed-calls/ui.zig), [tests.zig](../../../research/proofs/013-mixed-calls/tests.zig), [inspect_calls.py](../../../research/proofs/013-mixed-calls/inspect_calls.py)) — high-leverage verification harness.
- **Replace:**
  1. **Raw `*T` in `Ref` and `pub data` on `Store`** → Replace with private store storage, generational slot handles (with retirement/saturation), and explicit draft-scope checkout/commit.
  2. **Flat LIFO `Cell` queue** → Replace with a 2-tier push-pull reactive graph (`Signal` / `Derived` with `DIRTY`/`MAYBE_DIRTY`, `EffectScope` parent-before-child disposal, nested tracker stack, and transactional OOM rollback).
  3. **Flat `locals` map + statement-tail duplication in `lower.zig`** → Replace with parent-chained lexical scopes, typed `ReadContext`/`EventContext` preservation (keeping `*const` observers read-only in Zig's type system), and explicit draft-commit rather than CFG tail-duplication.

---

## Mitigating Examples from the Token Cache (Mapped to Findings)

All paths below are exact cache-relative paths with full commit pins and inclusive line ranges verified by reading the source files directly.

| # | Cache | Exact Path, Pin, and Inclusive Line Range | Mapped Finding & Mitigation |
| --- | --- | --- | --- |
| 1 | `project` | `repos/b579173cee4b6d1fa36df7ff/eccedefc5e09746944678ddcb854d1d709abb444/src/basic.rs:L363-L368` | **Departure #1 (Stale handles):** `SlotMap::contains_key` validates both slot index and exact version equality before dereferencing, preventing recycled slots from accepting stale handles. |
| 2 | `project` | `repos/38511daa68168cf80671e409/b57982f61b84a60ba38a070eef6b39f1baf1b6e2/src/lib.rs:L495-L508` and `L527-L541` | **Departure #1 (Handle safety & wraparound):** `generational_table` unpacks `(slot, generation)`, rejects out-of-bounds/mismatched/vacant slots in `slot_index`, and excludes `RETIRED` slots in `free_slot` so generation saturation never wraps back to a live key. |
| 3 | `project` | `repos/95567177d48831a23c5c19cc/f7ed8c8f61d4bff2b91ad4876dcd36b4514ed8bc/src/core/immerClass.ts:L104-L119` | **Departure #1 (Draft isolation boundary):** Immer's `produce` enters a scoped draft, runs the recipe on an isolated proxy, and revokes the scope in `finally` on error—preventing drafts from aliasing live state after exit. |
| 4 | `project` | `repos/5c82cad75d9184267683c8e0/5ae4b5933d31688bcd449c904ceaabd84404e865/packages/svelte/src/internal/client/reactivity/sources.js:L177-L180` and `L225-L241` | **Departure #1 & #2 (Write gating & batching):** Svelte's `set` enforces `check_mutation(source)` before `unchecked_set`, and `internal_set` gates on equality, eagerly evaluates dirty assigned deriveds, and captures writes into the active `Batch`. |
| 5 | `project` | `repos/5c82cad75d9184267683c8e0/5ae4b5933d31688bcd449c904ceaabd84404e865/packages/svelte/src/internal/client/reactivity/effects.js:L554-L595` | **Departure #2 (`EffectScope` teardown):** Svelte's `destroy_effect` marks `DESTROYING`, tears down children first (`destroy_effect_children`), removes reactions, runs teardown callbacks, and unlinks from parent—preventing stale child runs. |
| 6 | `project` | `repos/028e1af661008a6a1de9b24f/004cbed12ca7a32742248dc8ebee7ba485fee623/src/core.ts:L68-L101` | **Departure #2 (Scoped ownership & untracked reads):** Maverick Signals separates `root`/`dispose` ownership, `peek` (suppress observer tracking while keeping scope), `untrack` (suppress both), and synchronous `tick()` flushing. |
| 7 | `zig-0-17-examples` | `repos/e8560d13cdcf044250bb10d4/e32dd4ed58c75daaa3ba697c1f3ab3fbcd572a87/src/root.zig:L126-L145` | **Departure #2 (Transactional OOM rollback):** `typed-json` separates scratch measurement from result allocation, installs `errdefer result_allocator.free(block)`, and commits only after construction succeeds—avoiding half-flushed state on OOM. |
| 8 | `project` | `repos/436007957d131a7df9b4f5df/b71f285733cbf51ae8a8d8bb6f68cea034e053ba/src/Semantic.zig:L89-L108` | **Departure #3 (Lexical scoping in Zig):** ZLint's `resolveBinding` walks `self.scopes.iterParents(scope_id)` with `BindingQuery` filtering, replacing flat per-function maps with real lexical scope resolution. |
| 9 | `project` | `repos/5c82cad75d9184267683c8e0/5ae4b5933d31688bcd449c904ceaabd84404e865/packages/svelte/src/compiler/phases/3-transform/client/visitors/AssignmentExpression.js:L109-L132` | **Departure #3 (Scoped write lowering):** Svelte's assignment visitor walks `MemberExpression` to its root `Identifier`, resolves `context.state.scope.get(object.name)`, and dispatches through a binding-driven transform table rather than hardcoded type-name strings. |
| 10 | `zig-0-17-examples` | `repos/e8560d13cdcf044250bb10d4/e32dd4ed58c75daaa3ba697c1f3ab3fbcd572a87/src/meta.zig:L325-L394` | **Design Choice #1 / Departure #1 (Comptime type-graph validation):** `typed-json`'s `meta.zig` memoizes visited types, detects recursion, rejects unsupported pointers/sentinels/comptime fields, and emits exact field-path diagnostics—a direct template for hardening `011`'s `checkValue()`. |
