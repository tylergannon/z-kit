> [Review overview](README.md) · Astra · Independent reviewer assessment. See the overview for follow-up checks and editorial notes.

# Independent review of Z-Kit’s native reactive UI experiment

## Verdict

**Keep the compiler-mediated access model and the fine-grained subscription mechanism. Replace the public ownership and lifetime boundaries before expanding the language.**

013 demonstrates something valuable. An author can write an ordinary Zig helper, call it on both observed state and an independent draft, and obtain specialized implementations without manually maintaining reactive dependencies.

The largest remaining problem is that the runtime cannot enforce several assumptions on which those semantics depend.

I evaluated the experiment against the authoring contract in `docs/architecture/preliminary/zig-ui.md:10–27,64–121` and the ownership and scheduling requirements at lines 191–221. I treated the proposals as design intent and respected the narrower experimental scope of `013-mixed-calls/TRIAL.md`.

### Rankings

| Rank | Most effective design choices | Most significant departures |
|---|---|---|
| 1 | Specialization based on reference origin | Unenforced ownership at public entry points |
| 2 | Path-sensitive, demand-driven subscriptions | Unchecked lifetime and identity of references |
| 3 | Differential verification against ordinary Zig | Insufficient separation of evaluation, mutation and publication |

## What I independently verified

I read the implementation, tests, build definitions, inspection script, both generated 013 modules, the underlying 011 runtime and generated board, and relevant earlier experiments.

I also inspected the existing Zig 0.17.1 x86-64 test executable using its symbol table and disassembly. Its embedded generated-source directories correspond to files whose SHA-256 hashes match the installed `zig-out` files.

| Measurement | Concrete | Generic |
|---|---:|---:|
| Generated source lines | 135 | 103 |
| Generated helper declarations | 10 | 4 |
| Compiled helper symbols | 10 | 10 |
| Combined helper symbol sizes in cached test executable | 2,909 bytes | 4,809 bytes |

Both versions of `both` directly call two distinct `complete` implementations. Both versions of `captured` also contain distinct direct targets.

The symbol sizes are an additional observation about this particular debug executable. They establish neither optimized binary size nor execution speed. In particular, the smaller generic source does not establish smaller compiled code.

**Verification limitation:** I performed a read-only inspection. I did not rebuild, execute the test suites, regenerate LLVM IR, or run benchmarks. Where I describe expected failures of new tests, those are predictions. I did not consult other reviews or fetch external material.

For brevity, local paths below use `013/` for `research/proofs/013-mixed-calls/` and `011/` for `research/proofs/011-observed-writes/`.

---

# The three most effective choices

## 1. Preserve ordinary Zig authoring through origin-sensitive specialization

**Confidence: high.**

### Observations

`013/mixed.ui.zig:5–26` is the strongest demonstration in the experiment. One function body handles a live row and an ordinary draft. The helper takes an interior alias and forwards it to another helper. Neither helper mentions signals, subscriptions or generated accessors.

The implementation has several particularly good properties.

- `013/lower.zig:67–121` collects declarations before lowering and specializes reachable helpers according to their arguments.
- `013/lower.zig:138–197,234–265` distinguishes locations, aliases and materialized values.
- `013/lower.zig:311–335` preserves the evaluation point of a mixed conditional alias.
- `013/access.zig:4–37` delegates representation-specific operations to Zig compile-time type inspection.

The generated result is convincing. In `013/zig-out/generic.zig:22–28`, `old` retains a location while `saved` materializes a value. At lines 66–78, the selected target is captured before the condition and selection change.

The ordinary source and generated code therefore preserve a distinction that is easy to destroy during transformation.

This also advances beyond `007-checked-helper/check.zig:31–53`, which recognizes a much smaller assignment-only grammar, and `011/lower.zig:77–91`, which imposes special restrictions on forwarding immediate rows to readers.

### Why I rank it first

It directly advances the project's central authoring goal. It also puts the difficult work in a build tool where it can be inspected and tested.

The rejection strategy fails the motivating example by construction. The concrete and generic strategies both deliver the desired direct calls.

### What I would keep or replace

Keep the generic emitter as the preferred experimental backend, with the concrete emitter retained as a differential control.

Replace the current loss of representation information during generic lowering. `013/lower.zig:104–108` converts pointer shapes to `.inferred`, and line 191 treats an inferred left-hand shape as an incompatible runtime choice even when both arguments ultimately have identical representations.

That is a potentially significant limitation of this implementation of generic lowering.

### Test that could change my conclusion

Introduce a private helper equivalent to the following and invoke it with two observed rows.

```zig
fn choosePair(a: *d.Task, b: *d.Task) void {
    const x = if (a.flags.done) a else b;
    const y = if (b.flags.done) b else a;
    movePoint(x, y);
}
```

**Prediction:** Concrete lowering can preserve both choices as same-representation aliases. Generic lowering will unnecessarily split the first choice and reject the second with `SecondMixedAlias`.

If confirmed, I would preserve representation relationships in an intermediate representation before emitting `anytype`. I would also measure optimized code size and compilation time across increasing argument counts before making the generic backend permanent.

**Cache comparisons:** C1, C2.

---

## 2. Track direct writes and descendant changes separately

**Confidence: high for the current value model.**

### Observations

The most important runtime design is in `011/runtime.zig:180–237`.

A read of `tasks[i].flags.done` observes the relevant ancestors and the leaf. A read of the whole `flags` record additionally observes changes beneath it. A leaf write notifies its direct subscribers and the aggregate subscriptions of its ancestors.

Consequently, changing `urgent` can invalidate a whole-flags consumer without invalidating a consumer of `done`.

The remaining runtime machinery complements this design.

- `011/runtime.zig:92–148` deduplicates queued cells and maintains subscriber edges.
- `011/runtime.zig:150–169` distinguishes reevaluation from changed output.
- `011/tests.zig:8–40` exercises sibling independence and aggregate replacement.
- `011/tests.zig:42–69` exercises dependency replacement when the displayed result remains equal.
- `013/tests.zig:8–49` verifies that independent drafts leave the reactive graph quiet.

The generated accesses in `011/zig-out/board.zig:3–17,39–54` make the distinction between aggregate reads and leaf reads explicit.

### Why I rank it second

This is a substantial improvement over allocating a signal for every possible field, and over requiring writers to enumerate affected views.

It also addresses a subtle correctness requirement. Equality of rendered output does not imply equality of dependencies. Earlier work in `010-editor-trial/engine.zig:147–163` independently captures that requirement.

The runtime's actual cost is still sensitive to subscriber count. The 011 scale experiment deliberately contrasts sparse and shared subscriptions. `011/scale.zig:18–50` also makes clear that its visible population grows with the model. It does not establish the fixed-visible-window scaling requested in the preliminary proposal.

### What I would keep or replace

Keep the direct-versus-descendant distinction, compile-time field numbering, lazy subscription creation and separate evaluation and patch counters.

Investigate retaining unchanged edges across evaluations. Currently every reevaluation detaches the previous set and reattaches the new one, even when the path is identical. The spare-edge list saves allocations but still incurs map and linked-list work.

### Test that could change my conclusion

Run identical editor traces with 64 visible rows over 100, 10,000 and 1,000,000 stored rows. Compare the current runtime, a simple whole-root baseline and an implementation that preserves unchanged edges.

Measure:

- Evaluations and actual patches.
- Subscriber visits and hash-map operations.
- Live metadata and allocation counts.
- Median and tail latency during sparse edits, aggregate replacements and selection changes.

**Prediction:** The current design will perform well on sparse writes. Its advantage may narrow substantially for cheap bindings, frequent dependency changes or highly shared inputs.

I would simplify the implementation if a coarser strategy delivered comparable end-to-end performance across the intended workloads.

**Cache comparisons:** C3, C4.

---

## 3. Use ordinary Zig as an executable semantic control

**Confidence: high.**

### Observations

`013/build.zig:7–35` constructs ordinary, concrete and generic versions from one component source. The ordinary version uses the identity marker in `013/ui.zig:1–4`.

`013/tests.zig:106–190` defines a deterministic differential workload covering sixteen operations and 4,096 batches per backend. It compares drafts, model contents, selection, return values, all 32 displayed cells and patch counts.

Additional tests address cases random generation alone might miss.

- Same-target aliasing and saved snapshots at `013/tests.zig:52–82`.
- Lazy selection with an invalid unchosen index at lines 84–104.
- Capturing a target before changing both relevant inputs at lines 192–217.
- A deliberately reproduced stale badge at lines 219–237.

The inspection harness also includes a deliberately indirect call in `013/probe.zig:21–24`. `013/inspect_calls.py:37–66` requires the inspection to find that control before accepting the specialization results.

Earlier work in `011/mutants.py:28–40` deliberately removes important runtime operations to check whether the tests detect them.

### Why I rank it third

This is unusually good experimental discipline. The ordinary build supplies a semantic reference independent of both emitters. The negative controls give the inspection and tests credibility.

The main limitation is shared intent. If the original component contains the wrong business operation, all three builds can faithfully reproduce that mistake. The two generated versions also share the runtime.

### What I would keep or replace

Keep the three-way comparison, explicit counterexamples, deterministic replay and inspection calibration.

Add a small independent golden trace derived from the preliminary specification. Preserve expected identities, dependency changes, cleanup order and rendered operations in addition to final values.

### Test that could change my conclusion

Inject faults specifically into 013's emitter.

1. Resolve the captured target after changing selection.
2. Materialize an alias as a value.
3. Replace `backup` with `flags` in one specialization.
4. Route a plain write through a reactive accessor.
5. Duplicate an otherwise harmless evaluation.

Require the suite to identify each fault by a distinct observable failure.

**Prediction:** The existing tests will detect most value and invalidation failures. They are less likely to detect duplicated pure evaluation or incorrect lifecycle behavior without additional instrumentation.

**Cache comparison:** C5.

---

# The three most significant departures from sound practice

## 1. The public API permits live storage to masquerade as an independent draft

**Severity: critical for adoption. Confidence: demonstrated by the fixture.**

### Observations

`013/tests.zig:219–237` contains the decisive counterexample.

```zig
ui.both(&s, &s.data.tasks[1], 0);
```

The first row is accessed through the reactive representation. The second row is passed through an ordinary pointer. Both rows change, but the second badge remains stale.

The underlying mechanisms are visible in:

- `013/lower.zig:354–361`, where public pointer parameters become plain aliases.
- `013/access.zig:31–37`, where ordinary pointers receive direct assignments.
- `011/runtime.zig:38–51`, where the host can reach the model storage.
- `011/runtime.zig:228–235`, where equal writes return without notification.

The last point makes this especially consequential. `011/tests.zig:170–185` demonstrates that a subsequent observed assignment of the already-stored value can leave the stale display unrepaired.

The by-value alternative in `013/mixed.ui.zig:115–121` is materially better. Its tests at `013/tests.zig:239–264` cover independent and self-derived seeds.

However, `003-mutator-escape/proof.zig:51–63` already demonstrates what happens when an ostensibly copied value retains writable slice storage.

### Why this ranks first

A reactive system must have authority over every mutation capable of changing an observed value. The present design determines how to write from a parameter's representation. That representation cannot establish ownership of its underlying storage.

The counterexample violates the central invariant in `docs/architecture/preliminary/zig-ui.md:64–73,93–98`.

### What I would replace

- Make the mutable backing model inaccessible through the application-facing API.
- Accept ordinary drafts by value for recursively independent schemas.
- Require an explicit ownership or deep-copy policy for nested storage.
- Preserve ordinary pointer syntax inside compiler-checked helpers and locally owned drafts.
- Expose retained live state through validated handles or store-controlled operations.

Move schema validation to the public boundary. `011/runtime.zig:200–205` already provides a useful starting point, although checks currently occur through particular generated `get` and `set` operations.

### Test that could change my conclusion

Create an admission matrix covering a separate draft, the same live row, another live row, an interior pointer, a mutable nested slice and a retained copy used after the handler returns.

Every case must either be rejected at the boundary or produce the correct observable updates without exposing writable backing storage.

I would withdraw this objection if the public interface enforced those outcomes without requiring the application author to maintain notifications manually.

**Cache comparisons:** C6, C7.

---

## 2. Reference validity depends on conventions that the runtime cannot check

**Severity: high. Confidence: high in the structural weakness.**

### Observations

`011/runtime.zig:171–177,208–218` represents projected locations with a store pointer, slot and raw pointer to the value.

Meanwhile, `011/runtime.zig:61–70` allocates a new task array during growth, copies the existing values and frees the previous allocation.

This distinction matters. Subscription keys survive relocation because they contain positions and field numbers. A retained projected reference still contains the address of the old allocation.

Similarly, `011/runtime.zig:72–90` returns and destroys raw `*Cell` values. The unmount interface has no store-identity or generation check.

The current closed grammar prevents many component-level escapes. That substantially reduces the immediate exposure. I found no evidence that the supplied mixed-call handlers retain these references across growth.

Earlier experiments already contain stronger building blocks.

- `004-list-identity/model.zig:83–110` validates slot occupancy and generation and distinguishes positional from identity dependencies.
- `010-editor-trial/engine.zig:123–131` validates retained tickets against store identity, pending state and widget serial.

### Why this ranks second

The runtime has correct positional subscription behavior within its present bounds. Extending those temporary references to children, asynchronous operations or retained callbacks would introduce a new lifetime contract.

The preliminary navigation proposal explicitly requires retained destinations to detect closed and recycled objects. The current runtime representation cannot satisfy that requirement by itself.

### What I would replace

Keep short-lived projections inside a checked synchronous operation.

For anything crossing that boundary, use a store-validated handle carrying an appropriate identity and generation. Resolve the current address when needed. Give mounted cells comparable lifecycle checks or make them exclusively owned by a scope.

Maintain separate concepts for a position and an identified object. Both are useful, and the preliminary specification deliberately assigns them different semantics.

### Test that could change my conclusion

Capture a row reference and a mounted-cell handle. Exercise relocation, reorder, deletion, slot reuse, disposal and a second store.

Require the following outcomes.

- A positional binding follows the current occupant.
- An identity binding follows the original object.
- A retired handle fails cleanly.
- A foreign-store handle is rejected.
- Disposal cancels queued callbacks.

**Prediction:** Subscription relocation already works for the tested case. Retained raw projections and foreign-store cell handles have no equivalent validation. The test should detect invalid handles without intentionally dereferencing freed memory.

**Cache comparisons:** C8, C9.

---

## 3. The runtime insufficiently separates reading, writing and publishing

**Severity: high for a general UI runtime. Confidence: high in the implementation gap.**

### Observations

The compiler does attempt to enforce read-only observers. `013/lower.zig:343–352` disables writes for observer parameters, and lines 474–475 test direct and helper-mediated writes in those observers.

However, both observer and mutable state parameters lower to `*Store`.

`011/runtime.zig:16,72–77` accepts a view with this signature:

```zig
*const fn (*Store, usize) u16
```

That signature also accommodates a public mutable handler returning `u16`. The generated `scratch` function at `013/zig-out/generic.zig:17–21` already has this shape, although its particular implementation edits only a copy.

A mutable handler with the same signature could instead edit live storage. The runtime's final defense is the assertion in `011/runtime.zig:230`.

There is a related publication problem. `011/runtime.zig:150–169` detaches dependencies before invoking the cell and commits each successful cell immediately. An allocation failure can therefore leave earlier cells published and the failing cell queued for retry.

`011/tests.zig:140–168` responsibly tests retryability for one cell. It does not establish coherent multi-cell publication.

Earlier work demonstrates stronger alternatives. `004-list-identity/model.zig:223–245` stages replacement dependencies, while `010-editor-trial/stress.zig:131–178` tests preservation of previously published output across allocation failure.

### Why this ranks third

A flat, manually flushed graph is a reasonable experimental simplification. Once callbacks, conditional scopes and renderer operations are introduced, evaluation authority and publication boundaries become correctness requirements.

The intended behavior in `docs/architecture/preliminary/zig-ui.md:200–216` includes rejecting writes during evaluation, preserving tracking state and disposing closing subtrees before executing further work.

### What I would replace

Introduce distinct read and event contexts, or compiler-issued callback types that cannot be interchanged accidentally.

Define an explicit execution phase and enforce it independently of debug assertions. Stage changed outputs and dependency replacements until the relevant commit can complete. Decide whether the atomic unit is a cell, a scope or a frame before integrating a renderer.

### Test that could change my conclusion

First, compile and attempt to mount this handler as a view.

```zig
pub fn bad(board: *Board, i: usize) u16 {
    complete(&board.tasks[i]);
    return board.tasks[i].points;
}
```

Then force allocation failure while the second of two related cells changes dependencies. Include a queued child whose parent closes during the same commit.

**Prediction:** The first case will pass the current lowering distinction and encounter the runtime assertion during evaluation. The second can expose partially published values. The flat queue provides no general parent-before-child disposal guarantee.

I would reconsider the severity if these cases were prevented through checked interfaces and a documented, tested publication contract.

**Cache comparisons:** C3, C4, C10.

---

# Ten mitigating examples from the token cache

I selected implementation and test passages that address the specific findings above. Each path is relative to its corresponding cache root, includes the full pinned commit, and uses inclusive line ranges.

The project cache is the one identified by the supplied pointer. Global examples are explicitly labeled with the cache ID returned by `mctl cache list --json`.

### C1 — Oxc, preserving expression evaluation during transformation

**Maps to strength 1.**

`repos/9de74e60afdd95f6f0626f3d/02f858ca8c75e7cd3a7956baace1cee214e89713/crates/oxc_transformer/src/common/duplicate.rs:L107-L153`

The transformer distinguishes expressions that can safely be reused from expressions requiring a temporary binding. This is a useful model for preserving evaluation points as 013's conditional alias handling expands.

### C2 — Typed JSON, compile-time specialization

**Maps to strength 1. Global cache `zig-0-17-examples`.**

`repos/e8560d13cdcf044250bb10d4/e32dd4ed58c75daaa3ba697c1f3ab3fbcd572a87/src/encode.zig:L2747-L2770`

The encoder specializes by element type at compile time while processing individual elements at runtime. This supports keeping representation decisions static and individual row indices dynamic.

### C3 — Leptos, direct and descendant subscriptions

**Maps to strength 2 and departure 3.**

`repos/a71be8edcfd66b91eb9624f4/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_stores/src/store_field.rs:L48-L112`

The implementation separates direct and descendant triggers and explicitly arranges notification order so an outer consumer can cancel an invalidated inner consumer. The latter is especially relevant to extending 011's flat queue.

### C4 — Vue, retaining still-used dependency links

**Maps to strength 2 and departure 3.**

`repos/d75b82d58656beed10e9d58b/c4718f17f1b168317f326c916419ca26696ffced/packages/reactivity/src/effect.ts:L312-L351`

Existing links are marked before evaluation, and unused links are removed afterward. This offers a concrete alternative to rebuilding every subscription on every run. Zig would additionally need explicit allocation-failure handling.

### C5 — Devalue, independent golden verification

**Maps to strength 3. Global cache `zig-0-17-examples`.**

`repos/65ed390e4825008fbd087096/d5d94472e9300056916306df249a69f7cee06e41/zig/tests/upstream.zig:L285-L317`

The test checks fixture identity and completeness, independently constructs inputs, compares serialized output and verifies reconstructed graph topology. The analogous UI fixture would independently specify rendered operations and retained identity.

### C6 — Immer, bounded draft lifetime

**Maps to departure 1.**

`repos/95567177d48831a23c5c19cc/f7ed8c8f61d4bff2b91ad4876dcd36b4514ed8bc/src/core/finalize.ts:L30-L67`

Draft finalization handles replacement conflicts and revokes the draft scope. The transferable idea is an explicit end to mutation authority. Zig can express that through controlled ownership and checked operations.

### C7 — Typed JSON, recursive schema admission

**Maps to departure 1. Global cache `zig-0-17-examples`.**

`repos/e8560d13cdcf044250bb10d4/e32dd4ed58c75daaa3ba697c1f3ab3fbcd572a87/src/meta.zig:L323-L374`

A compile-time visitor walks nested types, tracks recursion and supplies diagnostics with field paths. Adopt that validation structure with Z-Kit's own stricter ownership rules. The codec's accepted slice types are not automatically appropriate for reactive drafts.

### C8 — Dioxus, generation-checked access

**Maps to departure 2.**

`repos/a82170663decdb318e0e0440/2f6dc6f6e2e9f166b36948c461da6a5ae1c7a21a/packages/generational-box/src/unsync.rs:L67-L97`

Reference resolution validates the retained location before returning access and reports dropped storage. This provides a concrete implementation pattern for distinguishing stable handle identity from temporary access.

### C9 — Leptos, adversarial keyed-reference tests

**Maps to departure 2.**

`repos/a71be8edcfd66b91eb9624f4/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_stores/tests/parent_write_keyed.rs:L91-L137`

These tests cover same-length reorder, writes through a retained handle after structural change, and removal of the identified item. They provide an excellent acceptance fixture for extending 013 to managed lists.

### C10 — Svelte, checking mutation authority before writing

**Maps to departure 3.**

`repos/5c82cad75d9184267683c8e0/5ae4b5933d31688bcd449c904ceaabd84404e865/packages/svelte/src/internal/client/reactivity/sources.js:L146-L180`

Svelte checks whether mutation is permitted in the active reaction before performing the write. Z-Kit can enforce a simpler and stricter version using separate evaluation capabilities and explicit runtime phases.

---

# Recommended next experiment

I would make **ownership, identity and publication under mixed calls** the next proof.

Reuse the existing generic and concrete emitters, add independently owned variable-sized task data, and combine the following in one fixture.

1. A helper edits both a live row and an isolated draft.
2. A new nested binding is added without changing existing writers.
3. The list relocates, reorders, deletes and recycles entries.
4. An inspector changes selection between equal displayed values.
5. A child closes while an update is queued.
6. Allocation fails during a multi-cell dependency change.
7. The whole trace is compared against ordinary Zig and an independent recording renderer.

Run the fixture with checked ownership boundaries and leak-checked allocation, then compare the two emitters in optimized builds.

**My recommendation is to continue the experiment.** The specialization and subscription work has earned that investment. The next milestone should establish that the same authoring convenience survives enforceable ownership, reliable disposal and coherent publication. Those are the conditions under which I would promote this approach from a successful compiler proof into the foundation of Z-Kit Native.
