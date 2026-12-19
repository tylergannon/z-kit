# Q009 · Controls and interpretation

## What exactly does the compiler cover?

[001](../001-reactive-zig/instrument.zig) rewrites expressions inside
top-level functions. [006](../006-compiled-list/lower.zig) takes a different
language of named cells and edits. [007](../007-checked-helper/check.zig)
checks a closed subset of helpers. [008](../008-relay/build.zig) combines
006 and 007. It never invokes 001. Evidence for each individual feature
does not establish that one compiler supports the combination.

In [the form](case.zui) the form itself and the record under `value` each
have a flag. [The build](build.zig) also compiles the same file with
`@state(Model)` replaced by `Model`. Both ordinary Zig reads see the edited
record. The generated output in `zig-out/badge.zig` reveals the divergence.

| Source context | Expression after transformation | After toggle |
| --- | --- | --- |
| Top-level function | `model.read(&model.value.value.flags.done)` | done |
| Nested function | `model.value.flags.done` | open |

The first generated `value` unwraps the store. Without that extra access
the expression silently reads the outer form. The nested version registers
no subscription either. [The test](tests.zig#L113) forces a direct read
to separate wrong addressing from missing notification. [A prototype
guard](guard.zig) catches a nested function taking `*State`. Changing
only the parameter type spelling to [an alias](alias.zui) defeats it.
Rejecting all nested functions in a small component grammar is an available
choice. This does not imply that a Zig compiler fork is necessary.

## The six field additions

[The script](evolve.py) first builds the unmodified trace and checks each
field in a separate variant with ordinary Zig calls to `toggle` and
`increment`. It requires specific compiler diagnostics from Relay.

| Added field | First relevant barrier |
| --- | --- |
| `archived: bool` | [Field sampling](../004-list-identity/model.zig#L105) lacks a switch arm. |
| Nested flags struct, fixed 48-byte title | The sampler and [setter](../004-list-identity/model.zig#L180) assume scalar fields. Zig rejects the equality expression used here. |
| Optional owner, tagged save state | [The replacement check](../003-mutator-escape/proof.zig#L65) rejects both, even though these particular values hold no pointers. |
| Borrowed title slice | The same gate rejects it. Relaxing this one has a real ownership cost. |

One added sampler arm restores the baseline trace for the boolean.
Declaring an archive badge then leaves all 18 existing bindings untouched.
The probe imports the generated binding into a test and mounts it to a
separate sink. It follows subsequent changes. The [owner](../008-relay/app.zig)
still has fixed slots, and no layout compiler assigns a new slot.
The actual nested selected flag expression separately fails in 006 with
`ExpectedIndexedTask`. These are implementation boundaries. Automatic
generation of the sampler, mount and layout remains an open alternative.

## Filtering and opaque calls

[The new compiler](compile.zig) walks Zig's AST for a restricted
`for` plus early-return query. It accepts the [same functions](queries.zig)
compiled directly as the comparison oracle. Signatures and imports are
fixture-specific. It generates three variants over the original 004 reader.
Two are deliberately weak controls. Relay has no such scan compiler.

- `untracked_length` checks length directly. A row with four points was
  followed by a qualifying row with five. The old result stayed “no”.
- `visible_fields_only` tracks the caller's `.done` read but passes a
  snapshot into `policy.urgent` without tracking its contents. A change
  from four to five points left the label at “no”. Inlining the predicate
  exposed the missing read and restored the update.
- `conservative` samples the first absent position when it exhausts the
  scan, and records both fields for a snapshot. Three queries agreed with
  ordinary Zig over [4,096 deterministic mixed edits](tests.zig#L74).

For `policy.open` over 1,024 closed tasks, the conservative binding stored
1,024 position reads, 2,048 field reads and one absent position. The
[32 unrelated point edits](tests.zig#L48) caused 32 complete reevaluations
and zero new text patches. Opening the first task cut the read set to three.
This measures dependency records and work in this implementation. Coarser
revisions, different data structures or incremental aggregates could change
the tradeoff. There is no general lower bound of 3,073 dependencies.

## Why the output comparison failed

[004 retains the old slice](../004-list-identity/model.zig#L235). In the
[formatting test](text.zig), the next evaluation reuses the same backing
bytes. By comparison time the old and new slices both contain 4. The
callback count stays unchanged and a host that copied 3 never receives 4.
No buffer dangles. Forcing evaluation on every flush still fails.

Two alternating buffers can also fail. Switching to an equally scored
task computes equal output, so the view keeps its original slice. The next
evaluation can overwrite that retained slice. Immutable strings and fresh
arena-backed output pass. The latter retains all outputs until teardown
and establishes no steady-state memory bound.

## What information was lost?

- [Both operations](edits.zig) are transformed by 007 independently.
  At five points, debit yields four and credit yields six. On a single
  shared task, ordinary sequential mutation ends at five. Neither choice
  of final writer gives five. Feeding the debit result into credit works
  in every shared case. Distinct rows with the same starting values must
  instead end at four and six. **Values alone cannot decide which rule
  applies.** This tests a proposed extension. 007 accepts one target.
- A [row checkbox](tests.zig#L162) names a position. Delaying it across a
  move affects the new occupant. Fresh clicks should do that. An editor
  holding a draft for the original task should not.
- [The editor](editor.zig) is a separate domain oracle with bounded inline
  text, an optional owner and a tagged save state. The actual board only
  supplies the event token. Submitting A, B, A leaves two indistinguishable
  A tokens. A sequence number resolves it. Likewise, replacing an old
  whole-record draft loses an intervening owner change and completion flag.
  Applying only the title preserves both. Neither a scheduler nor a signal
  can infer the application's intended conflict policy from equal data.

The experiments cover neither a general dependency graph nor a scheduler
for derived computations, nested effects and teardown. They leave the
[signals and ownership proposal](../../../docs/architecture/preliminary/zig-ui.md#signals-and-ownership)
untested as a whole. [Return to the findings](README.md)
