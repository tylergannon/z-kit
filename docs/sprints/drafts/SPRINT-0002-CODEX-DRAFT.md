# Sprint 0002 — Write and run the native todo app in ZUI

## Pyramid Index

**L0** Compile one `Todo.zui` and use it through normal GTK shutdown.

**L1** Freeze the document contracts, generate direct calls, then prove the same module with recorded operations and real input.

**L2** [Architecture](#architecture) · [Implementation Plan](#implementation-plan) · [Definition of Done](#definition-of-done)

## Overview

At `5d72283`, `build.zig:17–24,53–60` shares handwritten `todo` between tests and GTK. Replace its source with tracked compiler output. Follow [ZUI v0.1](../../ZUI.md) at `b034a2f`. Keep explicit Zig writes. Exclude reactivity, template control flow, bindings, components, reconciliation and additional hosts.

## Use Cases

- An author mounts two counters. Changing one instance’s count leaves both captions untouched until its handler calls `setText`.
- A user adds and edits a row. A section listener sees edits from new rows. Moving the row preserves its editor. Undo restores its identity while rejecting old input.

## Architecture

### Native API changes

| Boundary | Required change |
| --- | --- |
| Identity | Extend `document.zig:7–14,482–531` with copied, document-only `.id` text and case-sensitive `getElementById(id) ?Node`. Walk mounted nodes only. Preflight duplicates within incoming fragments and against other mounted nodes before mount, insertion or attached edits. Exclude the moving subtree. Free IDs on retirement. |
| Registration | Separate listener eligibility from origin checks in `document.zig:532–545,578–584`. Allow ancestor listeners. Map click, input, change and keydown to button click, UTF-8 edit, boolean toggle and field keydown. Reserve focus and blur for direct delivery. |
| Keys | Replace field activation-as-click in `hosts/gtk/host.c:146–151` with a non-consuming GTK key controller. Propose ABI v2 with keydown tag 4, explicit key and source fields. Normalize Return and keypad Enter. Only the Add field handles Enter. Preserve button activation and native typing. Disconnect controllers before freeing bindings. |

Svelte’s pinned `5ae4b593` custom renderer guide (`documentation/docs/07-misc/08-custom-renderers.md:366–392`) separates placement, removal and listener ownership. Preserve listeners across detach and retire them on destruction. Under `packages/svelte/src/internal/client/dom/elements/`, `events.js:67–82,292–293,361–367,412–418` calls custom handlers directly but handles browser delegation separately. The document must supply the logical path.

### Delivery contract

1. Follow Lightpanda’s precomputed route. At dequeue validate generation, attachment, origin and enabled ancestry. Save handles from target through mounted root and one listener count for the entire event.
2. Walk outward in registration order. Keep `target` fixed and set `currentTarget` per node. By-value events borrow one dispatch-local stop flag and payload only during callbacks. `stopPropagation()` finishes eligible listeners here, then stops.
3. Copy each registration by index immediately before calling. Skip removed listeners and retired handles. Defer cleanup. Lightpanda permits additions on later passes. Our single cutoff excludes even new ancestor listeners until the next event.
4. Recheck `liveInput` after every callback. Connected moves retain the old route exclusively. Lightpanda continues after reattachment. Here a changed stamp or destroyed target ends delivery even after immediate Undo.
5. Keep `document.zig:643–694` and `events.zig:12–41` serialization. Flush once after successful delivery, including empty writes. Unhandled keys produce no batch. Lightpanda nests synchronously. Here copied input waits until borrowed `apply_ops` returns, then gets fresh validation and routing. Handler failure or host rejection stops input, discards pending work and shuts down without replay.

## Implementation Plan

1. Freeze Zig signatures, ordered event traces, counter output and negative fixtures. Lock C and Zig version, tags, sizes, alignment and offsets before splitting work.
2. The native agent implements the changes against recording tests. In parallel, follow Q028’s host generator pattern using `Step.Run`, tracked input and `addOutputFileArg`. Parse seven native elements, self-closing controls, ordered children, visible text, quoted literals and balanced Zig expressions. Ignore indentation.
3. Copy optional script into nominal `State`, preserving fields versus container declarations. Emit separate `mount(self, doc)`, typed setters, text checks and adapters calling `handler(self, doc, event) !void`. Mount one Column, call optional `onMount` once, then let Session commit.
4. Follow Svelte’s `packages/svelte/tests/runtime-runes/samples/snippet-access-in-script/main.svelte:1–10`. Emit file-level `todoRow(self, doc, title, done) !ui.Node`. Each call builds fresh detached controls and listeners sharing stable State. Copy retained strings. Never capture arguments. Reject fixed IDs in snippets.
5. Move toolbar, scrolling sections, row markup and all handlers into ZUI. Resolve IDs, add end markers, seed via Zig loops and refresh in `onMount`. Preserve `Row.get`, `makeRow`, fields and edit counters as authored helpers or state. Save the deleted row’s successor for Undo. Fall back to its section marker if that successor moved or died. Adapt probes to State, module mount and real key payloads. Remove every build dependency on `app.zig`.

## Files Summary

| Paths | Responsibility |
| --- | --- |
| `src/zui/`, `build.zig` | Compiler, source mapping and shared module |
| `src/native/{document,events,batch}.zig`, `include/zvelte_sdk.h`, `hosts/gtk/host.c` | the native contracts |
| `examples/todo/{Todo.zui,main.zig}` | Application and thin session |
| `tests/{native,compile_errors,gtk}/`, `docs/native-todo.md` | Fixtures, probes and evidence |

## Definition of Done

- [ ] Clean build. Change only a caption, rebuild, observe and restore. Execute `zig build test --summary all` on Linux and macOS without GTK, zero warnings or leaks under `std.testing.allocator`.
- [ ] Test counters, repeated snippets, ID isolation, detach, reuse and atomic duplicate rejection. Trace child → section → root with one commit. Repeat with stop, removal, addition, move, destruction, immediate Undo and nested input.
- [ ] Run [all native commands](../../native-todo.md#test-commands), including `test-gtk`, `test-gtk-keys`, Undo and cross. Move focused row and neighbor separately. Replace selected `ell` in `hello` with real X without refocusing. Require same widget, focus, selection before typing, `hXo` in both stores, caret 2, one edit and batch, unchanged neighbors. Reject stale Undo input, accept fresh typing. Report cross-section focus separately. Require zero programmatic edit or toggle echoes.
- [ ] After warm-up, bound node, listener and GTK mapping capacities over 10,000 destroy/recreate cycles. Prove generation reuse and reject the first retired edit.
- [ ] On an ordinary Linux desktop run unflagged `zig build run-todo`. Complete the [walkthrough](../../ZUI.md#run-the-actual-gtk-application) with pointer and keyboard, including single Enter submission, whitespace rejection, boundary buttons, latest-only Undo, editing after Clear, scrolling and normal exit. Record revision, generated path, versions, display, commands, observations, exit status and gaps.

## Risks & Mitigations

Map generated spans to `.zui:line:column`. Emit source comments beside Zig expressions. Test malformed nesting, unsupported syntax, duplicate literals, unknown events, missing handlers and Zig type failures. Inject allocation failures through construction and dispatch. Disconnect listeners before releasing state, including failed mount and pending Undo.

## Dependencies

Stock Zig 0.17.1, Linux GTK 4 and pkg-config for desktop, Python, Sway and wtype for probes. [Sprint 0001 blockers](SPRINT-0001-BLOCKERS.md) leave ordinary desktop and native macOS execution open.

## Open Questions

Can GTK preserve cross-section focus? Compare Q020’s same-box move and Q027’s next-key test. Svelte’s `bindings/input.js:39–63,88–96` motivates checking selection and suppressing equal writes independently.
