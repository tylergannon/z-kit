# Partitioning Z-Kit for parallel work

This document says how Z-Kit code is divided so that several agents can work
at once, each in its own git worktree, and merge without rebase conflicts or
having to redo each other's proofs. It holds the factoring rules, the map of
lanes that can honestly run in parallel, and the test a split must pass
before work fans out.

**There are no file-size or line-count rules here, and none may be added.**
No cap, target, budget or lint on the length of a file, function or struct.
Every boundary is justified by who owns it, what can change beside it at the
same time, and what proof covers it. A long file with one job and one likely
editor is fine. A short file that two lanes must both edit is the problem.

## Status

The rules, the acceptance test, and the `reactive_graph`, `reactive_stores`,
`world_tiles`, and `examples/maps` lane maps are **live on `main`**. Both
required two-worktree acceptance trials passed with zero overlap across all
eight categories:

- **`packages/reactive_graph`:** `subscribers.zig` (O(N) in-place gap compaction)
  and `push.zig` (zero-alloc iterative DFS invalidation) ran concurrently in
  separate worktrees and merged cleanly with 0 overlapping files, fields,
  tests, build edits, or new `pub`s.
- **`examples/maps`:** Transit (`ground/transit.zig`, `pane/transit_key.zig`)
  and Gestures & Motion (`pane/gestures.zig`, `pane/motion.zig`) ran
  concurrently in separate worktrees and merged cleanly with 0 overlapping
  files, fields, CSS, tests, build edits, or new `pub`s.

- **`examples/sheets`:** Formula syntax (`formula/{lexer,parser,syntax_tests}.zig`)
  and Formula evaluation & SIMD reduce (`formula/{eval,reduce,eval_tests}.zig`)
  ran concurrently in separate worktrees and merged cleanly via octopus merge
  with 0 overlapping files, fields, `init`, teardown, CSS, tests, build edits,
  or new `pub`s.

Day-1 lanes for `src/zui` open once it lands its initial contract commit and
passes the [two-worktree acceptance test](#the-two-worktree-acceptance-test).

## The diagnosis: rosters and shared invariants

The goal is to maximize how many agents can safely work at once while every
file keeps one honest job. Two things get in the way, and they need opposite
treatment.

**A roster is a central list that every feature must edit.** Collisions in
this repository come from rosters, not from large files. Two lanes that add
unrelated behavior still meet in the same list and the same few lines.
A roster can be fixed by partitioning.

| Roster | Where | Why lanes collide |
|---|---|---|
| Build and fixture tables | `build.zig`, `examples/maps/build.zig` | One new tile fixture is listed in up to four places across the root and package builds. |
| Maps test list | `examples/maps/src/main.zig` | A hand-kept import list. A file left off it has tests that never run. |
| `state.App` fields and `init` | `examples/maps/src/state.zig` | One flat struct. Every new feature signal edits the struct and its `init`. |
| `MapPane` struct and callbacks | `examples/maps/src/pane/` (formerly flat `src/pane.zig`) | Gestures, animation, caches, overlays and click rules shared one struct. |
| Shell views | `examples/maps/src/shell/` (formerly flat `src/shell.zig`) | Four separate view structs lived in one file. |
| Session keys | `examples/maps/src/session/` (formerly flat `src/persist.zig`) | One saved field was written in four places. |
| One stylesheet | `examples/maps/src/theme.css` + per-dir `.css` (formerly `src/style.css`) | Selectors were grouped across views. |
| Append-only test files | `reactive_graph` and `reactive_stores` `tests.zig`, `world_tiles` `store.zig` | Every lane adds its tests at the bottom of the same file. |

**A shared invariant is a rule that several pieces of code must keep
together.** Moving those pieces into separate files does not make them
independent. Two agents editing either side still have to agree, and each
change still has to re-prove the whole. A shared invariant gets one named
owner and its work is done in sequence.

| Shared invariant | Where | What it guards |
|---|---|---|
| `Node` transaction state machine | `packages/reactive_graph/src/graph.zig` | Track, refresh, commit and rollback share `state`, `last_push`, `version`, `source_marks` and `running`. |
| `Store` mutex | `packages/world_tiles/src/store.zig` | One lock guards `cache`, `catalog`, `runs`, `slots` and `template`, and the repair and publication transaction. |
| `onSnapshot` paint and label-claim order | `examples/maps/src/pane/pane.zig` | Ground, trip lines, world names and pin claim boxes interleave in one strict order. |
| Session format and kept-item IDs | `examples/maps/src/session/session.zig`, `session/kept.zig`, `guides/guides.zig` | `data_version`, the single refusal and backup rule, and the references between pins, book and guides. |

A **fake split** is the third failure. It moves functions to a new file
without moving the state they use or giving them an interface. The two files
are still one struct, now harder to read. Rules 3 and 7 below exist to
catch it.

## The 14 factoring rules

Use these to decide a split and to review one. They are qualitative on
purpose.

1. **Two-task test.** Name two realistic tasks that could run at the same
   time. If both open the file to edit *different* declarations, split it.
   If both must edit the *same* declaration, do not split. Give it one owner
   and sequence the work.
2. **Reason sentence.** Every file and directory starts with one sentence
   naming what it owns and what kind of change touches it. If the sentence
   needs "and", or the name is `util`, `common`, `helpers` or `misc`, there
   is no honest boundary yet.
3. **Reach-back test.** If a split piece still takes a pointer to its parent
   and reads many parent fields, or forces many new `pub` declarations, it
   is the same struct in two files. Hand it narrow inputs so it can be
   tested without the parent.
4. **Pass-through test.** Delete a file that only forwards calls, unless a
   rule lives there: a lock, an ownership handover, an ABI edge or a version
   check. State that rule in its first line.
5. **Rosters are flat and locked.** Any list that names every member holds
   one line per member and no logic. This covers composition fields, test
   suites, wire keys, fixture lists and stylesheet order. Fill it at
   contract time, before fan-out. A fixed order reduces conflicts but does
   not stop two lanes inserting at the same gap. Never use `merge=union` on
   Zig source.
6. **Shared invariants have one owner.** Name every lock, state machine,
   format version and ID scheme, with its owner, in the file header. Claim
   it and sequence work on it.
7. **Interface before split.** When callers reach into a type's internals,
   such as `.edges` or `*MapPane`, first land a small commit that adds a
   narrow API. Then parallelize on either side of it.
8. **Tests live with the promise they prove.** Organize suites by behavior,
   with shared fixtures in a testkit. No append-only "the tests" file.
9. **A boundary is real when its proof runs alone.** Dependencies point one
   way: domain, then state, then views, then shell. If editing A means
   re-proving B, they are one lane whatever the directories say.
10. **Shared vocabulary is small and owned.** Core tokens, geometry and IR
    unions are used by everyone and changed by one integrator on request.
11. **Split by what changes together, not by kind.** Keep a feature's state,
    view, format and style together. No global `views/` and `states/`.
12. **Do not split for length.** A long file with one job and one likely
    editor is fine.
13. **Every proof compiles what it claims to cover.** Zig skips function
    bodies nothing references, so a test step can pass while the app does
    not compile. Every app test step, including lane-filtered ones, depends
    on compiling the executable. A filter that matches no named test fails.
14. **Two-worktree acceptance test.** Before a split is declared ready for
    fan-out, prove it with two real concurrent tasks. The procedure and its
    honest limit are [below](#the-two-worktree-acceptance-test).

## The lane map

A lane is a set of files one agent can change and prove alone. "Integrator"
means one named owner who takes requests and lands them in sequence.

### `packages/reactive_graph`

Tests move from the shared tail into suites named for the promise they
prove (`src/tests/`), with shared fixtures in `src/testing/`. `src/root.zig`
lists the suites once. Two commits land in order before any lane opens:
`src/subscribers.zig` puts subscriber edge storage behind an API so nothing
reads `.edges` directly, then `src/push.zig` takes push propagation,
unchanged, behind that API.

| Lane | Files | Scope |
|---|---|---|
| Subscriber storage | `src/subscribers.zig` | Edge storage and teardown cost. |
| Push propagation | `src/push.zig` | Invalidation order and depth. |
| Selector | `src/selector.zig` | Key scaling. |
| Owner | `src/owner.zig` | Context and disposal. |

**Single integrator:** `Node` and its fields, and track, refresh, commit and
rollback in `graph.zig`. Adding a `Node` field is a contract commit.

### `packages/reactive_stores`

Tests move into promise-named suites the same way. `src/projection/row.zig`
takes keyed and positional row resolution. It receives an already resolved
parent location and imports no `View`.

| Lane | Files | Scope |
|---|---|---|
| Row resolution | `src/projection/row.zig` | Key, index and incarnation policy. |
| Patch | `src/patch.zig` | Transactional staging, swap and release. |

**Single integrator:** erased dispatch in `view.zig`.

### `packages/world_tiles`

The tests at the tail of `store.zig` move into `src/browse_test.zig`,
`src/region_test.zig` and `src/repair_test.zig`, sharing
`src/store_testkit.zig`. This lets test work for the three behaviors run in
parallel.

**Single integrator:** `Store` itself. Its one mutex, revision, epoch and
the repair and publication transaction stay whole in `store.zig`. Splitting
the file would not make them independent.

### `examples/maps`

Maps stays one module. Its files move into ten feature directories under
`src/`: `ground`, `pane`, `shell`, `portland`, `places`, `points`, `guides`,
`trips`, `offline` and `session`. Loose `state.App` fields move into feature
structs with their own `init`, leaving `App` one line per feature. Shared
styles move to `theme.css` and each directory's CSS joins the single GTK
provider in one fixed order.

| Lane | Files | Scope |
|---|---|---|
| Transit | `ground/transit`, `pane/transit_key` | Transit ink, station timing, legend. |
| Gestures and motion | `pane/gestures`, `pane/motion` | Input and camera animation. |
| Places | `places/*` | Worldwide search, place cards, saved places. |
| Guides | `guides/*` | Guide data, undo, file format, sidebar. |
| Offline areas | `offline/*` | Region downloads, cache and network state, area outlines. |

**Single integrator:**

- `shell/`, which composes the window.
- `session/`, including `data_version` and every saved key.
- `onSnapshot` paint and label-claim order in `pane/pane`.
- Pin, book and guide IDs and the references between them.
- The rosters: `App` composition, the test list, stylesheet order and build
  wiring.

### Day 1 for `examples/sheets` and `src/zui`

Neither exists yet. Each starts with one **contract commit** by a single
integrator that creates the shared types and fills every roster. Lanes open
after it lands.

**`examples/sheets`.** The contract commit holds `build_steps.zig` (the test
step depends on compiling the executable), `src/types.zig` (IDs, ranges,
values and errors, edit deltas), `src/formula/ast.zig`, `src/app.zig` and
`src/main.zig`.

| Lane | Files |
|---|---|
| Model | `model/{grid,history}` |
| Formula syntax | `formula/{lexer,parser}` |
| Formula evaluation | `formula/{eval,reduce}` |
| Recalculation | `recalc/{engine,jobs}`, using the public `reactive_graph` API |
| Import and export | `io/csv` |
| Interface | `ui/{viewport,grid,editor,style.css}` |

Pull shared GTK support into `hosts/gtk_support/` only when Sheets actually
shares Maps' worker pump or GTK lifecycle code. Each build graph translates
the GTK header once and passes that one `c` module to everything.

**`src/zui`.** The contract commit holds `build_steps.zig` (`Step.Run` with
`addOutputFileArg`), `main.zig`, `compile.zig`, `source.zig`, `syntax.zig`,
`emit/{writer,mount}.zig` and `plan.zig`. `plan.zig` declares every Day 1
syntax tree and IR variant up front (`if`, `each`, bind, event, prop,
context) with `error.Unsupported` arms, so lanes never meet in an exhaustive
`switch`.

| Lane | Files |
|---|---|
| Parsing | `parse/{markup,zig}` |
| Script and state | `analyze/script`, `lower/props`, `emit/state` |
| Bindings and listeners | `lower/bindings`, `emit/listeners` |
| Blocks | `lower/blocks`, `emit/blocks` |

Fixtures are one directory per case under
`tests/zui/{syntax,props,bindings,blocks}/<case>/`, with no central list.

### What stays single-integrator everywhere

Parallel lanes add behavior inside features that already exist. These always
go through one integrator as a contract commit, however the files are laid
out:

- a new feature, directory or lane;
- `data_version` or any saved-file key;
- `onSnapshot` paint order or a new paint layer;
- a `Node` field;
- the `world_tiles` `Store` mutex and what it guards;
- shared IR unions and other shared vocabulary;
- any roster entry.

## The two-worktree acceptance test

A split is ready for fan-out only after this passes. It is a real trial, not
a review.

1. Pick two realistic tasks for two different lanes of the split.
2. Run them at the same time in two separate worktrees cut from the same
   commit.
3. Compare the two diffs. Count what both touched in each category. Every
   count must be zero.

   | Count the overlap in | Meaning |
   |---|---|
   | Files | Any file both tasks changed. |
   | Struct fields | Fields added or changed in the same struct. |
   | `init` | Edits to the same initializer. |
   | Teardown | Edits to the same `deinit`, cleanup or disposal path. |
   | CSS | Edits to the same stylesheet or selector. |
   | Tests | Edits to the same test file or test list. |
   | Build wiring | Edits to the same `build.zig`, `build_steps.zig` or `build.zig.zon`. |
   | New `pub` surface | New `pub` declarations either task needed from the other's lane or from shared code. |

4. Merge both branches. The merge must be clean with no manual resolution.
5. Run the full integrated gate on the merged result, not only each lane's
   own suite.

If any count is not zero, the split is not ready. Fix the boundary, usually
with rule 5 or rule 7, and run the trial again.

**Honest limit.** Passing shows that two lanes can add behavior inside
existing features at once. It does not show that two agents can add new
features, saved keys, paint layers or `Node` fields in parallel. Those stay
single-integrator.

## Constraints from Zig 0.17.1

These shape where files can go. They were reproduced on scratch clones of
`27f9249`.

- A `tests.zig` in a subdirectory cannot be its own test root if its files
  import `../x.zig`. Zig reports an import outside the module path. Keep
  test roots directly in `src/`, or filter from `src/main.zig`.
- Two `addTranslateC` steps on the same GTK header fail in one build graph.
  Create one translated `c` module and pass it everywhere.
- A local path dependency hides a directory missing from `build.zig.zon`
  `.paths`. Check exported packages whenever a directory is added.
- Compare the full list of test names before and after any move, including
  the negative compile-error checks. A moved test that stops running still
  shows green.
