# Z-Kit research ledger

**Inspiration only.** A proof answers a narrow question under recorded
conditions. Signing off records an observation. Every design choice in a proof
remains disposable, including syntax, APIs, memory layout, and build strategy.
Product requirements and architecture decisions require separate review.

Each proof has its own build. Keep experiments under `research/proofs/` and
the product build independent of them. Read the [preliminary proposals](../docs/architecture/preliminary/README.md)
for the motivation.

For Svelte implementation context, see the [architecture brief](SVELTE-ARCHITECTURE.md)
and [source index](svelte-index/routes.md). The proofs below are independent
research. Their results and reproduction commands are recorded in each proof.

**Start with [the session record of 2026-12-19](sessions/2026-12-19-from-013-to-handles.md).**
It explains why the 013 approach below was set aside, what replaced it, and
which assumptions are still untested. The replacement is
[handles](proofs/016-handles/README.md): a helper edits state through a
small handle, compiles once, and pays only for what it writes.

**Then read [the critics' review of 016](reviews/016-critics/README.md).**
Five reports from other models all say to change direction. They found
views left showing old data and reads of freed memory in the handle store,
and they agree the untested risk is in real platform widgets.

**Then read [the 013 prototype and three independent reviews](reviews/013-independent/README.md).**
Follow one assignment from Zig source to a UI update. Then compare the
[mixed-call experiment](proofs/013-mixed-calls/README.md) with the
[stress test](reviews/013-independent/growth.py) that exposes how many
versions of a helper Zig compiles. The reviews include pinned examples
from the token cache.

**Try the [Relay task board](proofs/008-relay/README.md).** Run
`cd research/proofs/008-relay && zig build run` with SDL3 and Cairo.
Press **G** for a guided experiment in moving, pinning and deleting tasks.
Then read [where Relay stops short](proofs/009-authoring-limits/README.md).
The demo still depends on handwritten field tracking and view registration.

**Start the compiler investigation with [observed writes](proofs/011-observed-writes/README.md).**
Compare it with the [ordinary editor](proofs/010-editor-trial/README.md).
The [source review](cache-review/README.md) maps eight first reads to tests
that can change our conclusions.

## What to try next

- **Views.** Every view in [016](proofs/016-handles/README.md) is written by
  hand and returns a number. Drive a renderer that only records its
  operations from the handle store, and repeat the traces. The
  [session record](sessions/2026-12-19-from-013-to-handles.md#7-assumptions-to-attack)
  lists what else to attack first.
- **Edits.** This note predates 014 to 016 and is kept for its
  counterexample. Test a boundary where public handlers accept independent values
  and private helpers keep ordinary pointer syntax. [Q013](proofs/013-mixed-calls/README.md)
  shows why the distinction matters. A host can pass live storage as a draft
  and leave a badge stale. The earlier [compiler test](proofs/006-compiled-list/README.md)
  rejects mutable helpers, and [Q004d](proofs/007-checked-helper/README.md)
  reuses a small subset through a separate transform.
- **Lists.** Let the author choose position or stable ID. Start with pure
  bindings and compare their output. Tracking exact reads saved evaluations,
  but rerunning two tiny bindings was faster when every edit was visible.
  [Measurements](proofs/004-list-identity/README.md#is-precise-tracking-worth-it)
- **Compilation.** Keep generated paths stable. A label edit touched one
  declaration. A model type edit reached all 256 siblings taking that type,
  even when the model stayed the same size. [Controls](proofs/005-declaration-reuse/README.md#measurements)

## Findings

| ID | Question | Answer and evidence |
| --- | --- | --- |
| Q001 | Can a build tool reuse Zig's parser to lower a state declaration, indexed field reads, and assignments to ordinary Zig? | **Demonstrated** for a restricted grammar. [Input, transformation, and compilation](proofs/001-reactive-zig/README.md#q001--source-transformation) |
| Q002 | Can a binding switch rows without a manual subscription or an unnecessary redraw, even when both rows display the same value? | **Demonstrated** for a text badge over a fixed array. [Dependency changes and teardown](proofs/001-reactive-zig/README.md#q002--reactive-behavior) |
| Q003 | Can a single stock Zig incremental watch session pick up edits to the generated binding? | **Demonstrated** with a stable module path. The direct generated path returned stale results in an initial trial. [Watch experiment](proofs/001-reactive-zig/README.md#q003--incremental-compilation) |
| Q004a | Can stock Zig reject accidental use of a proxy as a plain mutable task? | **Demonstrated** for two typed errors. [Compiler checks](proofs/002-proxy-boundary/README.md#compiler-checks) |
| Q004b | Can an ordinary mutator update a scalar record through a draft? | **Demonstrated** with trusted synchronous helpers. [Draft costs and limits](proofs/002-proxy-boundary/README.md#drafts) |
| Q004 | Can an ordinary `*Task` signature guarantee that a helper releases its draft on return? | **Counterexample.** The same signature permits keeping the task or just one field. [Escapes and value replacement](proofs/003-mutator-escape/README.md) |
| Q004c | Can a generated component accept value helpers and reject mutable ones at compile time? | **Demonstrated** in a two-form component grammar. [Input and compiler diagnostic](proofs/006-compiled-list/README.md) |
| Q004d | Can we reuse the source of an in-place helper without passing a mutable pointer? | **Demonstrated** for field assignments and restricted scalar expressions. [1,536 comparisons and 13 rejected forms](proofs/007-checked-helper/README.md) |
| Q005 | Can one binding follow a task and another follow a position through insertion, reorder and relocation? | **Demonstrated** through slot reuse, including deletion and reuse before a single flush. [List, oracle and costs](proofs/004-list-identity/README.md) |
| Q005b | Does the number of visible rows matter when choosing a tracking strategy? | **Demonstrated** in a local comparison. Recomputing won with two positions. Checking exact reads won with 64. [Two workloads](proofs/004-list-identity/README.md#how-many-views-are-watching) |
| Q006 | Which declarations does Zig analyze again after a binding or model edit? | **Demonstrated** with a version-specific compiler report and executable checks. [Per-declaration probe](proofs/005-declaration-reuse/README.md) |
| Q006b | Can the compiler freely move reads when narrowing a binding's parameters? | **Counterexample.** An eager read added work. An untracked read left stale text. [Guarded alternatives](proofs/005-declaration-reuse/README.md#where-can-a-read-move) |
| Q007 | Can a retained proxy update a live task and refuse a reused slot? | **Demonstrated** for one slot. A retained raw pointer bypassed change tracking. [Comparison](proofs/002-proxy-boundary/README.md#retained-access) |
| Q008 | Can compiled bindings and edits drive one native UI through a move, storage relocation, inspector teardown and stale input? | **Demonstrated** for eight fixed positions and one conditional inspector. [Relay, native replay and independent checks](proofs/008-relay/README.md#verification) |
| Q009 | Does the combined proof let a second author add a badge without maintaining change tracking by hand? | **Counterexample.** An unused boolean broke the sampler. After a manual fix the new binding still needed mounting. [Reproduction](proofs/009-authoring-limits/README.md) · [Compiler, text, identity and state controls](proofs/009-authoring-limits/evidence.md) |
| Q009b | Can another author add a conditional badge without changing the domain, writers or a sampler? | **Demonstrated** with a public function convention, including plain Zig. [Trial, cost and limits](proofs/010-editor-trial/README.md) |
| Q010 | Can a query follow a new blocker even when the title stays equal? | **Demonstrated** with a bounded graph and an explicit lookup contract. [Graph trace](proofs/010-editor-trial/graph_integration.zig) and [negative controls](proofs/010-editor-trial/verify.py) |
| Q011 | Can generated direct writes and dynamic reads keep local aliases reactive without a model scan? | **Demonstrated** for a restricted grammar. [Compiler, alias and scale tests](proofs/011-observed-writes/README.md). [Raw host bypass](proofs/011-observed-writes/tests.zig#L170) remains a counterexample outside the component. |
| Q012 | Can we lower field assignments and helper signatures at the same time? | **Demonstrated** for two private signatures. [Zig and pinned Leptos comparison](proofs/012-leptos/README.md) |
| Q012b | Will a persistent inspector following a keyed row learn when it disappears? | **Counterexample** for a row-only memo on a Leptos parent patch. [Rust comparison](proofs/012-leptos/trace.rs#L155) and [separate membership in Zig](proofs/012-leptos/tests.zig#L8) |
| Q013 | Can one helper edit a live row and a plain draft in the same handler without runtime dispatch? | **Demonstrated** with concrete and generic Zig. [Compiled call targets](proofs/013-mixed-calls/README.md#what-was-compiled) and [host alias counterexample](proofs/013-mixed-calls/README.md#where-the-contract-breaks) |
| Q013a | Does one branch per function bound the number of compiled helpers across a call chain? | **Counterexample.** Eight independent choices produced 256 debug definitions for two field paths and one for two rows of the same path. [Review and measurements](reviews/013-independent/README.md#my-independent-stress-test) |
| Q014 | Does comparing state with a kept copy after each event deliver what 013's rewrite delivers? | **Demonstrated** as a control. The same view updates on 013's trace, one compiled body, and nine constructs 013 refuses. Cost grows with the state: 10 to 48 µs per event at 10,000 rows. [Control and timings](proofs/014-snapshot-control/README.md) |
| Q015 | Can that control follow items by key through add, remove and reorder? | **Demonstrated** against plain Zig on 4,096 batches. Every event still pays for the whole list. [Keyed list](proofs/015-keyed-list/README.md) |
| Q015b | Does Zig's standard hash table stay fast as subscriptions come and go? | **Counterexample.** Marks left by removed entries made a front insert ten times slower until the tables were rebuilt. [Measurement](proofs/015-keyed-list/README.md#a-finding-about-zigs-hash-table) |
| Q016 | Can a helper edit live state through a handle that carries its position as data, compile once, and pay only for what it writes? | **Partly demonstrated. Fails its charter.** One body per helper and 0.003 µs for an idle event stand, for one keyed list with text. A [review](reviews/016-critics/README.md) found views left showing old data and reads of freed memory, which 25 tests and 20 planted faults had missed. A random edit slows from 0.04 µs to 0.7 µs between 1,000 and 100,000 items, which fails a second pre-set line. [Charter, results and ten unenforced rules](proofs/016-handles/README.md) |
| Q013b | Can two paths of the same field type share one type? | **Demonstrated** by Q016. A handle call costs 3.8 ns against 1.8 ns for a plain pointer. [Handles](proofs/016-handles/README.md#results-against-the-charter) |
| Q020 | Can the same Svelte-style renderer operations drive a Zig reference tree and GTK? | **Demonstrated for five examples.** [Renderer, native tests and differences from Svelte](proofs/020-renderer/README.md). In-place row moves kept editor focus and text selection. Removing and reinserting the same widget lost focus. |
| Q021 | Can an author keep ordinary Zig helper bodies for both tracked and untracked tasks? | **Demonstrated for a restricted grammar and one contiguous pool.** [Generated handles and instrumented addresses](proofs/021-reactive-helpers/README.md) passed the same 13 cases, including 4,096 batches, with one compiled copy per helper in the growth probe. The host checks retained callback lifetimes. |
| Q022 | Can stock Zig restart a GTK process and restore a filtered editing session within 500 ms? | **Demonstrated for one window on headless Sway.** [Restart trial and timings](proofs/022-restart/README.md) measured 127 ms median to the final paint over 100 tiled restarts. Both windows briefly shared the workspace, and the first paint preceded scroll restoration. |
| Q023 | Can ordinary helpers keep owned text alive across edits? | **Demonstrated within one synchronous event.** [Text, rollback and delayed edits](proofs/023-owned-text/README.md) passed for both compilers. A raw pointer used later edited the replacement task in both versions. The host must capture identity before queuing the event. |
| Q023b | Can one edit leave the UI wrong or take longer than a frame? | **Counterexample.** [Scenario review](reviews/023-scenarios/README.md) reproduced an older autosave undoing Enter on both paths. A badge using copied tasks and one formula over 016 subscriptions took 27–28 ms per unrelated title edit at 500,000 rows before drawing. |
| Q023c | Does the 27 ms result survive incremental recalculation? | **No for this badge.** [17 rounds](reviews/023-scenarios/latency/INCREMENTAL.md) reduced a copied-row rename to one predicate and zero subtotal changes on both compilers. Scattered completions took under a microsecond per edit. Expressing the graph automatically remains open. |
| Q024 | Can one Zig struct restore a useful screen after real source edits? | **Demonstrated for one GTK fixture with full builds.** [Save and restore](proofs/024-save-state/README.md) kept the screen through 50 compatible edits in 368 ms median. Incremental builds failed on field reordering. Reusing IDs on another board required an explicit reset to avoid attaching the draft to the wrong task. |
| Q025 | Can a compiler derive incremental updates from a plain Zig loop? | **Demonstrated for independent additive rows.** [Two compilers and five withheld programs](proofs/025-compiled-reductions/README.md) selected incremental updates or a safe scan. Both met the hand-written speed target and missed the scattered-edit scaling target. |
| Q026 | Can compiled behavior change while the same native window and reactive values stay live? | **Demonstrated for two fixed scalars and one binding.** [Ten live swaps](proofs/026-live-host/README.md) kept Q016's store and GTK controls, changed the tracked input and rejected all 15 delayed events from retired generations. |
| Q027 | Does a native keyed editor follow the current record through a reorder and same-key replacement? | **Demonstrated for one synchronous component.** The [Zig port](proofs/027-keyed-editor/README.md) matched Svelte 5.62.0 on 131 list updates. GTK keystrokes updated the model and label. Deletion retired the old event target. |

## Open questions

| ID | Question | What would settle it? |
| --- | --- | --- |
| Q005c | What happens as views mount and retire? | Repeat the [editor cases](../docs/architecture/preliminary/zig-ui.md#acceptance-cases) with bounded storage for recycled views and compare teardown and frame costs. |
| Q006c | Can a generator recognize safe scalar extractions? | Check the [visibility trace](proofs/005-declaration-reuse/conditional.zig) on generated code and measure analysis of the resulting callers and callees. |
| Q008b | Would keyed rows justify their lifetime cost? | Repeat [Relay's](proofs/008-relay/README.md) first-row deletion with row-local state and compare mounts, evaluations, memory and paint work. The positional version re-evaluates 17 of 18 text cells. |
| Q011b | Can direct writes cover the editor's owned title and identity changes? | Keep [the editor oracle](proofs/010-editor-trial/oracle.zig) unchanged. Require an in-place rename, reorder, deletion and undo to update only the right consumers. Check that old callbacks fail and external mutable access is diagnosed. |
| Q016b | What must an author write for a view to read through handles? | Write the read side of one real component by hand against [the store](proofs/016-handles/store.zig). Count what the author must know, then decide whether a compiler step is needed. |
| Q016c | Can the random-edit slowdown be reduced by keeping an item's views and links together in memory? | Count cache misses per edit in [016's bench](proofs/016-handles/bench.zig), change one layout, and compare at 100,000 and 1,000,000 items. |
| Q017 | Can the handle store drive a small renderer interface that creates, inserts, removes and updates nodes? | Build a renderer that only records its operations. Drive a counter and a keyed list by hand and compare the logs. [Traced on a call, not decided](sessions/2026-12-19-from-013-to-handles.md#6-the-voice-call--where-the-work-goes-next) |
| Q018 | Can Zig create and update real platform widgets with no Swift layer? | A window with a button, a two-way text field and a 10,000-row list that creates only its visible rows, through the Objective-C runtime, and the same in one Linux toolkit. All five reviewers of 016 ask for this before any more work on the store. Record the lines and the surprises. [Open assumptions 12 to 18](sessions/2026-12-19-from-013-to-handles.md#7-assumptions-to-attack) |

## Reproduce the research pass

From the repository root with Zig 0.17.1 and Python 3 on a 64-bit POSIX host,
run the standalone tests, the watch comparison and the optional timings.

```sh
for proof in research/proofs/*/
do
    (cd "$proof" && zig build test --summary all) || break
done
python3 research/proofs/001-reactive-zig/watch.py --compare-paths
(cd research/proofs/004-list-identity && zig build compare)
```

The product's separate gate is `zig build test` at the repository root.

## Recording an answer

Give the question a stable ID. Link its motivating proposal and name an
observation that would disprove the idea. Keep the smallest runnable example,
reproduction commands, and citations alongside one another. A single proof can
answer several questions. State the narrowest restriction tested and what it
costs the application author.

For sign-off, record who ran it, the toolchain and platform, what passed or
failed, and the limits of the evidence. Use **open**, **demonstrated**,
**counterexample**, or **inconclusive** for a finding. Preserve counterexamples
when a later approach succeeds. Revisit a finding if its assumptions change.
