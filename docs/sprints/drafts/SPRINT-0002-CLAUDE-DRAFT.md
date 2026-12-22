# Sprint 0002 draft (Claude): Write and run the native todo app in ZUI

## Pyramid Index

- **L0** One `Todo.zui` file compiles to a Zig module that replaces the handwritten todo builder and handlers.
- **L1**
  - The native API gains an `id` with one lookup, bubbling, a key event and a teardown that cannot fail.
  - The compiler is a host build tool that emits `State`, `mount` and one function per snippet.
  - Contracts and fixtures freeze first. Document, compiler and GTK work then proceed in parallel.
- **L2** [API changes](#architecture) · [Build order](#implementation-plan) · [Gates](#definition-of-done) · [Risks](#risks--mitigations)

## Overview

The document already has generational handles, copied strings, fragments, attachment
stamps and a serialized queue. Three facts in the current code block [ZUI v0.1](../../ZUI.md).
Delivery matches listeners on the target only (`src/native/document.zig:649`).
`supports` refuses a click listener on a section (`document.zig:577`).
GTK reports field activation as a click (`hosts/gtk/host.c:149`).
This sprint plans those changes plus the compiler. Implementation and desktop
acceptance follow separately.

## Use Cases

| Who | Does | Sees |
| --- | --- | --- |
| Author | Edits a caption in `Todo.zui`, runs `zig build run-todo` | The new caption, no manual generation |
| Author | Calls `todoRow(self, doc, title, false)` in a handler | A fresh detached row with its own listeners |
| Author | Puts one `oninput` on a section | Edits from rows added later |
| Tester | Runs portable tests without GTK | The same generated module on a recording consumer |

## Architecture

### Native API changes

| # | Request | Shape | Source |
| --- | --- | --- | --- |
| B1 | `Attribute.id` on any element, document-only, no `ZvOp` | Text value, copied like `value` | Adopted from the reference |
| B2 | `getElementById(id) ?Node` | Linear walk from `root`, `null` when missing or detached | Adopted membership rule. The reference keeps a hash table and count per ID. We skip the table |
| B3 | Reject a duplicate ID in `insert`, `mount` and `setAttribute` before queueing any operation | `error.DuplicateId`, tree unchanged | **Invented.** The reference lets the first in tree order win |
| B4 | Split `supports` into "can originate" and "can listen" | Any element may listen for the four bubbling kinds | Spec |
| B5 | Bubble along a recorded path | See below | Path and stop rules adopted. Stamp recheck is ours |
| B6 | `InputKind.key = 4`, `ZV_KEY`, ABI version 2 | Key code travels in the existing `checked` word, renamed `detail`. Size and offsets unchanged | **Invented**, needs the ABI assertion |
| B7 | `discard(node) void` for a never-attached subtree | Capacity reserved at creation so teardown cannot fail | **Invented.** The reference leaves partial work for arena teardown, which our leak gate forbids |

**Bubbling.** Before any callback, `deliver` copies the handles from target
to root into a reusable buffer and notes the current listener serial. It
visits each node in order and runs registrations for that node up to the
noted serial. `Event` gains `current_target` and a pointer to a flag in the
`deliver` stack frame. `stopPropagation` sets that flag. The flag lives outside
the listener list, so a callback that adds or removes listeners cannot move it.
After every callback the document rechecks `liveInput` on the target, as it does today
at `document.zig:654`. One flush follows the whole path.

**Keys.** A capture-phase key controller on each field sends `ZV_KEY` and
returns false so typing proceeds. The `activate` hookup at `host.c:149` goes
away, which leaves one route for Enter. A key with no eligible listener
flushes nothing, as `delivered` already guards at `document.zig:656`.

### Compiler output

| Authored | Generated |
| --- | --- |
| `<script lang="zig">` body | `pub const State = struct { ... }`, copied verbatim |
| Root markup | `pub fn mount(self: *State, doc: *ui.Document) !void` |
| `{#snippet name(args)}` | File-level `pub fn name(self, doc, args) !ui.Node` with `errdefer doc.discard(root)` |
| `onclick={increment}` | A typed adapter that casts context to `*State` and registers with a null cleanup |

Whitespace-only text between tags is dropped. Adjacent text joins into one
node. Any element may self-close. Bad nesting is an error with no repair.
These rules differ from the reference parser on purpose. Each generated
line that carries authored Zig ends with a `// Todo.zui:L:C` comment, so
Zig's own error excerpt names the source.

### Svelte grounding

Cache excerpts provided by coordinator, from the pinned Svelte `5ae4b593` snapshot.

| Choice | Excerpt |
| --- | --- |
| A stop skips ancestors but the current node's listeners still run | `events.js:89-90` |
| `currentTarget` changes per path node and is cleared after delivery | `events.js:361-362`, `events.js:434-440` |
| A top-level snippet is hoisted so script can call it | `SnippetBlock.js:94-96` |
| Input tests check selection with a bounded end, then the next key | `bindings/input.js:43-59` |
| The listener pair carries no ownership token, so the native `Listener` handle and `destroyTree` sweep own cleanup | `custom-renderer/types.d.ts:71-74` |

## Implementation Plan

| # | Task | Owner | Depends on |
| --- | --- | --- | --- |
| 1 | Lock B1 to B7 signatures, `@sizeOf` and `@offsetOf` checks, `tests/native/abi.c` | Frontier | none |
| 2 | Write golden fixtures: event trace, `Counter.zui` output, six diagnostics | Frontier | 1 |
| 3 | Probe GTK key capture on `GtkEntry` in private Sway | Frontier | none |
| 4 | Implement B1 to B5 and B7 with failing-allocator tests | Worker A | 1, 2 |
| 5 | Implement the compiler tool and `Step.Run` wiring | Worker B | 2 |
| 6 | Implement B6 in the document and `host.c` | Worker C | 1, 3 |
| 7 | Write `Todo.zui`, point the `todo` module at the generated file, adapt `main.zig` | Worker B | 4, 5, 6 |
| 8 | Port probes from `session.app.*` fields to ID lookup | Worker B | 7 |
| 9 | Review lifetimes, ABI and drift, then run the desktop walkthrough | Frontier | 8 |

## Files Summary

| File | Change |
| --- | --- |
| `src/native/{document,events,batch}.zig`, `include/zvelte_sdk.h` | B1 to B7 |
| `hosts/gtk/host.c` | Key controller, drop field activate |
| `tools/zui/` (new) | Parser, emitter, diagnostics |
| `examples/todo/Todo.zui`, `examples/counter/Counter.zui` (new) | Authored sources |
| `examples/todo/main.zig`, `build.zig` | Generated module wiring |
| `tests/native/`, `tests/gtk/`, `tests/compile_errors/` | Fixtures, ported probes, negatives |

## Definition of Done

Every gate in the [spec](../../ZUI.md#definition-of-done) stands. This plan adds testable handoffs.

- [ ] Task 1 merges with ABI assertions green before tasks 4 to 6 start.
- [ ] The bubbling trace fixture passes on the document with no compiler present.
- [ ] `Counter.zui` output matches its golden file with no native changes present.
- [ ] Failing each allocation inside a snippet call leaves zero leaks and an unchanged tree.
- [ ] Typing `X` after a reorder still yields `hXo`, caret 2, one accepted edit and an unchanged batch count.
- [ ] The report names platforms actually run and separates private Sway from an ordinary desktop.

## Risks & Mitigations

| Risk | Mitigation |
| --- | --- |
| `GtkEntry` swallows keys before our controller | Task 3 runs first. Fallback sends activate as a key with an explicit source |
| The Add field's key listener flushes an empty batch per keystroke | Decide in task 1 whether an empty batch skips `apply`. Check both existing fixtures |
| Probes rely on `active_end` markers and `Row.get` | Keep `Row` as a script helper. Replace markers with a null anchor |
| Generated file lives in the cache and cannot use relative imports | Allow named module imports only and diagnose the rest |

## Dependencies

- Sprint 0001 remains in progress. Its GTK probes must be green before task 8.
- This session could not read the Svelte snapshot directly. Only the five excerpt rows above were checked. Other index leaf ranges remain unopened.

## Open Questions

- Should `onfocus` and `onblur` be a compile error in v0.1, since the todo app never consumes them?
- Which keys get names beyond Enter, and does `other` carry the raw GTK value?
- Does B3 need proof beyond the atomic-failure tests, given it departs from the reference?
- Should `discard` also serve the handwritten app's failure paths?
