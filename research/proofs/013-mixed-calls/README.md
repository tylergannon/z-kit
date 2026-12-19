# Q013 · Can one Zig helper edit both reactive state and an ordinary draft?

**Yes, for the tested subset.** Mark the root type once. In the same
[handler](mixed.ui.zig#L5), call the same helper on a live task and an
ordinary draft. The application author uses Zig pointer and field syntax.

```zig
const Board = @import("ui").State(d.Model);

pub fn both(board: *Board, draft: *d.Task, i: usize) void {
    complete(&board.tasks[i]);
    complete(draft);
}
```

The [helper](mixed.ui.zig#L18) passes a nested field through a local alias
into a second helper. Only the live task produces notifications. See
[the guardrail for public drafts](#where-the-contract-breaks) before using
this result. This is standalone research. The syntax remains disposable.

## What was compiled

The [trial](TRIAL.md) uses three builds of the same [source](mixed.ui.zig).
Ordinary Zig sees an [identity marker](ui.zig). The [build tool](build.zig)
generates two reactive versions with the same [011 runtime](../011-observed-writes/runtime.zig).
A separate rejection test allows at most one representation per helper.

| Strategy | Generated helper declarations | Helper definitions in debug LLVM IR | Outcome |
| --- | ---: | ---: | --- |
| One representation only | — | — | Refuses the second call at line 7 |
| Generate concrete functions | 10 | 10 | Direct calls |
| Emit `anytype` and use Zig compile-time checks | 4 | 10 | Direct calls |

[The compiler](lower.zig#L67) collects signatures before lowering bodies.
It binds locals within each function. A reference carries its origin, while
a value assignment materializes a copy. The concrete backend keys generated
declarations by helper and argument representations. For a proxy it records
the field path, independent of the actual row index. For the generic backend
[the accessors](access.zig) use compile-time type checks. Here is the
important part of the generated generic handler.

```zig
spec_complete_0(board.row(i));
spec_complete_0(draft);
```

Zig emitted two different direct call targets. The ten definitions break
down into two for `complete`, three for `mark`, four for `movePoint` and
one for `score`. The two reactive paths `flags` and `backup` have the same
domain type but different proxy types in 011. The transfer uses every
combination of two plain or tracked arguments.

**Recommendation.** Start with the generic emitter. It delegates creating
specializations to Zig. It did not reduce the number of compiled helper
bodies. Additional independently varying arguments can multiply that count.
This is a measurement of debug definitions, with no conclusion about final
binary size, compile latency or end-to-end rendering speed.

## Where the contract breaks

1. **Choosing a target at runtime.** A [choice of two rows](mixed.ui.zig#L73)
   uses one representation. A [choice between a row and a draft](mixed.ui.zig#L99)
   requires two. The first implementation rejected a named mixed alias.
   [The revision](lower.zig#L311) puts the remaining statements inside
   each arm. The original condition runs once. This preserves a [captured
   target](mixed.ui.zig#L108) even after changing both the condition and
   index. Only one such split per body is allowed to limit code growth.
   A second split and nested incompatible targets are negative fixtures.
2. **A plain pointer can still name live storage.** [This host](tests.zig#L221)
   passes the second row as the draft. Both rows change. The second badge
   stays stale. Compiler inference from the public input types cannot
   establish exclusive ownership of the underlying data.
3. **Narrower boundary tested.** [Accept and return a draft by value](mixed.ui.zig#L116).
   A local copy can be edited using the very same helper. The [test](tests.zig#L239)
   supplies a different live row and then the target row itself as the seed.
   Both work for [this value-only schema](domain.zig). A shallow copy of a
   mutable slice would still share data. Hosts must also keep the store private.

This is a closed grammar with one recognized marker, a fixed list and
limited parameter and expression forms. It handles direct calls in one
module. The ordinary model has no borrowed payloads. The language rejects
opaque calls, pointer returns, mutable alias rebinding and unrecognized
operations. This validates particular cases. It does not provide general
Zig escape analysis, a complete type checker or support for arbitrary
external functions. The by-value score helper always receives a copy.
011's runtime still schedules views using callbacks. The direct-call claim
concerns the generated helper selection only.

## Reproduce

Codex verified this on Linux x86_64, Zig 0.17.1 with LLVM, and Python 3.
Keep the sibling 011 directory. Run in this proof directory.

```sh
zig build test --summary all
python3 inspect_calls.py
```

- [Tests](tests.zig#L129) replay 4,096 deterministic batches per backend
  across 16 commands. They compare the drafts, model and return values
  after each command, then 32 cell values and the number of changes after
  each flush. Further tests check quiet drafts, two arguments naming the
  same row, snapshots, saturated arithmetic and an invalid index in the
  unchosen arm. Passing the counterexample test reproduces the stale badge.
- [Inspection](inspect_calls.py) generates `zig-out/concrete.zig` and
  `zig-out/generic.zig`, emits temporary debug LLVM IR and checks call
  targets in the generated functions reached by [the probe](probe.zig).
  It must detect a deliberately indirect control. The checks rely on this
  toolchain's symbol conventions.

## Source comparisons

Z-Kit project token-cache paths below include the exact Git pins.

- `repos/5c82cad75d9184267683c8e0/5ae4b5933d31688bcd449c904ceaabd84404e865/packages/svelte/src/compiler/phases/3-transform/client/visitors/AssignmentExpression.js:L109-L132`
  follows the assignment to its root and consults the binding in scope.
- `repos/436007957d131a7df9b4f5df/b71f285733cbf51ae8a8d8bb6f68cea034e053ba/src/Semantic.zig:L89-L108`
  shows ZLint resolving names through parent scopes. Here the
  [binding table](lower.zig#L123) is per function and cloned for branch
  generation. A renaming test exchanges the usual names of the root and
  plain pointer. General lexical scope handling would require more work.
