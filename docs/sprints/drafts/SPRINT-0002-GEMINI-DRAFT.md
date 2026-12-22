# Sprint 0002: Write and run the native todo app in ZUI

## Pyramid Index

- **L0** Replace `examples/todo/app.zig` with compiled `examples/todo/Todo.zui` in portable tests and GTK 4.
- **L1**
  - Lock the DOM and GTK additions (`id`, bubbling, `keydown`, ABI v2) before parallel work.
  - Build a native Zig `.zui -> .zig` tool emitting separate `State`, `mount` and local snippets.
  - Prove identity, focus, Undo, bounded reuse and caption rebuild on the generated module.
- **L2** [Overview](#overview) · [Use Cases](#use-cases) · [Architecture](#architecture) · [Implementation Plan](#implementation-plan) · [Files Summary](#files-summary) · [Definition of Done](#definition-of-done) · [Risks & Mitigations](#risks--mitigations) · [Dependencies](#dependencies) · [Open Questions](#open-questions)

## Overview

This sprint plans ZUI v0.1 against the document's DOM (`src/native/document.zig`, `hosts/gtk/host.c`) so `examples/todo/Todo.zui` drives `zig build run-todo`. Markup creates controls and binds listeners while Zig handlers own state and explicit writes.

Choices rest on the native code, the pinned Svelte 5.61.1 cache (`5ae4b593`: custom-renderer types, `events.js`, `SnippetBlock.js`, `input.js`), and isolated Lightpanda research on key activation, focus, edit echo, default actions and dispatch lifetime. Reactivity, control flow, components, CSS and HMR stay deferred.

## Use Cases

| Case | Required behavior |
| --- | --- |
| Counter | Two `Counter.zui` instances hold separate counts. State edits without `setText` leave captions unchanged. |
| Caption edit | Changing one caption only in `Todo.zui` updates GTK on rebuild with no manual codegen. |
| Open and Add | Two active rows, one completed, `2 remaining`, empty field, disabled Undo, enabled Clear. Click or Enter adds one row. Whitespace adds nothing. |
| Edit and move | Renaming and moves keep widget identity, selection `[1,4)` and caret `2` on real `X`. End Up/Down disable. |
| Toggle, Undo, Clear | Toggling switches sections. Delete detaches and enables Undo. Undo restores position and drops stale edits. Clear destroys completed rows. |

## Architecture

### Native `.zui -> .zig` compiler

A stock-Zig host tool runs via `Step.Run` and `addOutputFileArg` (no `comptime` parsing, per `AGENTS.md`).

- **State and mount.** `<script lang="zig">` becomes `pub const State = struct { ... }` with fields untouched. Separate `pub fn mount(self: *State, doc: *ui.Document) !void` preserves `Zcu` hashing (`docs/COMPILER_AND_HMR.md`), builds the root `Column`, binds listeners, mounts and calls optional `self.onMount(doc)`. Errors unwind via `errdefer`.
- **Markup and attributes.** `Column`, `Row`, `Heading`, `Scroll`, `Field`, `Checkbox`, `Button` map to `ui.Element`. Attributes lower to `doc.setAttribute` with comptime keys (`.checked`, `.disabled`, `.value`) so Zig checks types. Braces evaluate once. Per Svelte (`bind-directive/_config.js:L4`), two-way element bindings fail compilation.
- **Snippets and diagnostics.** Per Svelte (`SnippetBlock.js:L13-L60`), `{#snippet todoRow(title: []const u8, done: bool)}` lowers to `pub fn todoRow(self: *State, doc: *ui.Document, title: []const u8, done: bool) !ui.Node` returning a detached `ui.Node` with borrowed parameters. Bad markup, nesting, duplicate root IDs and unknown events fail at `file.zui:line:column`. Generated Zig adds `// source: file.zui:line:col` for Zig errors.

### Native API changes (Document and GTK host)

`document.zig` lacks IDs, bubbling and `keydown`, and `host.c:L149` wires `GtkEntry` `"activate"` to `ZV_CLICK`. The native agent handles four areas.

| Area | Contract | Grounding |
| --- | --- | --- |
| **ID lookup** | Store owned optional `id` on `Slot`. Expose only `doc.getElementById(id) ?Node` via linear mounted walk. Reject duplicate IDs before mutating on attach. Hide detached subtrees until reinsert. | Bounded 10,000-cycle storage, zero index churn. |
| **Bubbling** | Add `currentTarget` and private `*bool` (stack-local in `deliver`) to `ui.Event` so by-value `stopPropagation()` stays safe across listener edits. Allow `addEventListener` on any element for bubbling kinds while keeping origination checks in `dispatch`. Snapshot target-to-root path before callbacks, deliver target then ancestors, finish current-node listeners on stop, skip removed listeners and sweep after unwind, halt on destroy or attachment change, flush one batch. Keep `onfocus`/`onblur` target-only. | Lightpanda snapshot/unwind rules, Svelte `events.js:L67-L101` direct delivery and same-element stop rule. |
| **Key delivery** | Bump `ZV_ABI_VERSION` to `2` (`zvelte_sdk.h`, `batch.zig`, `abi.c`). Add `ZV_KEYDOWN = 4` with key tag (`enter`, `escape`, `tab`, `other`). In `host.c`, replace entry `"activate"` with `GtkEventControllerKey` (`key-pressed`) returning `FALSE` so typing (`ZV_EDIT`) works and Enter submits once via `onkeydown`. Keep button `"clicked"` and echo guards. | Lightpanda one-stage key-vs-activation rule and echo suppression. Defers `preventDefault()`. |
| **Lifetime and focus** | Keep widgets, listeners and caret across same-box moves (`gtk_box_reorder_child_after`) and `remove`. Retire listeners on `destroyTree`/`deinit`. No `blur` on detach. Report cross-section focus separately. | Svelte `08-custom-renderers.md:L389-L396`, `input.js:L39-L63`, Lightpanda focus rules. |

## Implementation Plan

1. **Freeze contracts.** Lock `Document` API, ABI v2 checks, golden bubbling trace and golden Zig for `Counter.zui` and `Todo.zui`.
2. **Lane A (native agent).** Implement `id`, bubbling with `stopPropagation`, `ZV_KEYDOWN`, GTK `GtkEventControllerKey` and portable bubbling/ID/Undo/OOM tests.
3. **Lane B (Compiler).** Build `tools/zui_compiler/` with `Step.Run`, `line:col` validation, codegen, `Counter.zui` tests and negative diagnostics.
4. **Integrate `Todo.zui`.** Write `examples/todo/Todo.zui`, drop `app.zig` from the todo graph and update `examples/todo/main.zig`.
5. **Adapt probes.** Update `tests/gtk/native.zig` and `tests/gtk/keyboard.zig` to use `getElementById` and generated hooks.
6. **Verify gates.** Run caption rebuild, `zig build test --summary all`, `test-gtk`, `test-gtk-keys`, 10,000-cycle reuse and `zig build run-todo`.

## Files Summary

| Path | Responsibility |
| --- | --- |
| `include/zvelte_sdk.h`, `src/native/batch.zig`, `tests/native/abi.c` | ABI v2 `ZV_KEYDOWN`, key tag, layout checks |
| `src/native/document.zig`, `src/native/events.zig` | `id` lookup, bubbling, `stopPropagation`, `keydown` |
| `hosts/gtk/host.c` | `GtkEventControllerKey` replacing entry `activate` |
| `tools/zui_compiler/` | Native Zig `.zui -> .zig` compiler |
| `examples/todo/Todo.zui`, `examples/todo/main.zig`, `build.zig` | ZUI todo, session owner, `Step.Run` wiring |
| `tests/native/`, `tests/compile_errors/`, `tests/gtk/` | Portable suites, negative checks, GTK/key probes |

## Definition of Done

- [ ] `Todo.zui` owns layout, sections, `todoRow`, listeners and handlers without `app.zig`.
- [ ] Clean-build caption edit in `Todo.zui` updates GTK, then restores cleanly.
- [ ] `zig build test --summary all` passes on Zig 0.17.1 with zero warnings/leaks (`std.testing.allocator`): counters, typed attributes, `.zui` errors, IDs, bubbling/stop/move/destroy/Undo traces and OOM failures. Report Linux and macOS separately.
- [ ] `zig build test-gtk` and `zig build test-gtk-keys` pass (`hXo`, caret `2`, one edit, one batch, Undo rejection, cross-section report, 10,000-cycle reuse).
- [ ] Interactive `zig build run-todo` completes walkthrough and close, logging revision, toolchain, display, generated path and gaps.

## Risks & Mitigations

- **Enter double-submit or lost typing.** Replacing entry `"activate"` with `key-pressed` returning `FALSE` preserves typing and submits once. Assert batch and row counts.
- **Probe drift.** Resolve controls via `getElementById` and expose `accepted_edits`/`last_edit` before retiring `app.zig`.
- **OOM leaks.** Guard `mount` and snippets with `errdefer doc.destroyTree(root)`.
- **Evidence conflation.** Keep private Sway distinct from normal desktop and macOS cross-compile from execution.

## Dependencies

Stock Zig 0.17.1. Portable tests and compiler need no GTK or display. Linux desktop targets need GTK 4 and `pkg-config`. Automated key probes need Python 3, Sway and `wtype`.

## Open Questions

- Share a renamed `detail` field in `ZvInput` v2 for checkbox/key tags or add `key`?
- Drop comment end-anchors for `doc.insert(section, row, null)` and update the `active_end` probe?
- Keep `accepted_edits`/`last_edit` in `Todo.zui` `State` or in a test bubbling listener on `#active`?
- Confirm cross-section focus stays observe-and-report only for v0.1.
