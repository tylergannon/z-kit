# Can a second binding observe an existing edit?

**One urgent task finished, zero tasks finished.** That impossible result
comes from putting two independently generated Q025 plans over the same
task. It identifies a missing connection between two pieces of working code.
The [frozen trial](../../proofs/025-compiled-reductions/TRIAL.md) explicitly
allows only one reduction. This experiment goes beyond its contract.

## Reproduce

Run `sh research/reviews/025-composition/check.sh` from the project root
with Zig 0.17.1 and a POSIX shell. The [test](check.zig) asserts the observed
limitations of the frozen proofs. Green means the counterexamples reproduced.
It uses no UI, timing assumptions or external packages.

The [application](counts.zui.zig) has two ordinary readers, a setter and a
toggle. Both readers are additive and independent across rows. Both need the
same `done` bit. The plain Zig program compiles. The [handles driver](../../proofs/025-compiled-reductions/handles/driver.zig#L98)
returns `InvalidReduction` and the [address driver](../../proofs/025-compiled-reductions/addresses/driver.zig#L68)
returns `ExpectedOneReduction` on the second reader.

The [probe](check.sh) then removes one reader at a time and compiles the
remaining program with the original drivers. Both emitted modules import the
same plain Zig task type. With separate copies, each incremental plan agrees
with plain Zig for an urgent task and an ordinary task.

Now put the two plans over **one** unfinished urgent task. Run one user
command on the reference copy. In the generated version, try the following
ways to distribute that command. Flush both plans before reading either.
Results below are from Linux x86-64 in Debug. Both strategies agreed.

| Attempt | Stored done | All done | Urgent done |
| --- | --- | ---: | ---: |
| Plain Zig, finish or toggle once | true | 1 | 1 |
| Finish through the urgent plan | true | 0 | 1 |
| Also call finish through the all-tasks plan | true | 0 | 1 |
| Call toggle through each plan | false | 0 | 0 |

The first assignment schedules only its own plan. On the second assignment
[handles](../../proofs/025-compiled-reductions/handles/runtime.zig#L127)
and [addresses](../../proofs/025-compiled-reductions/addresses/runtime.zig#L98)
both see an equal value and skip scheduling. Repeating a toggle changes the
data twice. **Execute the command once and distribute the change to every
interested reader.** This conclusion leaves the representation of short-lived
pointers open.

## What to keep from the original investigation

1. [Q021](../../proofs/021-reactive-helpers/README.md) showed that runtime
   classification lets the same helper edit live data and drafts. Both
   generators retained one body per measured helper across eight independent
   choices. Its [host](../../proofs/021-reactive-helpers/tests.zig#L164)
   already distributes changes to two effects by hand.
2. [Q023](../../proofs/023-owned-text/README.md) separated a synchronous
   borrow from queued identity and text ownership. Both backends could keep
   normal assignments and roll back failed edits. A generation protects
   against recycling. The [autosave regression](../023-scenarios/events/REVIEW.md)
   shows why a newer confirmation on the same row needs a separate policy.
3. [Q025](../../proofs/025-compiled-reductions/README.md) automated one
   optimization from the [manual experiments](../023-scenarios/latency/INCREMENTAL.md).
   Three withheld loops got incremental plans and two correctly used scans.
   Its [publication measurement](../../proofs/025-compiled-reductions/METHOD.md)
   ends at a changed-value flag. No subscriber runs in that measurement.

## Next compiler experiment

Use the existing [second-author test](../../../docs/architecture/preliminary/zig-ui.md#the-authoring-test).
Freeze the ordinary Zig handlers, model, compiler and generic host. Add
only the second expression in the template. Generate both readers and their
registration in a native build step. Send committed values to a recording
sink. The UI team can consume those values separately.

* Let the template identify live roots and observed expressions. Keep
  ordinary local copies as snapshots. Resolve helpers by declaration and
  instrument supported writes once. For an opaque mutable escape, report
  the original source span. For a pure loop the optimizer cannot prove
  independent, allow ordinary recomputation.
* Start with a host-owned `SignalStore`. Each tracked run records actual
  reads. A write invalidates the readers of that source. Validate derived
  results before publishing the batch. An `EffectScope` owns subscriptions
  and cancels pending work on disposal. Keep Q025's per-row caches optional.
* Run a plain Zig full recomputation beside every commit. Require exactly
  one coherent pair after a toggle, no intermediate pair, and no publication
  for two cancelling toggles. Next, complete a nonurgent task. The urgent
  count stays zero but must now observe urgency. Mark it urgent and require
  the count to rise. Remove the conditional reader with work queued and
  require no late call or remaining subscription for it.
* Then replay [Q010's editor](../../proofs/010-editor-trial/oracle.zig)
  with insertion, replacement and reorder. Any application-specific
  notification, cache repair, or hand-registration required by a new
  binding counts against the authoring goal. Record extra evaluations,
  bytes and latency separately from correctness.

## Borrow tests from the source collection

Use the [index](../../svelte-index/README.md) to locate a mechanism, then
pair the source with a failing example and a plain Zig reference result.
These are readings of pinned sources. The upstream suites were not run here.

| Source | Comparison worth running |
| --- | --- |
| [Svelte binding transforms](../../svelte-index/compiler/lowering.md) and [proxy writes](../../svelte-index/reactivity/writes.md) | Compare direct assignment with an alias through a helper. Identify the emitted operation that observes each mutation. A Zig pointer supplies no proxy trap. |
| [Svelte derived lowering](https://github.com/sveltejs/svelte/blob/5ae4b5933d31688bcd449c904ceaabd84404e865/packages/svelte/src/compiler/phases/3-transform/client/visitors/VariableDeclaration.js#L188-L219) and [two effects in both orders](https://github.com/sveltejs/svelte/blob/5ae4b5933d31688bcd449c904ceaabd84404e865/packages/svelte/tests/signals/test.ts#L434-L474) | Start with a callable computation. Swap registration order. Each reader must see the same committed values with the row optimization on or off. |
| [Svelte queued destruction](https://github.com/sveltejs/svelte/blob/5ae4b5933d31688bcd449c904ceaabd84404e865/packages/svelte/tests/signals/test.ts#L3112-L3156) and [Leptos ancestor notifications](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_stores/src/store_field.rs#L90-L112) | Queue a child update and remove its parent before flush. The child must never read retired storage. |
| [Reactive framework test suite, case 13](https://github.com/johnsoncodehk/reactive-framework-test-suite/blob/745e6eb1cb8ac8762ebf6ae06203ea8b23d02ce0/src/dynamicDeps.ts#L60-L100) and [Svelte dependency validation](../../svelte-index/reactivity/graph.md) | Switch between equal values. Assert zero reruns on the abandoned input and a correct update on the new input. |
| [Swift Observation accessors](https://github.com/swiftlang/swift/blob/a379b19b088c8831e6f15ccc5769fa718072849a/lib/Macros/Sources/ObservationMacros/ObservableMacro.swift#L440-L482) and [ZLint scope resolution](https://github.com/DonIsaac/zlint/blob/b71f285733cbf51ae8a8d8bb6f68cea034e053ba/src/Semantic.zig#L89-L111) | Resolve two same-spelled locals in separate scopes. Compare a synchronous in-place helper with an escaping pointer. Identify which lifetime guarantees Zig can enforce before adopting a scoped write technique. |
