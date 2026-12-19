# Q011 · Can a Zig compiler step observe the write itself?

**Demonstrated for a closed subset of ordinary Zig.** The [same source](board.ui.zig)
compiles as plain Zig and through a native [AST transform](lower.zig).
An isolated edit in 10,000 rows visited two subscriptions. The write path
never searches the list for a change or copies the model. The
[previous editor trial](../010-editor-trial/README.md) covered a richer
model and used snapshots.

## The part worth trying

```zig
const old = &model.tasks[model.selected];
model.selected = i;
old.flags.done = !old.flags.done;
```

[This handler](board.ui.zig#L64) keeps the old target even after selection
changes. The generator resolves the index once. It produces a local typed
reference, reads and writes its children through generated calls and rejects
an attempt to pass the reference to an arbitrary function. A copied value
and an alias have different meanings. A call to the ordinary
[score function](domain.zig) gets a value, making the entire flags record
a dependency.

Each active view subscribes to the values it actually reads. A read of
`flags.done` observes replacement of the row, replacement of `flags` and
writes to `done`. A read of all flags also observes writes beneath them.
A write to `urgent` wakes the whole-flags reader and skips the done-only
reader. The [runtime](runtime.zig#L207) computes field numbers from the
types at compile time. Subscriptions are keyed by position, field and
whether the reader cares about descendants. A queue coalesces writes until
flush. Each run replaces its subscriptions even if the output stays equal.

This borrows the distinction between direct and descendant notifications
from [Leptos field tracking](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_stores/src/store_field.rs#L48-L112)
and [its projected writer](https://github.com/leptos-rs/leptos/blob/5385e265e6affb527d3bffe77d8fe6f24803195d/reactive_stores/src/subfield.rs#L134-L151).
Leptos also addresses parent-before-child teardown. Our flat queue has
no such guarantee. See [pinned project cache passages](../../cache-review/inventory.tsv#L5).

## What would falsify this?

- A skipped or stale read. [4,096 batches](tests.zig#L99) compare every
  write against the original module, then compare 60 rendered values per
  flush. Other cases test equal-output switching, short-circuiting,
  cancellation, storage relocation, separate stores and allocation failure.
  [Three planted faults](mutants.py) lost ancestor notifications, missed
  parent replacement or dropped the write. The tests detected all three.
- A silently accepted alias escape. [17 rejected inputs](lower.zig#L165)
  include passing a local alias to a helper and hiding an escape in an
  unused function. This is a positive grammar. Many safe calls fail too.
- **Counterexample outside this boundary.** [A host calling an ordinary
  writer](tests.zig#L170) changes the task and leaves the badge stale.
  Repeating the assignment through the generated writer does not repair
  it because the stored value is already equal. This prototype trusts the
  host to keep storage private. The file extension alone cannot enforce that.

## Work and cost

[Scale check](scale.zig), Linux x86_64, Zig 0.17.1, fast mode. Four cells
per row plus one inspector. The random case toggles a uniformly chosen
row's urgency. The shared case points every row's cells at the same task.
The measured operation includes choosing a row, editing it and flushing
numeric outputs. It excludes mounting and drawing.

| Workload | Rows | Live requested bytes | Subscribers visited per edit | View calls | Median ns/edit |
| --- | ---: | ---: | ---: | ---: | ---: |
| Random | 32 | 41,472 | 2 | 2 | 318 |
| Random | 2,048 | 2,621,952 | 2 | 2 | 546 |
| Random | 10,000 | 14,485,888 | 2 | 2 | 1,015 |
| Shared | 10,000 | 10,161,040 | 20,000 | 20,000 | 4,879,655 |

One run, median of seven batches. Notification made three key lookups
per edit. Rebuilding subscriptions has additional map work. Cells retain
spare edges until unmount. All six measured configurations made zero extra
allocator calls after mounting in this workload. Fixed visit counts still
left a measurable size effect. The full set of live cells and edges costs
memory even while idle.

## Boundary and reproduction

[012](../012-leptos/README.md) extends this same compiler with two private
helper signatures, including eight more negative cases. The original board
still uses the direct assignments and ordinary external value helper.

The grammar fixes the model parameter, task list, signatures, value helper
and expression forms. It supports value structs, optional integers, boolean
and numeric leaves, local aliases, selection, short-circuiting, writes and
whole-record replacements. The host supplies valid positions, mounts views
and flushes explicitly. Growth happens between handlers. A cell follows a
position through swap. Deletion, stable item identities, borrowed strings,
opaque mutators, nested effect lifetimes and reentrancy remain open.
Allocation failure leaves a cell queued for retry. Other cells may already
have published.

Codex verified the commands below from this directory. Generated code lands
in `zig-out/board.zig`. This is isolated evidence and creates no product
requirements.

```sh
zig build test --summary all
zig build
python3 mutants.py
zig build compare
```
