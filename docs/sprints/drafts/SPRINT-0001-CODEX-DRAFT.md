# Sprint 0001 — A task list you can keep editing

## Overview

Give Tyler a desktop application he can launch from the repository root with `zig build run-todo`. A normal GTK 4 window opens with editable tasks. He can add one, change its title, move it, complete it, reconsider a deletion and continue typing until he closes the window.

The first implementation checkpoint is a working window with an input, Add button and editable rows. Build the rest of the document contract around that working path. Every application action goes through the same pure-Zig document exercised by the display-free tests.

Q020 demonstrated that GTK can preserve focus during an in-place reorder. Q027 demonstrated retained editor identity, but its independent review measured growth from 15 to 40,015 logical slots over 10,000 removal and restoration cycles. This sprint must establish both editing continuity and bounded storage in the product build.

## Use Cases

| Action | Visible result |
| --- | --- |
| Launch | Active and Completed contain sample tasks, with a correct remaining count. |
| Add and rename | Add inserts an editable active row and clears the input. Subsequent edits survive movement. |
| Move up or down | The existing row changes position. Unavailable moves are disabled. |
| Complete or reopen | The same row changes sections and the remaining count updates. |
| Delete and Undo | The most recently deleted row returns with its title and working controls. A second deletion retires the previous undo entry. |
| Clear completed | Completed rows disappear permanently. Late input cannot alter another task. |

## Architecture

### One document owns the tree

Expose `Document.init(allocator)`, `deinit()` and a common `Node` handle through `src/root.zig`. Keep storage private. Use enum element kinds and compile-time attribute keys determining setter and getter types. Validate element compatibility, numeric ranges and native string constraints before mutation.

The pinned Svelte 5.61.1 contract in `custom-renderer/types.d.ts`, `insert_before` in `dom/operations.js` and `insert_node` in `tests/custom-renderers/renderer.ts` establish three useful behaviors. Traversal observes edits immediately, attached insertion preserves identity, and fragments drain in order. Test these directly, including invisible comment anchors. Q027’s 5.62.0 trace remains separate evidence.

### Identity and delayed input

Use a document identity, reusable slot and generation for each handle. Validate all three before access. A free list recycles retired slots. Never wrap a generation into an earlier valid identity.

`remove` detaches a subtree while preserving its nodes, values and listeners. `destroyTree` invalidates every descendant and listener, releases owned payloads and queues host destruction. Document shutdown also cleans up detached trees.

The isolated reader reported that Lightpanda retains detached objects and that connectivity checks can accept an old edit after reinsertion. Give native input an additional attachment generation. Invalidate outstanding input for the entire subtree on detachment, preserve it through attached moves and supply fresh event targets on reinsertion. Capture the generation when input originates. Test an edit queued before deletion, delivered after Undo, followed by a fresh successful edit to the same field.

### One borrowed batch

Define a minimal versioned Tier 1 contract in `include/zvelte_sdk.h`. Carry slot and generation across the boundary, with attachment information for input. Assert C and Zig sizes, alignment and offsets. Keep operation records and transient strings in a per-commit Zig arena. Call `apply_ops` once per commit. GTK copies retained data and owns its widget references.

Translate anchors to preceding visible siblings. Use `gtk_box_reorder_child_after` for same-parent moves. Skip equal field writes and suppress synchronous callbacks from programmatic changes.

## Implementation Plan

### Phase 1 — Open the window

- Extend `build.zig`, `build.zig.zon` and `src/root.zig` with portable tests and an explicit Linux-only application target.
- Lock the initial document and batch interfaces against a recording consumer and literal expected operations.
- Implement creation, insertion, text, field values and click/edit delivery in `src/native/document.zig` and `batch.zig`.
- Connect `examples/todo/main.zig` to `hosts/gtk/host.c`. Launch on the normal desktop, type a title, click Add, rename the resulting row and close cleanly.

### Phase 2 — Complete document semantics

- Implement traversal, fragment transfer, anchored movement, removal, typed attributes and destruction. Prevalidate ownership, anchors, cycles and container limits across the entire insertion. Reserve required storage before changing links.
- Implement listener registration and removal. Snapshot the registration cutoff for dispatch, skip removed listeners, revalidate targets after callbacks and defer reclamation of active callback storage. Queue owned nested input until the current commit completes.
- Add negative compilation fixtures, invalid-operation tests and allocation-failure injection. Require failed individual mutations to preserve the prior tree and pending operations.

### Phase 3 — Finish the task list

- Build both sections in `examples/todo/app.zig` using sample fragments and permanent comment end markers. Store titles on fields. Walk active rows for the count and calculate move availability from sibling order.
- Wire checkbox, move, delete, Undo and Clear completed handlers. Save the detached row, section and successor for Undo. Fall back to the section end if the successor has gone.
- Release retired GTK references and disconnect handlers. Verify restored rows receive exactly one callback per action.

### Phase 4 — Verify the desktop and lifetime

- Add independent GTK inspection and keyboard drivers under `tests/gtk/`. Run `zig build test-gtk` on a display and use a private Sway session with `wtype` for repeatable keyboard input.
- Publish launch instructions, desktop walkthrough, test commands and measured results in `docs/native-todo.md`. Keep the normal application running until the user closes it.

## Files Summary

| Files | Responsibility |
| --- | --- |
| `build.zig`, `build.zig.zon`, `src/root.zig` | Build gates, package paths and exports |
| `src/native/{document,batch,events}.zig` | Tree, ownership, dispatch and commit |
| `include/zvelte_sdk.h`, `hosts/gtk/` | ABI and Linux widget implementation |
| `examples/todo/` | Handwritten application and entry point |
| `tests/{native,compile_errors,gtk}/`, `docs/native-todo.md` | Verification and operating instructions |

## Definition of Done

- [ ] Tyler can launch the visible desktop window, exercise every use case, edit an undone row, clear completed tasks, add another task and close normally. Record this walkthrough independently of automation.
- [ ] `zig build test` passes on Linux and macOS with Zig 0.17.1, without GTK or a display, with zero warnings and zero leaks under `std.testing.allocator`.
- [ ] Named tests cover all 19 operations and `destroyTree`, including four node kinds, immediate traversal, fragment order, text and comment reads, in-place text updates, absent versus false attributes, wrong-type compilation failure, listener mutation and foreign handles.
- [ ] Inject allocation failures through construction, editing, movement, destruction and teardown. Check borrowed batch contents, callback suppression and rejected host commits.
- [ ] Destroy and recreate a middle row across separate commits 10,000 times at fixed live population. Record logical and host table capacity during the run. Require a stable bound after warm-up, demonstrated slot reuse and rejection of the first retired field’s input against its replacement.
- [ ] In two independent keyboard runs, select `ell` in `hello`. Programmatically move the focused row in one run and its neighbor in the other. Verify widget identity, order, focus and selection before sending `X` without refocusing. Require `hXo` in GTK and the document, native caret position 2, exactly one original-task edit and unchanged neighboring titles.

## Risks & Mitigations

A partially applied host batch can leave GTK inconsistent. Stop dispatch, report the failure and tear down the session. Test rejection midway through a batch. Avoid promising rollback across multiple application mutations.

GTK may emit multiple notifications during one edit. Measure accepted application edits separately from native notifications and test both programmatic updates and actual keyboard replacement.

## Dependencies

Stock Zig 0.17.1, Linux GTK 4 development files and pkg-config. Automated Wayland input additionally requires Sway, Python and `wtype`. Keep proof builds and their private header independent. Exclude signals, compilation, HMR, browser features, additional renderers, virtualization and persistence.

For new development problems, consult the Svelte routes and pinned source. Send any Lightpanda question alone through the coordinator to a fresh isolated read-only reader. Request a plain-English algorithm or blockage, receive the answer directly and write independent code and tests. The coordinator records the question and takeaway.

## Open Questions

- Should Clear completed also discard a previously deleted completed row held for Undo? Default to preserving that separate undo entry.
- What focus behavior should cross-section moves guarantee? Preserve editor identity and title now. Measure native focus separately before extending the same-section guarantee.
