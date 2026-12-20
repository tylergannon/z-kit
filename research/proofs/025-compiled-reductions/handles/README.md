# Q025 typed handles

Run `zig build test -Dreactivity=handles` from the trial directory. Run
`zig test handles/driver.zig` there for additional compiler checks.

The driver reads Zig's AST. It requires a zero-initialized usize, one loop
over the input, and a return of that accumulator. It extracts additive
updates into a row function. Neither the slice nor the running sum is in
scope when lowering expressions. Unknown names, indexing, extra captures,
and non-additive updates select the original reduction and original edits.

A public edit borrows each incoming mutable row once, checking the current
slice and stride. A draft gets no subscription. Private helpers receive
typed handles carrying the leaf offset as data, so same-typed subtrees share
one helper body. Pure readers can borrow by-value struct arguments for the
call. Explicit whole-struct snapshots subscribe to all copied leaves.

The cache stores the last observed leaf mask and contribution. A single
literal increment per loop fits its contribution in one bit. Other sums
store a usize. The first pending row stays in the plan. Further rows share
a preallocated queue with a dirty bit per entry. Initial storage for the
public counter is one byte plus one usize per row, excluding the plan.
Each flush subtracts old amounts from the old total and separately adds new
amounts before combining them. Removal defers publication until flush.
Structural changes require clean batches as specified in the trial.

This is a closed subset for ordinary named structs, primitive values,
borrowed immutable byte slices, direct calls, and simple branches. It
assumes valid input and pure readers. Unknown expressions or edits can
force the entire module to fallback. Complex signatures, generic helpers,
escaped identifiers, and names colliding with generated declarations
(`Plan`, `incremental`, `__h_*`) may be rejected. This trial has one
reduction and no persistent handles outside synchronous calls.
