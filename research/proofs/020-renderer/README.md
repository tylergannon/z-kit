# Q020 · How far can Svelte’s renderer interface take a native Zig application?

**Demonstrated for five small examples on Linux.** One handwritten Zig application
drove the reference tree and a GTK 4 window. All 19 required operation names
from [Svelte’s experimental renderer interface](https://svelte.dev/docs/svelte/svelte-renderer#Renderer)
fit. No list-specific move, cursor setter, two-way binding or platform branch
was needed in the application. The host did have to interpret the operations
carefully. The experiment is independent of the 016 store.

Read the [1,000-word paper](PAPER.md).
Claude Fable 5.2 reviewed the manuscript alone. See the [review request](../../reviews/020-renderer/request.md)
and [full response](../../reviews/020-renderer/fable.md). The reviewed text is preserved as submitted.
The main open question is whether a compiled Svelte keyed block emits the
same sequence of operations as the handwritten example.

[Q027](../027-keyed-editor/README.md) subsequently ported the keyed block,
compared its moves to Svelte and tested the next keystroke. It extends this
private renderer with a label container and explicit subtree destruction.
The original five examples below still use detachable nodes.

## Try it

From this directory with Zig 0.17.1, run `zig build test --summary all` for the
reference tests. They use the host C header translator and need no GTK or display.
The [research ledger](../../README.md) keeps this build independent of the
product. Run `zig build test` separately at the repository root.

On Linux with GTK 4 development files and pkg-config:

- `zig build run` opens the interactive window. Click Add one, type in the
  note, toggle details, edit a task and move it. The first row wraps to the end.
- `zig build test-gtk --summary all` runs the native tests on a display.
- `python3 headless.py` builds the demo, runs those native tests in private
  headless Sway and sends Wayland keystrokes with wtype. Add
  `--screenshot window.png` to capture the window with grim after typing
  `red pear`, before inserting the extra letter. The script sets the GTK
  renderer to Cairo and disables accessibility on its private display only.

## What ran

[The examples](examples.zig) stand in for compiler output. [One script](scenario.zig)
drives both versions against literal expectations. [The reference adapter](tests.zig)
reads the logical tree. [The GTK adapter](gtk.zig) emits button signals, inserts
text via GtkEditable, waits for frames and reads native child order, mapped
state, widget addresses, sensitivity and text. A passing reference tree alone
cannot make the GTK checks pass.

| Example | Observation that would fail the check | Result |
| --- | --- | --- |
| Counter | Two clicks fail to produce `Count 2` | Passed |
| Live preview | A middle edit differs from the field, or Clear leaves the preview populated or itself enabled | Passed |
| Conditional panel | The panel appears in the wrong position relative to the toggle or stays visible after removal | Passed |
| Keyed rows | Moving key 30 from last to first and around to last changes its editor identity, title or neighbours | Passed |
| Nested component | The child summary fails to reflect a count change while visible or misses a change made while hidden when reopened | Passed |

### What the GTK experiments changed

1. **Preserve identity through the host call.** Svelte explicitly defines
   [inserting an attached node as a move](https://svelte.dev/docs/svelte/custom-renderers#Writing-a-renderer-The-tree).
   Its [each block](https://github.com/sveltejs/svelte/blob/main/packages/svelte/src/internal/client/dom/blocks/each.js#L806-L818)
   uses [insert before](https://github.com/sveltejs/svelte/blob/main/packages/svelte/src/internal/client/dom/operations.js#L427-L435).
   The GTK host calls `gtk_box_reorder_child_after` for a same-box move.
   We focused the second editor, selected characters 1 through 4 (end exclusive)
   and moved its row to the front without clicking away from the editor.
   The same widget retained the text, selection and keyboard focus. The
   control in [keyboard](gtk.zig) explicitly removes and reinserts that same
   row in one batch. It gets the order right and retains the selection bounds
   **but loses focus**. Batching by itself does not fix this. This result
   concerns GtkBox, not a virtualized GtkListView.
2. **Skip identical text and distinguish the host’s own writes.** The live
   keyboard run typed `red pear`, pressed Left four times and typed `x`.
   Both entry and preview read `red xpear`, caret 5. A subsequent programmatic
   replacement with `RED XPEAR` initially moved the caret from 5 to 0 with
   `gtk_editable_set_text` alone. The [host](gtk.c) now restores numeric
   character offsets when the two strings have equal character counts. The
   same probe kept position 5 and suppressed two synchronous changed signals.
   The native tests also check selection bounds across `cafe` to `café`.
   This policy does not map arbitrary edits, selection direction, grapheme
   clusters, input method composition or undo. An edit that changes the
   character count falls back to GTK.
3. **Respect native container limits.** A second direct child of a button
   fails at commit. A single row or column can hold multiple children inside
   the button. Automatically wrapping content would be another design choice.

## Where the interface differs

The baseline is [Writing a renderer](https://svelte.dev/docs/svelte/custom-renderers#Writing-a-renderer)
and the public type linked above, checked 2026-12-19. These are the differences
in this proof, with the reason for each. A restriction of this prototype is
not evidence that Zig or GTK requires it.

| Svelte surface | Implementation and reason |
| --- | --- |
| `createElement`, `createText`, `createComment`, `createFragment`, `getNodeType` | The four kinds are preserved. A renderer-local, nonzero `u32` identifies an object across the C boundary. Unlike Svelte’s generic typed objects, the same ID type is used for all kinds. Callers must use live IDs from this renderer. The reference accepts arbitrary element names. GTK supports `column`, `row`, `button` and `textfield`. A text node becomes a GtkLabel. |
| `getParent`, `getFirstChild`, `getLastChild`, `getNextSibling` | The logical tree answers synchronously, including pending edits and invisible comments. Asking GTK would expose internal children and omit anchors. No native widget is allocated for a fragment or comment. |
| `insert`, `remove` | Before-anchor and null-for-append semantics are preserved. Fragments drain in order. Host operations refer to the preceding visible sibling because GtkBox places children **after** a sibling. Moving to another parent or into a fragment detaches the widget and may lose focus. Removal leaves it reusable. |
| `getText`, `setText` | Get reads text and comment data. Set updates a text node. A field’s editable value is an attribute. Native strings must be valid UTF-8 without embedded NUL for C string APIs. |
| `getAttribute`, `setAttribute`, `removeAttribute`, `hasAttribute` | Tagged string, boolean, signed 32-bit integer and explicit null replace JavaScript’s open-ended values. Get returns an optional tagged value rather than a nullable string. The reference distinguishes present-null from absent. There is no JS undefined or compiler here. GTK accepts string `value` and `placeholder` on entries, integer `spacing` on boxes and boolean `sensitive` on widgets. Removal resets these to defaults. Unsupported tags, values (including explicit null) and attributes fail the native commit. No CSS support. |
| `addEventListener`, `removeEventListener` | A function plus a borrowed context replaces a JS handler. The reference accepts named events. GTK translates `clicked` to `click` and `changed` to `edit`, with a UTF-8 value. Native signals are connected once per widget and listeners live in Zig. Identical registrations are deduplicated. Capture and passive options return an error. No propagation or arbitrary JS argument lists. The guard assumes callbacks during a batch are echoes for these two signals only. |
| Optional `embed`, `host` | Omitted. Each run targets a single renderer. The Zig `Host` type below is the batch consumer, unrelated to Svelte’s mixed-renderer hook. |

### Additional Zig and Z-Kit contracts

- [Renderer](renderer.zig) is the concrete Zig interface and in-memory
  reference. Use `Renderer.init(allocator, null)` or supply a typed `Host`.
  Both use the same logical operations. Compile-time checks apply to the
  function signature and [ZvOp layout](zvelte_sdk.h), not the host’s supported
  tags or attribute names. There are no per-platform application generics.
- `commit()` sends one native batch per mount or event. This follows the
  [Tier 1 contract](../../../docs/ARCHITECTURE.md#tier-1-zvop-semantic-retained-node-ops-optional-seam).
  The private proof header describes only this experiment. It is not a
  published SDK. Each batch owns copies of transient strings in a Zig arena
  until `apply_ops` returns. GTK holds its own references. A recorder checks
  that two successive writes in one batch retain both values.
- Zig operations can return errors. Invalid links fail before changing the
  tree. A failed multi-operation event or rejected host batch has no rollback.
  End the session on error. Event values are borrowed during dispatch.
  Getter results are borrowed until the corresponding data changes or teardown.
- `deinit()` releases the entire tree. The fixed examples reuse a detached
  panel. Nodes, widgets and registered listeners otherwise stay allocated
  until teardown, unlike JS garbage collection. Application and handler
  contexts must remain valid while registered. A long-running app creating
  unbounded numbers of fresh nodes needs explicit retirement.
- Application authors supply property updates and event handlers by hand.
  [Svelte’s custom element binding restriction](https://svelte.dev/docs/svelte/custom-renderers#What%E2%80%99s-supported)
  requires no workaround here. There is no compiler, `bind:`, automatic
  dependency tracking, general keyed diff, mixed rendering, virtualization,
  shared Flexbox engine, AppKit or HMR in this trial.

## Run record

Codex (Astra), 2026-12-19, x86_64 Linux, Zig 0.17.1, GTK 4.24.2.
Seven reference tests passed in debug and fast builds, including allocation
failure injection. Five native tests passed with GLib warnings fatal.
The separate keyboard check passed. The repository root’s one test passed.
Zig tests used `std.testing.allocator` with no reported leaks. This does not
measure GTK’s internal allocations. The tests and implementations were
written together. No human interaction or platform comparison is claimed.
