> [Review overview](README.md) · Fable · Independent reviewer assessment. See the overview for follow-up checks and editorial notes.

# Review of proof 013 (mixed calls) and the 011 runtime it uses

**Method.** I read every file in `research/proofs/013-mixed-calls` (including both generated files in `zig-out/`), the 011 runtime, tests, fixtures and mutants, the preliminary docs and the research ledger. I did not run `zig build test` or `inspect_calls.py`, because both write caches or `zig-out`, so every "observed" below means observed in source or checked-in generated output, not in a run. I did not open `research/cache-review` or the index's trial files, to stay independent.

## Three most effective design choices

### E1. The component source is also ordinary Zig, so plain Zig is the oracle
- **Evidence.** `ui.zig:2-4` makes `State(T)` the identity. `tests.zig:164-170` applies each command to the raw module and the generated module and compares drafts, rows and root fields after every command. `tests.zig:172-185` then compares all 32 cells and the exact patch count after each flush. 011 adds planted faults (`mutants.py:33-39`), and `probe.zig:22-24` is a deliberate indirect call the inspector must catch.
- **Reasoning.** The expected behaviour is never hand-written, so a wrong lowering cannot agree with a wrong expectation. The patch-count equality also catches spurious notifications, not just stale ones.
- **Test that could change this.** Add a helper `fn f(a: d.Task, b: *d.Task) void` called as `f(board.tasks[i], &board.tasks[i])`, which the grammar accepts. If raw Zig passes `a` by reference while generated code passes `row(i).get()` as a copy, the two diverge and raw Zig stops being a trustworthy oracle for value parameters.
- **Limit.** One fixed seed (`tests.zig:152`), and the drafts never alias store rows.

### E2. Provenance is resolved per binding at build time and specialization is left to Zig
- **Evidence.** `Shape`/`Binding` in `lower.zig:26-39`. `use` collapses pointer parameters to `.inferred` in generic mode (`lower.zig:106-108`). `access.zig:19-37` picks the representation with `comptime` only. `zig-out/generic.zig:5-6` shows one `spec_complete_0` called with a proxy and a plain pointer. The mixed-alias split copies the continuation into each arm and evaluates the condition once (`lower.zig:311-336`, output at `zig-out/generic.zig:66-78`, test at `tests.zig:192-217`).
- **Reasoning.** No tagged pointer or vtable exists on the write path. The generic emitter needs four declarations where the concrete one needs ten, with the same behaviour. It follows the `Step.Run` + `addOutputFileArg` invariant (`build.zig:22-26`).
- **Test that could change this.** Compile a helper with four pointer parameters called from eight field paths in ReleaseSmall. If text size or incremental re-analysis time grows with the product of the two, the choice needs a cap or a different proxy type.

### E3. A positive, fail-closed grammar that keeps copy and alias distinct
- **Evidence.** A value assignment materializes a copy and only `const` may hold a reference (`lower.zig:279-288`). Pointer returns, opaque calls and escaping references are rejected (`lower.zig:77`, `202-204`, `243`). Unreachable helpers are still validated (`lower.zig:394-399`). There are 14 negative cases in both modes (`lower.zig:461-476`). `runtime.zig:200-207` refuses non-value storage at compile time.
- **Reasoning.** This is the "reject escaping mutable pointers" rule from `zig-ui.md`, implemented and tested. Unknown forms are rejected by default.
- **Test that could change this.** Port the 010 editor's handlers unchanged. If most are rejected for reasons unrelated to aliasing (nested blocks, loops, optionals, error unions), the grammar is too narrow for the safety result to carry over.

## Three most significant departures

### D1. Ownership and identity at the host boundary are assumed, not enforced
- **Evidence.**
  - `pub` entries still accept `*d.Task` (`lower.zig:89-90`), and `tests.zig:221-236` passes a test that asserts the stale badge.
  - `Store.data` is public (`runtime.zig:40`).
  - `*const Board` and `*Board` both lower to `*Store` (`lower.zig:349-350`). `done` and `scratch` therefore have the same type (`zig-out/generic.zig:17`, `48`) and a host can mount a writer as a view.
  - The guards against that are `std.debug.assert` only (`runtime.zig:230`, `63`, `81`).
  - A proxy is a position plus a raw `ptr` with no generation (`runtime.zig:172-174`, `210-212`).
- **Reasoning.** The failure is silent stale UI, which the oracle in E1 cannot see because its drafts never alias. It contradicts the generational `SignalStore` invariant in `AGENTS.md` and the "stale handle must never silently select a replacement row" rule in `zig-ui.md`. The README names the hole, but the grammar does not close it.
- **Test that could change this.** Add `both(root, &rows[j], i)` to the differential op list, then add a debug check that a plain pointer lies outside `s.data.tasks`. If that check plus by-value entries passes the same 4,096 batches with no measurable cost, the hole is cheap to close and stops being a design objection.
- **Replace.** Reject `.ptr` on `pub` entries and keep the by-value `isolated` form (`mixed.ui.zig:116-121`). Make `data` private. Emit a distinct read-only context type for observers. Use generation-checked handles when rows can be deleted.

### D2. The lowering matches source text against one hard-coded schema
- **Evidence.**
  - Types are recognized by string equality (`lower.zig:85-94`), and results are limited to `void`, `u16` and `d.Task` (`lower.zig:77`).
  - The first line must match exactly (`lower.zig:9`, `383`).
  - `"tasks"` and `row(0)` witness strings are literals (`lower.zig:146`, `154`, `161-162`).
  - Shape equality compares generated Zig text (`lower.zig:34`).
  - The split is driven by catching an error and lowering again (`lower.zig:313-317`).
  - `Access.check` errors carry no source position (`access.zig:4-8`).
- **Reasoning.** "Mark the root type once" holds for exactly one model. `const T = d.Task` is rejected as an unsupported parameter rather than resolved. The concrete backend re-implements type knowledge that Zig already has, and the generic backend shows most of it is unnecessary.
- **Test that could change this.** Add a second root type with a nested list and one renamed import without touching `lower.zig`. If that needs only table entries, the coupling is shallow; I predict it needs changes in `collect`, `place` and `emit`.
- **Replace.** Drop the concrete backend. Keep the provenance rules. Derive field and type facts by `comptime` reflection in `access.zig` and the runtime, and resolve the marker through bindings rather than text.

### D3. Field paths live in the proxy type, and the evidence for "direct calls" sits outside the gate
- **Evidence.**
  - `Ref(T, path)` is a different type per path (`runtime.zig:208`, `216`). `mark` therefore has three bodies for one `*d.Flags` (`zig-out/concrete.zig:97`, `128`, `132`), and `movePoint` has four.
  - Only the concrete backend has a cap (`lower.zig:405`).
  - `inspect_calls.py` is not part of `zig build test`, forces `-fllvm -O Debug` (`inspect_calls.py:78-80`) and parses symbol names by regex (`inspect_calls.py:26-33`, `47`).
- **Reasoning.** Calls to statically known Zig functions are direct by construction, so the inspection mostly confirms the language. The quantities that decide the design — code size, compile time, incremental re-analysis — are unmeasured, as the README admits. Proof 005 already showed a model type edit reaching all 256 siblings.
- **Inference, not checked.** The tests probably run on a different backend than the one inspected, since `build.zig` does not request LLVM.
- **Test that could change this.** Run Q013b: give `Ref` a runtime field id, then compare helper counts, ReleaseSmall size and per-write cost. If path-typed proxies win or tie on size at realistic helper counts, keep them.
- **Replace.** Move the shape assertions into `zig build test`, and treat the path-typed proxy as provisional until Q013b is measured.

## Keep or replace

| Keep | Replace |
| --- | --- |
| Dual compilation and the differential test, with more seeds and aliasing ops | `*d.Task` on public entries, public `data`, debug-only guards |
| Generic emitter with `access.zig` | Concrete backend and textual shape witnesses |
| Copy/alias rules and negative fixtures | Hard-coded type and field strings |
| Position, field and children keys with equality cutoff (`runtime.zig:219-236`) | Raw-pointer proxies without generations, once rows can be deleted |
| The single-split rule for mixed aliases | The Python IR inspection as the only shape evidence |

## Cache examples

The first eight are relative to the project `cache_root`; the last two are relative to the `zig-0-17-examples` global library root.

| # | Finding | Path and inclusive lines | What it shows |
| --- | --- | --- | --- |
| 1 | D1 | `repos/1590e8ea9dfa3fa8bc860fe7/f99ee2483b893978492881887a9a256bead24335/src/pool.zig:L573-L584` | A Zig handle check that separates out-of-bounds from released. |
| 2 | D1 | `repos/5c82cad75d9184267683c8e0/5ae4b5933d31688bcd449c904ceaabd84404e865/packages/svelte/src/internal/client/proxy.js:L69-L78` | Svelte screens values for proxy eligibility. This check alone cannot establish ownership in Zig. |
| 3 | D1 | `repos/5c82cad75d9184267683c8e0/5ae4b5933d31688bcd449c904ceaabd84404e865/packages/svelte/src/internal/client/reactivity/sources.js:L152-L168` | Writes during a reaction are refused at runtime in all builds, not by an assert. |
| 4 | D1 | `repos/40cb0caf519c404f9aee1b5a/2dd36e64b87b39adcb0282fd1cac282c1588819d/crates/bevy_ecs/src/change_detection/traits.rs:L493-L501` | Mutable access through a wrapper marks the change conservatively, which would allow opaque helpers. |
| 5 | D1, E3 | `repos/95567177d48831a23c5c19cc/f7ed8c8f61d4bff2b91ad4876dcd36b4514ed8bc/src/core/immerClass.ts:L105-L118` | A scoped draft is edited then committed, which supports keeping `isolated`. |
| 6 | D2 | `repos/5c82cad75d9184267683c8e0/5ae4b5933d31688bcd449c904ceaabd84404e865/packages/svelte/src/compiler/phases/scope.js:L1503-L1526` | A marker is accepted only after scope lookup proves the name is not shadowed. |
| 7 | D3 | `repos/a71be8edcfd66b91eb9624f4/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_stores/src/lib.rs:L294-L321` | Triggers are keyed by a runtime path value, the Q013b alternative. |
| 8 | E2 (runtime cost) | `repos/907c4e98ce212146940ab8f2/75a56dac47bf6a3f5d849e1e69f4dbfd0df68f3a/packages/core/src/index.ts:L541-L571` | Dependency nodes are marked reusable instead of being removed and re-added on every run, unlike `runtime.zig:107-120`. |
| 9 | D2 | `repos/e8560d13cdcf044250bb10d4/e32dd4ed58c75daaa3ba697c1f3ab3fbcd572a87/src/meta.zig:L131-L154` | A `comptime` shape walk over types with a cycle guard, replacing string lists. |
| 10 | D3 | `repos/e8560d13cdcf044250bb10d4/e32dd4ed58c75daaa3ba697c1f3ab3fbcd572a87/tests/compile_fail.zig:L14-L43` | Compile-outcome checks run from inside the Zig test gate. |

That is eleven rows; drop row 8 if you need a strict ten, since it concerns the 011 runtime rather than a ranked finding.

## Observations and predictions

**Observed in source or checked-in output:**
- Every line reference above.
- The 4-versus-10 declaration counts in `zig-out/`.
- The stale-badge test asserting staleness.
- Identical lowered types for observers and handlers.

**Predicted, not run:**
- The tests and the inspection pass as the README says.
- A second schema requires edits to `lower.zig`.
- Helper bodies grow multiplicatively with pointer parameters and paths.
- A handler that writes live state could be mounted as a view. The existing `scratch` edits only a local copy.
- The by-value parameter case in E1 diverges.
- The default-backend inference in D3.
