# Sprint 0002: Compile the native GTK todo app from ZUI

## Pyramid Index

**L0** Edit `examples/todo/Todo.zui`, run `zig build run-todo` and use the
whole application through normal window close.

**L1**

- Generate ordinary Zig for one mounted column and reusable detached rows.
- Extend the document and GTK host with ID lookup, bubbling and key events.
- Run the same generated module against a recording consumer and real GTK.
- Prove that edits, focus, Undo and storage reuse survive the rewrite.

**L2** [Native changes](#native-document-and-gtk-changes) · [Compiler contract](#compiler-contract) ·
[Build order](#implementation-plan) · [Acceptance](#definition-of-done)

## Overview

The [v0.1 specification](../ZUI.md) sets the scope. The [handwritten
todo](../../examples/todo/app.zig) at `5d72283` sets the behavioral baseline.
Markup creates controls and registers listeners. Ordinary Zig handlers make
every subsequent change explicit. Changing a field alone leaves the UI alone.

Coding agents deliver the native changes, compiler, app and tests in this
sprint. Use a counter to check the language before switching the todo.
Leave signals, binding,
`{#if}`, `{#each}`, keyed reconciliation, component imports, CSS, HMR and
other hosts for later. Use Zig loops for seeding.

## Use Cases

| User action | Observable result |
| --- | --- |
| Open and scroll | Two active tasks, one completed, “2 remaining”, empty field, Undo disabled and Clear enabled. Long lists scroll under fixed controls. |
| Add and rename | Add “Buy milk” by click, then another title by Enter. Each submission adds one row, clears the field and increments the count. Reject whitespace including a Unicode em space. Rename the first addition to “Buy oat milk”. |
| Reorder and toggle | Move it to the top and back. Up and Down disable at each section’s limits. Complete and reopen the same row. Its title and identity survive and the count falls then recovers. |
| Delete and Undo | Restore the same row before its saved successor if still in the section, otherwise at the end. Edit and move it once. Two deletions leave only the latest recoverable. |
| Clear and close | Destroy completed rows, preserve active titles, count and any separate pending deletion, then disable Clear. Add and edit again. Close normally with exit code zero. |

## Architecture

### Native document and GTK changes

The [document](../../src/native/document.zig) already owns the seven element
kinds, text, typed attributes, fragment placement, attachment stamps and
listener retirement. Keep its [queue](../../src/native/events.zig), one
borrowed `ZvOp` batch per commit and existing terminal failure behavior.
Expose the following to handwritten Zig and generated code alike.

| Gap at `5d72283` | Requested contract | First proof |
| --- | --- | --- |
| **Document IDs** — `Attribute` has only `disabled`, `checked` and `value` | Add document-owned `.id` text and `getElementById(id: []const u8) ?Node`. Walk the mounted tree case-sensitively, without a host op or permanent index. | Detached → missing, attached → same handle, removed → missing, Undo → same handle. Destruction, slot reuse and a second document never leak a match. |
| **Event delivery** — `supports` restricts both registration and origin, and `deliver` matches only the target | Let ancestors register independently of origin checks. Extend by-value `ui.Event` with `currentTarget` and `stopPropagation()` backed by a dispatch-local flag shared by copies. | A section listener handles a field inserted after registration. Assert the exact order below with one commit. |
| **GTK and input ABI** — the field’s `activate` signal calls `clicked` | Deliver real field key presses with key identity and source. Retire the synthetic field click. Preserve the button’s native click path for pointer and keyboard. | A real Enter adds once. A letter still edits. Keyboard activation of the Add button and a pointer click each invoke one command. |

**ID uniqueness.** Before `mount`, attached ID changes, or `insert` into a
connected parent, validate the entire proposed result, including collisions
between different incoming fragment children. Exclude the moving nodes from
the incumbent set. Duplicate or allocation failure leaves links, ID values,
fragment contents and pending operations unchanged. Copy before replacement.
Release on attribute removal, destruction and document teardown.
Test duplicate rejection on a mounted ID edit, a root mount and a fragment
insert, plus a valid move of a subtree that already owns its ID.

**Delivery order.** Validate kind, payload, generation, attachment and enabled
ancestry. At dequeue freeze the target-to-root handle path and one listener
cutoff for the entire event. Visit each node in registration order with fixed
`target` and set `currentTarget` to the node being visited.
Read each eligible registration by value immediately before calling it.
Skip removals and retired handles, defer cleanup and exclude additions until
the next event. Borrow event data and the stop flag only during callbacks.

| Mutation during a field event | Expected trace with listeners F1, F2 on the field, S on its section and R on the root |
| --- | --- |
| None | F1 → F2 → S → R |
| F1 stops propagation | F1 → F2 |
| F1 removes F2 and adds S2 | F1 → S → R. S2 first runs on the next event. |
| F1 moves the row directly to another mounted section | F1 → F2 → original S → R. The new section sees only subsequent events. |
| F1 destroys the target or detaches and immediately restores it | F1 only. Recheck the original handle and attachment after every callback. |
| F1 queues another input | Finish this path and its batch before validating the owned copy and taking a fresh path. |

Run the base trace for all four events. Leave capture and default cancellation
out of the logical API. Flush once after a successfully handled event, even with no writes. Rejected
or unhandled input produces no batch. Handler failure or host rejection stops
the session, discards pending input and never replays a partial batch.

**Key delivery.** First probe a GTK `GtkEventControllerKey` in capture phase
with real typing, Return and keypad Enter. Require a key notification before
entry activation. Return false so ordinary input continues. If the field misses a
press, test a controller on the window restricted to its focused field.
Never infer a key from activation alone. Disconnect the controller before
freeing its binding and avoid accessing a destroyed widget after dispatch.

Propose ABI v2 with `ZV_KEYDOWN = 4`, explicit key and source fields in
`ZvInput`, and matching Zig tags. Distinguish Enter, other presses and
non-key input, and identify native versus test input. Preserve the target
and attachment. Pin tag values, version, size, alignment and offsets in
C and Zig. Reject invalid combinations. Keep the operation layout unchanged.

Only the Add field handles keydown in the app. It calls the same command
as Add on Enter. A handled non-Enter key may commit an empty batch before
the separate text edit. A row field has no key listener, so the existing
one-batch typing probe still applies. Count invocations independently of
inserted rows since clearing the field could mask a second submission.

### Compiler contract

| Authored surface | Generated behavior |
| --- | --- |
| One optional `<script lang="zig">` | Preserve the Zig struct body in nominal `pub const State`. Defaulted fields belong to instances. Container `var` stays shared. Preserve imports, helpers, methods and `@This()`. |
| One root `Column` | Emit separate `pub fn mount(self: *State, doc: *ui.Document) !void`. Build in source order, register listeners, call `doc.mount(root)`, then optional `self.onMount(doc)` exactly once while IDs are searchable. Session commits afterward. |
| `Column`, `Row`, `Heading`, `Scroll`, `Field`, `Checkbox`, `Button` | Emit native kinds. Field and Checkbox are leaves. Scroll, Heading and Button have at most one visible child. Heading accepts text. Ignore formatting indentation, keep visible text and allow self-closing controls. The host owns the window. |
| Quoted strings and braced Zig | Evaluate once per construction. Use compile-time keys for `.checked` on Checkbox, `.value` on Field, `.disabled` and `.id` on elements. Require booleans or text as appropriate. Text expressions must yield text. |
| `onclick`, `oninput`, `onchange`, `onkeydown` | Map method names to click, edit, toggle and keydown respectively. Generate the `?*anyopaque` adapter once per method to call `fn handler(self: *Self, doc: *ui.Document, event: ui.Event) !void`. Reserve target-only focus and blur until consumed. |
| `{#snippet todoRow(title: []const u8, done: bool)}…{/snippet}` | Emit a file-level `todoRow(self, doc, title, done) !ui.Node` with typed arguments. Each call returns one fresh detached subtree with its own registrations borrowing the same State. Copy retained strings and never capture snippet locals. |

Use a Zig-aware scanner for nested delimiters, comments, character literals,
strings and multiline strings. Keep authored spans through emission.
Report structural errors at `.zui:line:column`. For Zig type errors provide
a deterministic mapping from generated ranges back to the original
expression or handler. Test the mapping with failing compilations.

## Implementation Plan

1. **Probe key delivery, then freeze interfaces and fixtures.** The verifier and native agent
   agree on the public Zig signatures, event sequence, ABI assertions and
   literal expected traces before implementation splits. Check in small
   counter and row examples with expected Zig and recording-consumer output.
   Keep the existing native fixtures independent.
2. **Work in parallel after the contract review.**
   - **Native agent** implements ID validation, then delivery, then native keys.
     Prove each through handwritten document tests first. Update the old
     Add-field listener and its simulated inputs together if that app is
     still live when field activation changes. Test actual Enter input and ordinary
     typing on GTK before the application switch.
   - **Compiler agent** builds a host executable with `b.graph.host`.
     Follow [Q028](../../research/proofs/028-binding-baseline/build.zig)
     for `Step.Run`, tracked `addFileArg` and `addOutputFileArg`. Feed
     the resulting Zig path to a target module importing `z_kit`. Wire
     ordinary Zig dependencies directly as named modules so generated
     files can resolve imports from the build cache. Keep this before the GTK guard.
     Implement parsing, validation and emission against the frozen fixtures.
3. **Join at the counter and row.** Once the ID and delivery tests pass
   and the compiler matches the fixtures, mount two generated counters with
   distinct State and Document pairs. Click one, verify its copied text
   after stack reuse, and show a state-only increment leaves the label
   unchanged. Call the row snippet twice with temporary titles. Check
   separate nodes and listeners, shared state, no input before insertion,
   one delegated edit after insertion and independent destruction.
4. **Switch the app and probes together.** The integration agent owns this
   step after both sets of contract tests pass. Author toolbar, actions, scroll
   area, sections, snippet, event attributes and handlers in `Todo.zui`.
   In `onMount`, resolve IDs, add the two invisible end markers, seed via
   Zig loops and fragments and refresh counts and sensitivity. Reuse the
   snippet on Add. Never rebuild a row to move it. Preserve Unicode trim,
   the one pending deletion and the successor fallback.

   Replace the source of `todo_app` in `build.zig` once for all consumers.
   Change Session and portable tests from `App.mount` to `todo.State` and
   `todo.mount(&state, &doc)`. Port `Row.get`, the `makeRow` test entry,
   `refresh`, `accepted_edits` and `last_edit` as authored helpers and
   fields. Have the authored `makeRow` call the generated snippet. Replace field-click
   fixtures with key input. Keep the original `app.zig` out of the graph.
5. **Verify and record.** The verifier reviews lifetimes and the build graph,
   runs the gates below, and records regressions against the handwritten
   baseline. Keep Sprint 0001’s outstanding checks separate.

## Files Summary

| Owner | Paths and changes |
| --- | --- |
| Native agent | `src/native/{document,events,batch}.zig`, `include/zvelte_sdk.h`, `hosts/gtk/host.c`, `tests/native/abi.c` and native document tests for the three shared contracts |
| Compiler | New `src/zui/` tool, `build.zig`, `tests/zui/Counter.zui`, row fixture, expected Zig and `tests/compile_errors/` |
| App and tests | `examples/todo/{Todo.zui,main.zig}`, `tests/native/{document,record}.zig`, `tests/native/fixtures/`, `tests/gtk/{native,keyboard}.zig` and keyboard driver |
| Verifier | `docs/native-todo.md` for walkthrough, baseline comparison and measured results |

## Definition of Done

- [ ] **Provenance.** Start with clean outputs. Record the generated module
  path and prove the build works with the old builder unavailable. Change
  only a visible caption in `Todo.zui`, rebuild, see it in the window,
  restore it and repeat. No manual generation or edits to generated Zig.
- [ ] **Portable.** Run `zig build test --summary all` natively on Linux
  and macOS with Zig 0.17.1, without GTK or a display. Require zero warnings
  and zero leaks under `std.testing.allocator`. Include all contract traces,
  diagnostics, counter, snippets, application actions, ABI and failure tests.
- [ ] **Visible desktop.** Run unflagged `zig build run-todo` on a normal
  Linux desktop. Use keyboard and pointer through [every action](#use-cases).
  Verify exactly one command per activation, including a real Enter. Close
  normally. A private compositor run supplies additional evidence.
- [ ] **GTK.** Run `zig build test-gtk --summary all` and
  `python3 tests/gtk/keyboard.py --native`. Check native widget order, titles,
  sensitivity, mapping release, zero programmatic edit/toggle echoes and
  separate signal, accepted edit and batch counts.
- [ ] **Keys.** Run `zig build test-gtk-keys`, then repeat with
  `-Dkeyboard-move=undo` and `-Dkeyboard-move=cross`. Select “ell” in
  “hello”. Move the focused row, then in a separate run move its neighbor.
  Before typing, verify the same editor, focus and selection. Without
  refocusing, type X. Require `hXo` in GTK and Zig, caret 2, one accepted
  edit, one batch and untouched neighbors. Undo must reject the pre-delete
  edit with zero batches and accept fresh typing after reselection. Record
  cross-section identity, selection, focus and next input separately.
- [ ] **Reuse.** In portable and GTK tests destroy and recreate a middle row
  10,000 times at fixed population with separate commits. After warm-up
  record live counts, slots and capacity bounds for nodes, listeners and
  GTK mappings. Reuse the first field’s slot with a new generation. Its
  retired input must cause zero edits or commits.
- [ ] **Evidence.** Publish revision, source and generated paths, toolchain,
  OS, display, commands, observed values, exit statuses and gaps in
  [native-todo.md](../native-todo.md). Leave unexecuted gates open.

## Risks & Mitigations

- **Cleanup during allocation failure.** Keep State and Document at stable
  addresses until input stops and callbacks unwind. Propagate construction,
  snippet and hook errors to the session owner. Never commit failed startup
  or continue after a failed handler. Disconnect the host and deinitialize
  the whole document while State is alive, including abandoned detached
  children and pending Undo. `destroyTree` can itself fail to reserve space.
  Inject failures at each allocation and verify no partial batch escapes,
  no callback outlives State and no cleanup runs twice.
- **Valid Zig inside markup.** Test nested literals and delimiter text in
  comments and strings, script-free mounting and unused parameters. Reserve
  generated names without shadowing the script’s `ui` import. Reject unknown
  elements and events, invalid nesting, duplicate literal IDs, fixed snippet
  IDs, missing methods and unsupported blocks. Compile negative fixtures
  for handler shape, wrong boolean attributes and non-text expressions.
- **False confidence from identical pixels.** Require widget identity,
  listener order, delivery counts and the next real keystroke alongside the
  visible walkthrough. The [handwritten baseline](drafts/SPRINT-0002-MERGE-NOTES.md#baseline-checked-during-planning)
  reproduced cross-section focus loss.

## Dependencies

Stock Zig 0.17.1 and the [Sprint 0001 implementation](SPRINT-0001.md) are
sufficient to begin. Its [open checks](drafts/SPRINT-0001-BLOCKERS.md)
remain separate. Linux GTK targets require GTK 4 development files and
pkg-config. Use a desktop session for the walkthrough, Python 3, Sway,
swaymsg and wtype for private probes, and a macOS runner for native portable
tests. See [merge notes](drafts/SPRINT-0002-MERGE-NOTES.md) for the source
comparisons.

## Open Questions

- Does a field controller observe both Enter variants before GTK handles
  them while still allowing ordinary typing? Resolve in the first key probe.
- Can cross-section moves retain focus on the tested desktop? Report the
  result separately. Same-section focus preservation is required.
