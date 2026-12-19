# Issue editor domain

`Editor.init(allocator)` starts with an empty `items` list, no selection, all
issues eligible for display, and the inspector closed. Call `apply(Command)`
for each event and `deinit()` when finished. Read rows through `items.items` or
`find(id)`. Treat row pointers and text slices as borrowed until the next
command. The editor copies incoming text and owns titles, owner names, and the
filter query.

- `insert` appends an issue with a fresh `u64` ID. `move` uses the row's final
  zero-based position. `delete` saves one issue for `undo_delete`, which restores
  its original position and ID. Undo restores the deleted selection if the
  selection is still empty. Undo with an empty history succeeds without a change.
- `select`, `set_filter`, `set_query`, and `set_inspector_open` update the
  context. `visible(issue, ctx)` combines the filter mode with a case-sensitive
  title substring search. Selection survives reorder and filtering. Inspector
  visibility is independent of selection.
- `rename` overwrites same-length titles in place and allocates when length
  changes. `set_owner` assigns or clears an optional owner. `set_done` and
  `set_urgent` edit nested flags. `complete_visible` marks every matching issue
  done in a single event.
- `submit` starts a title save. Read the new ticket from `issue.save.saving` and
  use it with the issue ID to `acknowledge` the result on the same editor. Only
  the currently pending ticket can settle. Acceptance returns the state to
  `idle`, and rejection records a reason. Changed title bytes or deletion retire
  a pending ticket. Undo preserves settled rejection and restores a formerly
  pending issue as `idle`. IDs and tickets are scoped to one editor instance.
- Editing an absent ID returns `UnknownIssue`, and moving outside the list
  returns `InvalidPosition`. Acknowledgments for absent issues, retired tickets,
  or already settled tickets succeed without a change. Allocation failures leave
  the prior state available for retry.

Run the tests with Zig 0.17.1 from this directory.

```sh
zig test domain_tests.zig
```
