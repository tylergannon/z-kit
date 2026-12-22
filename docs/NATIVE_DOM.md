# First native milestone — a Zig DOM and a GTK task list

Build a **pure-Zig document tree** and use it to drive a small GTK 4
application on Linux. The test of the design is whether handwritten Zig
can build and update a real UI using the same document calls we exercise
in memory.

## What we're building

### A standalone document

Start with one window and one `Document`. The application supplies an
allocator once. The document owns its nodes, including detached subtrees,
and releases everything left when it shuts down. It can run without a
window, a display server or GTK.

Here's the intended shape of a call site. The application supplies
`can_undo` at runtime.

```zig
var doc = Document.init(allocator);
defer doc.deinit();

const root = try doc.createElement(.column);
const undo = try doc.createElement(.button);
const caption = try doc.createText("Undo");
try doc.insert(undo, caption, null);
try doc.insert(root, undo, null);
try doc.setAttribute(undo, .disabled, !can_undo);
```

Use a concrete Zig API with a common `Node` handle. Element kinds and
attribute names are enums. Each attribute key is known at compile time and
determines the value type. For example, `.disabled` takes a boolean. Check
element compatibility and value ranges at runtime where necessary. Keep
the exact storage layout private.

Use [Svelte's 19 renderer operations](../research/svelte-index/renderer/contract.md)
as the behavioral baseline. Add explicit subtree destruction for Zig.

| Operations | What the in-memory tests must show |
| --- | --- |
| `createElement`, `createText`, `createComment`, `createFragment`, `getNodeType` | Each node reports its kind. A comment can anchor an insertion without displaying a widget. |
| `getParent`, `getFirstChild`, `getLastChild`, `getNextSibling` | Traversal sees the new order immediately, even before GTK receives the edits. |
| `insert`, `remove` | Insert before an anchor or append at `null`. Move an attached node without changing its identity. Inserting a fragment transfers its children in order and empties it. Removal leaves the subtree reusable. |
| `getText`, `setText` | Read text and comment data. Update a text node in place. |
| `getAttribute`, `setAttribute`, `hasAttribute`, `removeAttribute` | A present value of `false` is distinguishable from an absent attribute. A value of the wrong type fails to compile. |
| `addEventListener`, `removeEventListener` | A registered handler receives the event once. After removal it receives nothing. |
| `destroyTree` | Permanently retire a node, its descendants and their listeners. Reject old handles and delayed events even after reusing storage. |

### A handwritten GTK task list

Show **Active** and **Completed** sections, an input and Add button, editable
rows, a remaining count, Undo and Clear completed. Each row has a checkbox,
move controls and a delete button. Ordinary Zig event handlers make every
update explicitly through the document.

| User action | Document behavior |
| --- | --- |
| Open the window | Insert a few sample rows using a fragment. Use invisible comments to mark the ends of the sections. |
| Add or rename a task | Insert a new row or update the existing field. Keep its title through later moves. |
| Move a task up or down | Reorder the existing row. Disable unavailable moves at the ends of the list. |
| Complete or reopen a task | Move the same row between sections. Walk the active rows and update the remaining count. |
| Delete and undo | Detach the row, then reinsert that same subtree with its title and listeners intact. One level of undo is enough. Destroy the previous detached row when replacing the undo entry. |
| Clear completed | Destroy the completed rows. Later input addressed to a destroyed field must have no effect. |

Keep GTK calls inside the Linux host. It turns document changes into widgets
and sends input back to Zig. Use the [Tier 1 boundary](ARCHITECTURE.md#two-tier-boundary-design)
to submit one `ZvOp` batch per commit through `apply_ops`. The host copies
anything it retains before returning. A programmatic widget update must
never trigger a second application edit.

## What we're not building

- **Browser features.** No HTML parser, CSS engine, JavaScript runtime, Web
  integration or browser compatibility target.
- **Reactivity or compilation.** No signals, effects, automatic bindings,
  virtual DOM diffing, `.zui` compiler, generated components or hot reload.
- **A general rendering framework.** No renderer VTable, C++ dependency,
  mixed renderers, custom layout engine, GPU drawing or additional hosts.
  GTK supplies the controls, layout and styling.
- **List virtualization.** The demo can create a widget for every row.
  Reclaiming storage for destroyed nodes is still required.
- **A full task manager.** No persistence, networking, synchronization,
  multi-window coordination or general undo history.

## How we know it works

1. **Headless tests.** Cover the operations above, reject foreign document
   handles and verify cleanup on allocation failure. Run `zig build test`
   with Zig 0.17.1 on Linux and macOS without GTK. Require zero warnings
   and zero leaks under `std.testing.allocator`.
2. **Storage reuse.** Repeat the [Q027 removal and restoration case](../research/reviews/027-keyed-editor/README.md)
   10,000 times with a fixed number of live rows. Verify that node storage
   stays bounded during the run and that input sent to the first retired
   field never changes its replacement.
3. **Real GTK input.** In a field containing `hello`, select `ell`. Move
   the focused row within its section programmatically so no click steals
   focus. Type `X` without refocusing. Require `hXo`, caret position 2 and
   exactly one edit to the original task. Repeat with the neighboring row
   moving instead. Check the actual GTK field as well as the document.

Use [Q020](../research/proofs/020-renderer/README.md) and
[Q027](../research/proofs/027-keyed-editor/README.md) as references for the
widget and keyboard checks. Keep the new tests independent of their builds.
