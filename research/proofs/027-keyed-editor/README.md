# Q027 · Editing a keyed task through a Zig port of Svelte

**A retained editor follows its key to a different list position and to a new
record under the same key.** Deleting the branch retires that editor. Restoring
the same key after a flush creates a new editor and the old event target is
rejected. The test checks the task data, native entry and separate label.

This is a hand translation of one compiled custom-renderer component. Svelte
runs separately to supply the reference. The native program needs no JS.
The implementation reuses [Q020](../020-renderer/README.md) and its private
batch ABI. It stays outside the product build.

## Run it

From this directory with Zig 0.17.1, run `zig build test --summary all`.
The five reference tests need neither GTK nor Node. On Linux with GTK 4
development files and pkg-config, run `zig build run` to open the editor.
Edit the middle field, swap twice, replace task 20 and edit it again.
Removal and restoration create a fresh task titled `20`.

`zig build test-gtk` runs on an existing display. `python3 headless.py` runs
that test plus the keyboard scenario on a private Sway display with wtype.
Add `--screenshot window.png` with grim installed to capture a frame.

To verify the independent reference from the [source](reference/Editor.svelte),
run the following in [reference](reference).

```sh
npm ci --ignore-scripts
node --conditions=browser check.mjs
```

The script compiles with Svelte **5.62.0** and checks the exact
[generated JS](reference/editable-component.mjs) from the original experiment.
This differs from the 5.61.1 reading index. It then runs that component and
tests same-key replacement through the original field. A second compilation
adds only a collection setter for structural tests. Pass `--write` to
regenerate [moves.txt](reference/moves.txt) deliberately. Each line gives the
next keys, then the actual row insertions in order. For example `20>30` moves
or inserts row 20 before 30. Zero denotes the end anchor in these fixtures.

## Follow one edit

Read [editor.zig](editor.zig) alongside the generated JS. The model owns a
collection of tasks. Each keyed branch has a separate source for its current
task. The row's event handler captures that source, reads the current task
when invoked and assigns its title. It has no renderer writes.

The template effect reads both the item and the title. A change to either
marks the effect dirty. At flush it sets the field value and mirrored text
from the model. Swapping tasks keeps the item sources equal. Replacing a task
under the same key changes the branch's item source and redirects the next
read to a new title slot. Even if storage moves, handles carry a slot and
generation. A slot never stores a pointer into the collection.

| Svelte 5.62.0 under `src/internal/client` | Zig port and reason for each adaptation |
| --- | --- |
| `dom/template.js` — `from_tree`, `append` and child navigation | [Static tree descriptions](editor.zig) create fresh nodes through [fromTree](runtime.zig). Each template has a single root, so the port omits temporary single-root fragments. A comment marks the controlled list end. The host supplies the parent and explicit renderer in place of JS module context. |
| `dom/blocks/each.js` — `each`, `create_item`, `reconcile`, `move`, `link` | [Each](runtime.zig) maps keys to linked branch effects and updates item sources before reconciliation. Seen flags and contiguous run lengths replace JS sets and arrays. The shorter matched run goes forward, otherwise the skipped item goes back. A detached root suffices for a new offscreen branch. The one-node range needs one insert. |
| `reactivity/sources.js`, `runtime.js`, `proxy.js` — `get`, `set`, property writes | [SignalStore](signals.zig) uses explicit assignments and copies input bytes during dispatch. Zig has no proxy traps. Each source has one reader in this component and each template reads two sources. These are specialization limits. |
| `reactivity/effects.js`, `reactivity/batch.js` — `branch`, `template_effect`, teardown and flush | The list owns stable branch allocations, each owning its row context and one template effect. The synchronous host flushes the block first, visits branches in order, runs dirty effects and submits one native batch. Scanning costs O(rows) even for one edit. There are no user effects or asynchronous batches here. |
| `dom/elements/events.js`, `dom/elements/attributes.js`, `render.js` — `event`, `set_value`, `set_text` | Explicit contexts replace closures. Unchanged values skip writes. Q020 handles native focus, caret and synchronous change echoes. A label container wraps the text node's GtkLabel. |
| Branch destruction and JS reachability | `remove` permits reinsertion. Explicit `destroyTree` releases logical payloads and listeners and sends `ZV_DESTROY` for native references. This private lifetime operation leaves the Svelte movement vocabulary unchanged. Unmount disconnects the component and preserves the host's model. |

The port follows Svelte's [MIT license](SVELTE-LICENSE.md). The demo buttons
are a host shell around the three exported operations plus the extra list
setter. Only the shell and [GTK driver](gtk.zig) know about native controls.

## Evidence and limits

On Linux with GTK 4.24.2, the [reference tests](tests.zig) passed in debug
and fast modes. The native test and headless keyboard scenario passed.

- The reference compared all 131 post-mount collection updates with Svelte's
  row insertions and checked both branch and node order. This includes all
  three-key and five-key permutations in sequence, then mixed changes. It
  compares the row operations, without claiming equivalence of every call.
  Another 2,000 deterministic mixed updates checked order and surviving
  editors against the requested keys independently of JS.
- Starting at 10, 20, 30 the first swap moves 10 before 30. The reverse
  moves 20 before 30. With text selected in 20 before each swap, the same
  GtkEntry retained focus and selection. Real keys produced `Wx apples` and
  `Wy apples`. After replacement, a new selection and key produced `z apples`.
  The model, entry and separate label agreed and the other titles stayed put.
- Two writes before a flush ran one template once. Deleting a dirty row
  released its item and listener. An event to the old field after recreation
  failed. Unmount left zero subscriptions and the edited title survived
  remount. Allocation failure injection covered the main edit and removal
  sequence with `std.testing.allocator`. Rendering errors end the session.
  There is no rollback of a partially applied batch.

Q020 still reserves a slot for every historical node ID in Zig and GTK.
Retirement frees the contents but repeated creation grows those tables.
The tests check host references and Zig allocations, not GTK internals.
The host and mounted list stay at stable addresses. Structural writes flush
before the next native event. Delayed events crossing a same-key replacement,
recycled widgets, IME composition, multi-root branches, general reactive
graphs, AppKit and automatic Zig generation remain outside this proof.
