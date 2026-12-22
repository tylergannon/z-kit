# SPRINT-0001: Pure-Zig Native Document & Interactive GTK 4 Task List

## Overview

Sprint 0001 delivers the first real, visible, interactive native application built on Z-Kit: a **pure-Zig retained document tree** (`Document`) driving a **Linux GTK 4 desktop task list** across a single borrowed Tier 1 `ZvOp` batch per commit.

Unlike earlier research proofs (Q020 demonstrated the 19 Svelte renderer operations on five small examples; Q027 verified keyed editor identity but allowed its logical node table to grow from 15 to 40,015 slots over 10,000 cycles), this sprint builds the product foundation directly in the repository root with bounded generational storage reuse, compile-time-typed attributes, safe mid-dispatch listener mutation, and a real interactive window that a user can launch, type into, reorder, undo, and clear on a normal desktop.

Root unit tests (`zig build test`) remain completely display-free and pass on Linux and macOS with Zig 0.17.1, zero warnings, and zero leaks under `std.testing.allocator`.

---

## Use Cases

1. **Interactive Desktop Task List (Primary)**
   - **Launch & Initial Render:** Running `zig build run-todo` opens a real GTK 4 window showing **Active** and **Completed** sections (anchored by invisible comment nodes), a text input with an **Add** button, sample rows inserted via a document fragment, a live remaining-task counter, **Undo**, and **Clear completed**.
   - **Add & Edit Tasks:** Typing a title and clicking **Add** appends a new row. Editing a row's text field updates the document in place without echoing programmatic updates back into application handlers.
   - **Reorder & Complete:** Each row has a checkbox, **Up**/**Down** move buttons (disabled at list boundaries), and a **Delete** button. Moving a row reorders the existing widget in place without losing identity; toggling completion moves the row between sections and recalculates the remaining count.
   - **Single-Level Undo & Clear Completed:** Deleting a row detaches its subtree (preserving title and listeners) into a single undo slot, destroying any previously held undo subtree. Clicking **Undo** reinserts that exact subtree. **Clear completed** permanently retires completed rows via `destroyTree`; any delayed input addressed to a destroyed field is ignored.
2. **Headless Document Verification**
   - Developers run `zig build test` on Linux or macOS without GTK or a display server to verify all 19 Svelte renderer operations, `destroyTree`, foreign-handle rejection, allocation-failure cleanup, negative compilation checks, and bounded 10,000-cycle storage reuse.
3. **Real Native Keyboard & Focus Verification**
   - On Linux with GTK 4, an independent native test suite (`zig build test-gtk`) verifies that moving a focused row—or a neighboring row—programmatically while `ell` is selected in `hello` preserves focus and selection so typing `X` produces `hXo` at caret position 2 with exactly one edit.

---

## Architecture

### 1. Pure-Zig `Document` & Generational Storage (`src/dom/`)
- **Typed Concrete API:** `Document.init(allocator)` owns all nodes (attached and detached) and frees all remaining memory in `deinit()`. Callers hold an opaque `Node` handle encoding `(doc_id, slot_index, generation)` so foreign-document handles and stale handles after `destroyTree` are rejected deterministically.
- **Bounded Slot Reuse:** Retired nodes from `destroyTree` return their slot index to an intrusive free list and increment their slot generation. Reusing slots keeps memory bounded across 10,000+ create/destroy cycles (solving the unbounded table growth observed in Q027).
- **19 Svelte Operations + `destroyTree`:** Implements `createElement`, `createText`, `createComment`, `createFragment`, `getNodeType`, `getParent`, `getFirstChild`, `getLastChild`, `getNextSibling`, `insert`, `remove`, `getText`, `setText`, `getAttribute`, `setAttribute`, `hasAttribute`, `removeAttribute`, `addEventListener`, `removeEventListener`, and `destroyTree`.
- **Compile-Time Attribute Typing:** Element kinds (`ElementKind`) and attribute keys (`AttrKey`) are enums. `setAttribute(node, comptime key: AttrKey, value: AttrValue(key))` enforces value types at compile time (e.g., `.disabled` requires `bool`, `.value` requires `[]const u8`) while validating element compatibility and value ranges at runtime. Present `false` is distinct from absent.

### 2. Mid-Dispatch Listener Mutation & Re-Entrancy (Clean-Room Informed)
Our clean-room research on Lightpanda informed the listener dispatch design:
- **Decision:** Rather than allocating a temporary listener snapshot array on every dispatch (which adds allocation failure paths during event delivery), each node's per-event listener list uses an intrusive doubly linked list with **tail-sentinel snapshotting** and a **`dispatch_depth` counter** with **`removed` tombstones**. New listeners append past the tail sentinel so they do not fire in the current pass. Removals (including `destroyTree` called inside a handler) unlink immediately when `dispatch_depth == 0`, or set `removed = true` and push to a deferred cleanup queue when `dispatch_depth > 0`, flushing only when the outermost dispatch unwinds. Nested dispatches run synchronously on the call stack with per-call stack state, preventing iterator invalidation without heap copies.
- **Test Informed by Reader:** A dedicated headless test verifies that when a listener removes an upcoming listener, registers a new listener, and triggers a nested dispatch (or `destroyTree` on the target), the upcoming listener is skipped, the newly added listener does not fire in the outer pass, the nested dispatch completes cleanly, and all tombstoned nodes are reclaimed when `dispatch_depth` returns to zero.

### 3. Tier 1 C-ABI Batch & Linux GTK 4 Host (`src/host/`)
- **Single Borrowed Batch per Commit:** Mutations record `ZvOp` commands (create, insert-after-visible-sibling, remove, set-text, set-attr, destroy) into a per-commit Zig arena. `commit()` flushes one borrowed slice to `apply_ops()` across `zvelte_sdk.h`; the host copies any retained strings before returning.
- **GTK 4 Host (`gtk_host.c` / `gtk_host.zig`):** Translates `ZvOp`s into `GtkBox`, `GtkButton`, `GtkCheckButton`, `GtkEntry`, and `GtkLabel` widgets. Uses `gtk_box_reorder_child_after` for same-parent moves to preserve keyboard focus and selection. Maintains an `in_apply_ops` echo guard and restores caret/selection offsets on equal-length programmatic text updates so host writes never re-enter Zig as user edits.

### 4. Clean-Room Research Strategy for Development
If new implementation edge cases arise (such as GTK signal re-entrancy or partial-commit failure semantics), developers will follow `.agents/skills/clean-room-research/SKILL.md`: send a plain-English, project-free question through the coordinator to a fresh read-only reader in `~/src/z-kit-clean-room`, implement independent Zig code and tests from the general algorithm, and record a one-line takeaway in `research/clean-room.md`.

---

## Implementation Plan

### Phase 1: Visible Walking Skeleton & Tier 1 Batch Contract
- **Tasks:** Define `include/zvelte_sdk.h` (`ZvOp` layout, `@sizeOf`/`@offsetOf` assertions), minimal `Document` core (`createElement`, `createText`, `insert`, `commit`), and minimal GTK 4 host opening a real window with a title and button.
- **Files:** `include/zvelte_sdk.h`, `src/dom/document.zig`, `src/dom/types.zig`, `src/dom/batch.zig`, `src/host/gtk_host.c`, `src/host/gtk_host.zig`, `examples/todo/main.zig`, `build.zig`.

### Phase 2: Complete 19 Operations, Generational Reuse & Safe Event Dispatch
- **Tasks:** Implement full tree traversal, fragment draining, `remove`, `destroyTree` with slot free-list reuse, comptime-typed attributes, and the depth-counted tombstone/tail-sentinel event dispatcher. Add headless unit tests, negative compilation check (wrong attribute type), allocation-failure injection, and the 10,000-cycle bounded-storage test.
- **Files:** `src/dom/document.zig`, `src/dom/listeners.zig`, `src/dom/attributes.zig`, `src/dom/tests.zig`, `src/root.zig`.

### Phase 3: Full Handwritten GTK 4 Task List Application
- **Tasks:** Build Active/Completed sections with comment anchors, fragment-based sample row insertion, add/rename, up/down moves with boundary disabling, complete/reopen with live remaining count, single-level delete/undo (destroying replaced undo subtrees), and Clear completed.
- **Files:** `examples/todo/app.zig`, `examples/todo/main.zig`, `src/host/gtk_host.c`.

### Phase 4: Native GTK Focus/Input Tests & Desktop Walkthrough
- **Tasks:** Add independent `zig build test-gtk` suite covering both focus cases (`hello` -> select `ell` -> programmatic move of focused row and neighboring row -> type `X` -> `hXo`, caret 2, single edit) and echo suppression. Document launch command and manual desktop walkthrough.
- **Files:** `src/host/gtk_tests.zig`, `build.zig`, `docs/NATIVE_DOM.md` (run notes if needed, or sprint verification doc).

---

## Files Summary

| Path | Purpose |
| --- | --- |
| `include/zvelte_sdk.h` | Tier 1 batched `ZvOp` C-ABI contract and `apply_ops` signature |
| `src/root.zig` | Public root exports (`dom` module) and headless test entry |
| `src/dom/types.zig` | `Node` generational handle, `ElementKind`, `AttrKey`, `EventType` |
| `src/dom/document.zig` | Pure-Zig `Document`, 19 operations, `destroyTree`, slot free-list |
| `src/dom/attributes.zig` | Comptime-typed attribute table and runtime element validation |
| `src/dom/listeners.zig` | Intrusive listener lists, tail-sentinel dispatch, deferred tombstones |
| `src/dom/batch.zig` | Per-commit arena and `ZvOp` encoder |
| `src/dom/tests.zig` | Headless test suite (19 ops, reuse, OOM, re-entrancy, negative compile) |
| `src/host/gtk_host.c` | Linux GTK 4 widget manager, `gtk_box_reorder_child_after`, echo guard |
| `src/host/gtk_host.zig` | Zig wrapper bridging `Document` commits and GTK input callbacks |
| `src/host/gtk_tests.zig` | Independent native GTK keyboard, focus, and selection tests |
| `examples/todo/app.zig` | Handwritten task list logic driving `Document` directly |
| `examples/todo/main.zig` | Desktop executable entrypoint (`zig build run-todo`) |
| `build.zig` | Cross-platform `test` step + Linux-gated `run-todo` and `test-gtk` steps |

---

## Definition of Done

- **Real Interactive Desktop App:** `zig build run-todo` launches a visible GTK 4 window on Linux where a human can add, edit, reorder, complete, reopen, delete/undo, and clear tasks until closing the window.
- **Headless Cross-Platform Gate:** `zig build test` passes on Linux and macOS (Zig 0.17.1) without GTK or a display, with zero warnings and zero leaks under `std.testing.allocator`.
- **Full Requirement Coverage:** Tests verify all 19 operations, `destroyTree`, foreign/stale handle rejection, compile-time attribute type failure, allocation-failure cleanup, mid-dispatch listener mutation/re-entrancy, and bounded slot count across 10,000 remove/restore cycles.
- **Native Focus & Input Gate:** `zig build test-gtk` passes both focus-preservation scenarios (focused row moved and neighbor row moved) asserting `hXo`, caret position 2, and exactly one edit in both GTK and `Document`.
- **Scope Discipline:** Zero signals, compiler, VDOM, Flexbox engine, GPU drawing, virtualization, or persistence code introduced.

---

## Risks & Mitigations

| Risk | Mitigation |
| --- | --- |
| GTK emits synchronous `changed` signals during `apply_ops`, causing infinite edit loops | Maintain an `in_apply_ops` echo guard in `gtk_host.c` and skip no-op text writes; verify with a dedicated echo test. |
| Reordering a `GtkEntry` row detaches/reinserts the widget and drops focus | Use `gtk_box_reorder_child_after` for same-parent moves; verify in `test-gtk` against both focused and neighbor moves. |
| Mid-dispatch `destroyTree` or `removeEventListener` invalidates active iterators | Use Lightpanda-informed `dispatch_depth` tombstones and tail-sentinel iteration; test nested dispatch and mid-dispatch teardown. |
| Host commit or allocation failure leaves `Document` and GTK out of sync | Validate structural preconditions before mutating the logical tree; on allocation or host commit error, cleanly release owned memory and surface a fatal session error (no silent partial rollback). |

---

## Dependencies

- **Toolchain:** Zig `0.17.1` (pinned in `.zigversion` and `build.zig.zon`).
- **Linux Host (optional for `test`, required for `run-todo` / `test-gtk`):** GTK 4 development headers (`gtk4`) and `pkg-config`.
- **No New External Zig Packages:** Pure Zig standard library for `src/dom/`.

---

## Open Questions

1. **Fatal vs. Recoverable Host Commit Errors:** Should a rejected `apply_ops` batch in `gtk_host.c` always terminate the UI session (as in Q020), or should the app display an error state?
2. **Negative Compilation Test Harness:** Should the wrong-attribute-type negative compilation test run via a dedicated `build.zig` step (`zig build test-compile-fail`) or a `std.Build.Step.Run` invoked inside `zig build test`?
3. **Sample Row Count & Defaults:** How many initial sample rows (e.g., 3 active, 1 completed) provide the clearest immediate walkthrough on launch?
