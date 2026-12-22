# Native GTK todo

Use this command from a Linux desktop with GTK 4 development files,
pkg-config and Zig 0.17.1.

```sh
zig build run-todo
```

Type a title and click **Add** or press **Enter**. Edit titles directly in
their rows. Use the checkbox to move a task between Active and Completed.
**Up** and **Down** reorder within the current section. **Delete** detaches
the row. **Undo** restores the most recent deletion. **Clear completed**
destroys the rows that are currently in Completed. The lists share a scroll
area and the Add field and commands stay at the top.

For a repeatable walkthrough, keep the app open and run
`python3 tests/gtk/desktop.py` in a second terminal with PyGObject and the
AT-SPI 2 typelib installed. The driver finds the single **Z-Kit Todo**
window, edits through accessibility and prompts for a mouse click when
GTK exposes checkbox state without an activation action. It verifies
the resulting state and closes the app through the normal window action.
The same steps can be performed manually. [Sprint walkthrough](sprints/SPRINT-0001.md#use-cases)

## Test commands

```sh
zig version
zig build test --summary all
zig build test-gtk --summary all
python3 tests/gtk/keyboard.py --native
zig build test-gtk-keys
zig build test-gtk-keys -Dkeyboard-move=undo
zig build test-gtk-keys -Dkeyboard-move=cross
```

`test` exercises the same document and application handlers with a recording
consumer, checks the C ABI and verifies the wrong-attribute-type compiler
diagnostic. It works without GTK, pkg-config or a display. `test-gtk` inspects
real GTK widgets on the current display. The Python `--native` command runs
that gate in private Sway. `test-gtk-keys` starts a private Sway session and
runs both same-section key cases with `wtype`. Each key case waits for the
probe to assert native order, editor identity, focus and selection before
sending `X`. The driver times out and stops its own child processes.

## First interaction contract

Keep a `Document` at a stable address from its first operation to teardown.
Use `createElement`, `insert(parent, child, before)` and `mount(root)` to
build and expose the window. The app registers click, edit and toggle
listeners with `addEventListener` and writes entry values with
`setAttribute(field, .value, text)`. Text and attribute getters borrow
document-owned data until that value changes or the node is retired.
Listener contexts are borrowed unless supplied with a cleanup callback.
Cleanup runs after in-flight handlers return. A cleanup callback should
release its context without reentering the document.

Bind one host with `bind(Consumer)` before the first commit. Each explicit
commit makes one host call, including an empty commit. Eligible native
input makes one commit after delivery. Input arriving during dispatch or a
commit copies its payload, waits, and is revalidated before delivery.
Host rejection or handler failure ends the session. Individual mutations
validate and reserve before changing the tree and appending operations.
Earlier successful mutations in a failing handler may remain in the
logical document. A partial native batch is never replayed.

Detaching a subtree invalidates its attachment stamp and preserves its
handles and listeners. Reinsertion uses the new stamp. Destruction retires
the handles and disconnects the GTK signal handlers. Slot generation
exhaustion permanently retires that slot. Comments and fragments have no
GTK mapping. The ABI encodes the preceding visible sibling for GTK.
[First interaction trace](../tests/native/fixtures/first-interaction.txt) · [Document operations trace](../tests/native/fixtures/document-operations.txt) · [Tier 1 header](../include/zvelte_sdk.h)

Svelte's pinned renderer types and documentation specify insert-before,
drained fragments, invisible comments and an explicit absent attribute
state. Its object renderer shows relocation preserving object identity.
The keyed block saves the next sibling while placing a range. The
editable binding checks and restores selection when writing a value.
GTK keeps its existing widget for same-box reorder, skips equal entry
writes and restores bounded character offsets when a value must change.
[Renderer contract](../research/svelte-index/renderer/contract.md) · [Object renderer](../research/svelte-index/renderer/conformance.md) · [Keyed moves](../research/svelte-index/renderer/keyed.md) · [Text binding](../research/svelte-index/platform/input.md) · [Q020](../research/proofs/020-renderer/README.md) · [Q027](../research/proofs/027-keyed-editor/README.md)

## Observed results

Linux x86-64, Zig 0.17.1, GTK 4.24.2, Sway 1.12 and Hyprland 0.57.2.
The portable gate passed with pkg-config disabled. The C ABI also compiled
as an arm64 macOS object and Zig cross-checked the portable tests for that
target. A macOS machine was unavailable for execution.

| Check | Result |
| --- | --- |
| Portable | 12 tests passed with `std.testing.allocator`, plus the C layout and negative-compilation gates. |
| GTK widget inspection | Two tests passed with GTK warnings fatal. Verified mapped order, checkbox and disabled states, count, Undo identity, release via a GTK weak reference and separate batch/signal counts. Programmatic text and checkbox changes delivered zero application edits. |
| Portable churn | Across 10,000 destroy/create cycles with separate commits, 7 live nodes and 7 slots. Slot capacity held at 10 and listener capacity at 3 after warm-up. |
| GTK churn | Across 10,000 full-row destroy/create cycles with separate commits, GTK held 55 live mappings across 57 slots with capacity 64. The document held 57 live nodes and slots, node capacity 68 and listener capacity 26. Both churn tests reused the original field slot with a new generation and rejected its retired edit. |

The key probe used two active rows, `hello` and `Plan the week`. It
checked native and document order, the same GtkEntry, focus and the two
selection bounds before notifying the driver. The tested entry was slot 24.

| Case | Placement and selection before real `X` | Result |
| --- | --- | --- |
| Focused row | Moved row 22 after row 31. Focus stayed in slot 24. Selection [1,4) → [1,4). | GTK and document `hXo`, caret 2. One accepted edit to slot 24, one GTK change, one batch. Neighbor unchanged. |
| Neighbor | Moved row 31 before row 22. Focus stayed in slot 24. Selection [1,4) → [1,4). | GTK and document `hXo`, caret 2. One accepted edit to slot 24, one GTK change, one batch. Neighbor unchanged. |
| Undo | Deleted and restored the same row and editor. The attachment stamp changed from 1 to 2. | The captured pre-delete edit produced zero accepted edits and zero batches. A fresh real `X` after focusing and selecting [1,4) produced `hXo` in GTK and the document, caret 2, one accepted edit and one batch. |
| Cross-section | Moved row 22 to Completed. The GtkEntry and selection [1,4) survived. Native focus was lost. | Next `X` without refocusing left GTK and document `hello`, caret 4, with zero accepted edits. |

### Application walkthrough

The ordinary `zig build run-todo` app, with no test flags or automatic exit,
passed the full walkthrough on a rendered private Sway display. GTK
desktop accessibility drove the entries and button actions. Wayland pointer
events activated the two checkboxes. The GTK window closed normally and
the process exited successfully.

| Step | Observation |
| --- | --- |
| Open | Two active samples, one completed sample, 2 remaining, empty entry, Undo disabled and Clear completed enabled. The completed sample was checked. |
| Add and edit | Added `Buy milk`, cleared the Add field and renamed the row to `Buy oat milk`. A whitespace-only value containing a Unicode em space added no row. |
| Reorder | Two Up clicks moved the row to the top and two Down clicks returned it to the bottom. First Up and last Down were disabled in both sections. |
| Complete and reopen | Pointer clicks moved the task to Completed and back. Remaining count changed 3 → 2 → 3. |
| Undo | Restored the deleted row, renamed it `Buy oat milk and tea` and verified one Up click moved it one position. Deleting two rows left only the second available to Undo. |
| Clear and continue | Cleared the completed sample, kept both active titles and the count, added `After Clear` and renamed it `Still editing`. |
| Scroll and close | With 24 active rows, the scrollbar moved from 0 to 614. The last field moved from window y=1155 to y=541 within the viewport and accepted a rename. The ordinary window close action exited the process. |

Normal Hyprland accepted Add, rename and reorder over accessibility while
the surface was mapped behind the lock screen. The normal visible
walkthrough remained blocked by the session lock during verification.
[Blocker record](sprints/drafts/SPRINT-0001-BLOCKERS.md)

### Independent validation

Claude Fable 5.2 launched the final app with `zig build run-todo` and
drove the visible GTK controls with Wayland mouse and keyboard input in
private Sway. It read native control state through AT-SPI and captured
the rendered window. All 35 observations passed, including editing after
Clear and scrolling to the last row. The ordinary close request returned
exit code 0. Separate Hyprland launches confirmed the real native window
opened and closed normally.

Fable reran both same-section keyboard probes. Each retained the same
editor and selection and reported `hXo`, caret 2 and one accepted edit.
With key injection deliberately suppressed, the earlier probe failed.

Independent validation exposed a stale display environment on repeated
GTK test launches and a crash when GTK initialization was retried after
a missing display. GPT-6.2 Sol changed the test runner to inherit the live
environment and guarded window creation with a default-display check.
Fable verified that the native tests worked on fresh Sway sessions using
the same warmed build cache.

### Follow-up from the document review

Astra 6.3 traced every task action through `Document` and verified the
input cases separately with a native GTK window. The ordinary todo accepts
edits unchanged. A handler that rejects an edit can leave the widget and
document with different values. A handler that transforms text can write
back while GTK is processing that edit. Address both cases when adding
controlled inputs that reject or normalize values.

The public document currently exposes its mutable batch consumer. Calling
it directly can change a widget while leaving the document unchanged.
The todo reaches GTK through the document. Keep raw batch access in the
host adapter when tightening the public API.

The review also observed silent truncation of a 70,000-byte entry value,
heading styling retained after moving its text, and the app-specific
window title set by the GTK host. These cases are deferred for the proof
of concept.

An early rerun of native inspection failed to open its display. The private
driver now waits for an active output reported by Sway IPC. GTK startup
also checks for a default display before creating a window.
