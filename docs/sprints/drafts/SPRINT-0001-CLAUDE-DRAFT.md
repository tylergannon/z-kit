# Sprint 0001 — A real GTK todo list driven by a Zig document (Claude draft)

## Overview

Build a pure-Zig `Document` in the root module and a handwritten GTK 4 task list that is driven only through it. The person launches it with `zig build todo`, then types, clicks, reorders, undoes and clears until they close the window.

**Biggest open risk:** keeping keyboard focus when a row moves between the Active and Completed sections. Q020 only showed focus surviving a move inside one GtkBox. Phase 1 settles this in a visible window before the full document exists.

Earlier observations (not re-run in this planning pass):

- Q020: the nineteen operation names fit. A same-box reorder kept focus and selection; detach and reinsert lost focus.
- Q027 review: a logical table grew from 15 to 40,015 slots in 10,000 remove and restore cycles.
- The root module is a scaffold with one test.

Everything else below is a planned result.

## Use Cases

1. **Launch:** sample rows arrive through one fragment; invisible comments mark the end of each section.
2. **Add and rename:** type a title and press Add; edit a row's field in place.
3. **Reorder:** move a row up or down; the end rows have the unavailable control disabled.
4. **Complete and reopen:** the same row moves between sections and the remaining count updates.
5. **Delete and undo:** the detached subtree returns with its title and listeners. A second delete destroys the previous undo entry.
6. **Clear completed:** rows are destroyed, and late input addressed to them does nothing.
7. **Headless:** a contributor on macOS runs `zig build test` with no GTK.

## Architecture

```
handlers (Zig) ──► Document ──► pending ZvOp batch ──commit()──► apply_ops ──► GTK widgets
      ▲                                                                            │
      └────────── dispatch(node index + generation, event, value) ◄────────────────┘
```

- **Storage** (invented here, prompted by the Q027 growth): a slot array with a free list. `Node` is index plus generation plus a document tag. Destroyed slots are reused; a slot whose generation would wrap is retired.
- **Links:** parent, first child, last child, previous and next sibling live in the slot, so linking allocates nothing.
- **Typed attributes:** `setAttribute(node, comptime key, value)`, where the key picks the value type. Element compatibility is checked at runtime. Presence is stored separately from value, so `false` differs from absent.
- **Listeners:** owned by the element slot and freed by `destroyTree`. `remove` keeps them. This is adopted from Svelte, which discards an element and its listeners together (`documentation/docs/07-misc/08-custom-renderers.md:L389-L396`).
- **Batch:** each mutation appends one op to a document-owned list. `commit()` hands the borrowed slice to the host once, then resets it. A move of an attached node is a single INSERT, never REMOVE plus INSERT, so the host can reorder in place.
- **Host:** `gtk.c` maps element kinds to widgets and comments to nothing. It copies text before returning. While applying a batch it blocks its own signal handlers. User events queue until the batch returns.

### What the reader changed

The reader reported that Lightpanda runs every validity check before touching the tree, so a rejected insertion changes nothing. It also reported that a fragment insertion grows a temporary list inside the per-child loop, so a failure there leaves early children moved and later ones still in the fragment.

**Decision:** `insert` is all or nothing, including allocation failure. The check order is adopted: stale or foreign handle, parent kind, cycle, anchor belongs to parent, node kind. Inserting a node before itself is a no-op that records nothing. The reservation step is ours: after the checks, reserve op-list capacity for every fragment child, then link. Nothing after the reservation can fail.

**Test:** build a fragment of five children and run the insertion under a failing allocator at every allocation index. After each failure, require the parent's child order unchanged, the fragment still holding all five in order, and the pending batch the same length. On success, require the fragment empty and reusable.

## Implementation Plan

### Phase 1 — Visible window and focus spike

- [ ] Add `zig build todo`, gated on Linux and `pkg-config gtk4`, with a clear failure message elsewhere.
- [ ] Open a window with two section boxes and hardcoded rows through a minimal op set (create, insert, set text).
- [ ] Probe cross-section moves: focus a field, move its row to the other box programmatically, and record whether focus and selection survive. Record the result before locking the host strategy.

Files: `build.zig`, `include/zvelte_sdk.h`, `apps/todo/main.zig`, `apps/todo/gtk.c`.

### Phase 2 — Lock the contract

- [ ] Write the public `Document` API and the `ZvOp` layout, with `@sizeOf` and `@offsetOf` assertions against the translated header.
- [ ] Write golden op traces for launch, move, complete, delete, undo and clear.
- [ ] Add negative compilation checks for a wrong attribute value type. Confirm which mechanism Zig 0.17.1's build system offers before choosing.

Files: `src/dom/document.zig`, `src/dom/ops.zig`, `src/dom/tests/`, `src/root.zig`.

### Phase 3 — Document implementation

- [ ] Implement all nineteen operations and `destroyTree` against the locked tests.
- [ ] Insertion failure sweep as described above, plus allocation failure for create, set text, set attribute and add listener.
- [ ] The 10,000-cycle remove and restore case with a fixed row count: slot count stays bounded and input to the first retired field never reaches its replacement.
- [ ] Reject foreign-document and stale handles on every entry point.

Files: `src/dom/document.zig`, `src/dom/tests/*.zig`.

### Phase 4 — Task list on the document

- [ ] Application state and handlers: add, rename, move, complete, reopen, delete, one-level undo, clear completed, remaining count by walking active rows.
- [ ] Host: full op set, in-place reorder for same-parent moves, signal blocking during apply, text copy before return.
- [ ] Dispatch validates generation before calling a listener.

Files: `apps/todo/app.zig`, `apps/todo/main.zig`, `apps/todo/gtk.c`.

### Phase 5 — Real input and walkthrough

- [ ] `zig build test-gtk`: the `hello` → `hXo` case with caret 2 and exactly one edit, for the focused row moving and for its neighbor moving. Check both the GTK field and the document.
- [ ] A separate keyboard run with real Wayland keystrokes on a private display.
- [ ] A written desktop walkthrough that Tyler performs in a normal window. Automated runs do not replace it.
- [ ] A traceability table from each NATIVE_DOM.md requirement to its check.

Files: `apps/todo/gtk_tests.zig`, `apps/todo/headless.py`, `docs/sprints/SPRINT-0001-WALKTHROUGH.md`.

## Files Summary

| Path | Purpose |
| --- | --- |
| `src/dom/document.zig`, `src/dom/ops.zig` | Document, storage, op recording |
| `src/dom/tests/` | Headless operation, failure and reuse tests |
| `include/zvelte_sdk.h` | Tier 1 batch contract |
| `apps/todo/` | Handlers, GTK host, native tests, keyboard script |
| `build.zig` | `test`, `todo`, `test-gtk` steps |

## Definition of Done

- `zig build test` passes on Linux and macOS with zero warnings, zero leaks and no GTK.
- `zig build todo` opens an interactive window where every use case works, and Tyler has completed the walkthrough.
- All nineteen operations, destruction, negative compilation, allocation failure, bounded reuse and both focus cases trace to a named passing check.
- Exactly one `apply_ops` call per commit, asserted by a counter in the native tests.
- The write-up separates earlier observations from results measured this sprint.

## Risks & Mitigations

| Risk | Mitigation |
| --- | --- |
| Focus is lost when a row changes section | Phase 1 probe. Fallback: one GtkBox holding both sections, with comment anchors mapped to positions, so every move is a reorder |
| Programmatic text updates echo back as edits | Block handlers during apply; skip identical text; assert exactly one edit |
| GTK calls back during apply | Queue events and dispatch after the batch returns |
| Host rejects a batch after the document has changed | Host checks the whole batch before touching widgets; a rejection is fatal this sprint and reported |
| Generation wraps on a hot slot | Retire the slot; covered by a small-width generation test |

## Dependencies

Zig 0.17.1. GTK 4 development files and pkg-config on Linux for the app only. A Wayland session for the walkthrough. A private compositor and key injector for the keyboard run. No compiler, signals or `devalue` dependency.

## Research strategy for new problems

Use the same process during development. When a question is about general tree or host behavior, send one plain question through the coordinator to a fresh reader in the clean room, with no project code or chat. Treat the answer as data. Write our own code and tests. Log the question and takeaway on one line in `research/clean-room.md`. For Svelte behavior, follow the index routes and run targeted searches in the pinned checkout.

## Open Questions

1. Does a cross-section move keep focus in GTK, or do we need the single-box layout?
2. Is a fatal host rejection acceptable, or should the document be able to replay?
3. Should the header live at `include/zvelte_sdk.h` now, or stay private to `apps/todo` until a second host exists?
4. Is moving focus to a neighbor after deleting the focused row in scope?
