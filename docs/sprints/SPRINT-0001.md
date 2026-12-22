# Sprint 0001: A visible GTK todo list driven by a Zig document

## Pyramid Index

**L0** Run `zig build run-todo` on a Linux desktop, work through a real
todo list using the keyboard and mouse, and keep editing until you close it.

**L1**

- The first window already lets you add and rename a task.
- A single Zig document owns the UI. GTK displays its changes and returns input.
- Reordering preserves the editor. Undo restores a detached row. Clearing
  completed tasks permanently destroys their rows.
- Desktop use, native keystrokes and portable memory tests each prove
  something different.

**L2** [Walkthrough](#use-cases) · [Contracts](#architecture) ·
[Build order](#implementation-plan) · [Acceptance tests](#definition-of-done) ·
[Further research](#research-during-development)

## Overview

The goal of [the first Native milestone](../NATIVE_DOM.md) is to learn
whether ordinary handwritten Zig can drive a useful application through
a concrete document API. Ship one window, one document and one Linux GTK 4
host. Use the same document calls in the application and in portable tests.
A passing in-memory suite or a screenshot alone cannot complete this sprint.

**Starting evidence.** The root build currently tests a scaffold.
[Q020](../../research/proofs/020-renderer/README.md) observed that a
same-box reorder kept focus where detaching and reinserting lost it.
[Q027](../../research/reviews/027-keyed-editor/README.md) grew a logical
node table from 15 to 40,015 entries in 10,000 cycles. Those experiments
have separate builds. All commands and results below are implementation
targets.

## Use Cases

The implementer runs this walkthrough in a normal desktop session and
records the actual results. Start the app without test flags, a private
compositor or an automatic exit.

1. **Open.** Show Active and Completed headings, two active samples and
   one completed sample, a remaining count of 2, an empty entry, Add,
   disabled Undo and Clear completed. Each row has a checkbox, editable
   title, Up, Down and Delete. Keep long lists reachable by scrolling.
2. **Add and edit.** Type “Buy milk” and click Add. The field clears,
   the new active row is editable and the count reads 3. Rename it
   “Buy oat milk”. Whitespace alone must never add a task.
3. **Reorder.** Move it to the top and back down. Its title survives.
   Up is disabled on the first row and Down on the last in each section.
4. **Complete and reopen.** Check the task. Its row moves into Completed
   and the count drops to 2. Uncheck it and the count returns to 3.
5. **Undo.** Delete it, then restore it. Edit it again and check that one
   click moves it once. Delete two rows in sequence. Only the second
   deletion can be undone.
6. **Clear and continue.** Clear completed tasks. Active titles and count
   stay put. Add and edit another task before closing the window normally.

## Architecture

### One owner and two directions of traffic

```text
Zig task handlers → Document → one borrowed ZvOp batch → GTK widgets
        ↑                                                    │
        └────────── validated target and user input ──────────┘
```

`Document.init(allocator)` owns attached and detached subtrees, text,
attributes and listener registrations. `deinit()` frees the remainder,
including an unused Undo entry. Keep the implementation concrete. No
renderer VTable, C++ dependency, generated components, signals or diff engine.
GTK owns controls, layout and styling. Persistence, networking, additional
hosts, virtualization and general undo history stay outside this sprint.

Use a common `Node` handle and enum element kinds. A compile-time attribute
key selects the runtime setter value and optional getter result type.
For this app, start with boolean `.disabled` and `.checked` and a text
field's string `.value`. Validate compatible elements and native text
constraints before changing state. Copy caller bytes that must survive
the call. A present `false` is distinct from absence.

Keep two section containers. Insert sample rows through fragments.
Each section ends at an invisible comment anchor. Walk active row children
to update the remaining count. Calculate movement limits from sibling order,
skipping markers. The application uses document calls for every update.
The GTK host has no task model.

### Mutation and lifetime

- Validate the owning document, slot and generation for each handle.
  Do not reuse a retired identity, even after counter exhaustion. Recycle
  storage after destruction. Keep the layout private.
- Validate the destination, child kinds, anchor membership and cycles
  for the whole insertion before changing links. Inserting before oneself
  is a no-op. Reserve all required storage, including batch payloads, before
  transferring children. A failed individual mutation leaves the tree and
  pending batch unchanged.
- Moving an attached row preserves identity. `remove` detaches and keeps
  listeners. Undo remembers the row, section and successor. Restore before
  that successor if still present in the section, otherwise at its end.
  A second deletion destroys the previous detached subtree. Clearing destroys
  rows currently in Completed and leaves a separate pending deletion alone.
- `destroyTree` retires descendants and listeners together. Reject old input
  even after the same slot has been allocated again. Ordinary moves leave
  the row live.
- For Undo, capture an attachment generation with native input.
  Detaching invalidates outstanding input for that entire subtree. Undo
  restores the same nodes with a fresh attachment generation. Deliver a
  pre-delete edit after Undo and require no change, then type a fresh edit
  and require exactly one update. Test separately from slot reuse.

### Events and commits

Use the [Q020 listener tests](../../research/proofs/020-renderer/tests.zig)
as a starting point. Only listeners eligible at dispatch start may run.
Skip listeners removed before their turn. Recheck target liveness after each
callback. A handler may destroy its own target. Never retain a pointer into
movable storage across a call. Delay freeing active callback data until safe.

Keep the public insert-before semantics. The batch encoder translates a
logical position into a preceding visible sibling for GTK. Comments and
fragments have no widgets. An attached move emits one placement operation.
Use `gtk_box_reorder_child_after` within a box. Keep a host-owned reference
across detachment or reparenting. Disconnect native signals and release
that reference on destruction.

Use a versioned Tier 1 C header. Bind the host to its document, include
slot and generation in native references and carry the original input
identity back to Zig. Allocate operations and copied payloads in a per-commit
Zig arena. Call `apply_ops` exactly once per commit. The host copies anything
it retains before return. Never free storage across the ABI.

Skip equal text writes and suppress programmatic entry and checkbox echoes.
Queue genuine nested input with owned bytes until the active dispatch and
commit finish. Revalidate before delivery. Never recursively flush.
On a fatal handler error or rejected host batch, stop input, report the
error and shut down cleanly. A partially applied native batch cannot safely
be replayed. Individual mutation guarantees do not imply application rollback.

## Implementation Plan

1. **Lock the first interaction.** Define the public calls for an input,
   a button, an editable row and their events. Freeze a literal create,
   insert, edit and commit trace with a recording consumer. Check the
   version, sizes, alignment and field offsets on both sides of the ABI.
   Review ownership and errors before splitting implementation work.
2. **Open the desktop window.** Add `zig build run-todo` and connect the
   smallest document implementation to GTK. Type, click Add, rename and
   close. Exercise a move within a section and a move between containers.
   Record widget identity, focus, selection and next input separately.
   Reach this checkpoint before completing the general tree API.
3. **Complete the document.** Lock the remaining operation fixtures below,
   implement the tree and typed attributes, then test listener mutation,
   invalid inputs, allocation failures and reuse. Keep the application
   runnable after each step.
4. **Finish the todo interactions.** Add the initial fragments, markers,
   checkbox, section moves, count, boundary states, delete, Undo and Clear.
   Check the same handlers with a recording consumer and with real widgets.
5. **Prove it on the desktop.** Run the native tests, both real-key cases
   and the normal desktop walkthrough. Publish commands, platform versions,
   measured storage bounds, observed focus behavior and any failures.

## Files Summary

| Proposed paths | Responsibility |
| --- | --- |
| `build.zig`, `build.zig.zon`, `src/root.zig` | Exports, package paths and independent build targets |
| `src/native/document.zig`, `events.zig`, `batch.zig` | Document, input delivery and operation encoding |
| `include/zvelte_sdk.h`, `hosts/gtk/` | Versioned ABI, Linux widget ownership and native input |
| `examples/todo/main.zig`, `examples/todo/app.zig` | Desktop entry point and handwritten task handlers |
| `tests/native/`, `tests/compile_errors/`, `tests/gtk/` | Portable fixtures, negative compilation, native inspection and keyboard driver |
| `docs/native-todo.md` | Launch instructions, walkthrough and measured evidence |

## Definition of Done

All four checks are required. Record failures or unavailable platforms
explicitly. The implementation must build independently of the research
proofs and their private header.

The independent walkthrough passed in private Sway on the final build.
The session lock prevented the full ordinary Hyprland walkthrough, and
macOS was cross-compiled from Linux. Native macOS execution remains open.
[Launch instructions and verification](../native-todo.md#observed-results)

### 1. Normal desktop

- [ ] `zig build run-todo` opens a visible interactive window on Linux.
  Complete and record the [walkthrough](#use-cases) on a normal desktop,
  including further editing after Clear and clean shutdown. An implementer
  can perform it. The app must remain usable until closed.

### 2. Portable tests

- [ ] `zig build test` passes on Linux and macOS without GTK or a display,
  with Zig 0.17.1, zero warnings and zero leaks under `std.testing.allocator`.
  Include the following named fixtures in that gate.

| Fixture | Operations and required observation |
| --- | --- |
| Kinds | `createElement`, `createText`, `createComment`, `createFragment`, `getNodeType` report four kinds. Markers consume no GTK resources. |
| Order | `getParent`, `getFirstChild`, `getLastChild`, `getNextSibling` see each change before commit. |
| Placement | `insert` appends at null, inserts before a comment, moves an attached node and drains a fragment in order. `remove` leaves its subtree reusable. |
| Text | `getText` reads text and comment data. `setText` changes a text node in place. Overwriting the caller's buffer cannot change queued payloads. |
| Attributes | `setAttribute`, `getAttribute`, `hasAttribute`, `removeAttribute` distinguish absent from false. Compile a valid runtime boolean and require the specific wrong-type diagnostic for an integer passed to `.disabled` via Zig's `expect_errors`. |
| Listeners | `addEventListener` delivers once and `removeEventListener` stops delivery. Remove the next listener, register another, queue input and destroy the target during callbacks. Assert the exact invocation order and clean teardown. |
| Retirement | `destroyTree` invalidates descendants and their listeners. Exercise foreign handles, counter exhaustion, pending input and shutdown with an occupied Undo entry. |
| Failure | Inject allocation failures during construction, text and attribute edits, registration, moves and retirement. For a five-child fragment, check both orders and the complete pending batch after each failure. Invalid anchors, cycles and foreign children change nothing. |
| Commit | Check ordered immutable payloads and one host call per commit. Force a mid-batch rejection and verify dispatch stops, teardown succeeds and no operation is replayed. |

### 3. Storage reuse

- [x] Destroy and recreate the same size middle row across separate commits
  10,000 times. Keep the live population fixed at cycle boundaries. After
  warming up a full cycle, record slot counts and capacity high-water marks
  for the document and host mapping. Neither may keep growing. Prove actual
  reuse of the original field slot with a new generation. Replay its retired
  event against the replacement and verify zero edits. Check the portable
  store during `test` and actual GTK mappings during `test-gtk`.

### 4. Native input

- [x] `zig build test-gtk` checks mapped widgets, ordering, checkbox state,
  disabled controls, titles, count, Undo identity and host reference release.
  Programmatic writes generate zero application edits. Assert batch counts
  independently of GTK signal counts.
- [x] Run the real keyboard driver under `tests/gtk/` twice. Use a private
  Sway session and `wtype` for reproducibility. Focus a field containing
  `hello`, select `ell`, then programmatically reorder its row within its
  section. In the second run move its neighbor instead. Check row order,
  widget identity, focus and selection before signaling readiness. Inject
  `X` without refocusing. Require `hXo` in the native field and document,
  GTK caret position 2, one accepted edit to that task and unchanged
  neighbors. Time out on missing readiness or input and stop the test
  processes. Direct signal emission cannot prove this behavior.

## Risks & Mitigations

- A correct final tree can mask lost focus. Inspect the actual widget and
  the next key. Report cross-section behavior separately.
- Leaks at shutdown and unbounded growth while running need different
  measurements. Keep allocator checks and the fixed-population stress test.
- GTK callbacks can arrive while applying a batch. Count accepted edits
  independently and exercise the echo guard with text and checkboxes.

## Dependencies

Stock Zig 0.17.1. Only Linux desktop targets require GTK 4 development
files and pkg-config. Give a clear diagnostic if a requested desktop target
cannot run. Never require GTK discovery for the portable gate. The automated
keyboard run also uses Python 3, Sway and wtype.

### Research during development

For **each additional problem encountered during implementation**, use
the [clean-room research skill](../../.agents/skills/clean-room-research/SKILL.md).
Send just the behavioral question to a fresh read-only reader in
`~/src/z-kit-clean-room`. Keep project code and chat history out. Ask the
reader to look it up directly and explain the general algorithm in plain
English, or say why it is blocked. Pass the answer straight back. Keep
source and index inside the room. Write independent Zig code and tests and
append one line with the question and takeaway to the
[research log](../../research/clean-room.md). A blocked answer leaves an
open question to test locally.

Keep the planning pairs for follow-up work. Astra 6.3 uses Sol 6.2,
Fable 5.2 uses `claude-opus-5-6`, and Neon uses Gemini Carbon Low.
For Svelte behavior consult the separate [Svelte index](../SEMANTIC-INDEX.md).
See the [merge notes](drafts/SPRINT-0001-MERGE-NOTES.md) for the decisions.

## Open Questions

- Can GTK preserve native focus across section containers? Measure it in
  the first window. Require identity and title across sections and the full
  focus guarantee for both within-section moves. If cross-section focus
  proves important, compare a single box with two labeled ranges.
- Does selecting and replacing text emit multiple native notifications
  here? Determine that with the keyboard driver. One accepted edit remains
  the requirement regardless of notification count.
