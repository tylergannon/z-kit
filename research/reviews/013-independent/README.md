# What makes one helper turn into many?

This is research about [proof 013](../../proofs/013-mixed-calls/README.md). All implementation choices remain open.

## One edit from end to end

```text
Author       complete(&board.tasks[i])             complete(draft)
                       │                                  │
Rewriter     complete(board.row(i))                complete(draft)
                       └───────────┬──────────────────────┘
                       one generic helper in Zig
                         mark(&task.flags)
                                   │
Zig compiler        direct call    │    direct call
                      ┌────────────┴─────────────┐
Runtime        Ref(Flags, flags).set        *Flags assignment
                if value changed                 done
                       │
              queue subscribed views
                       │
              flush, record new reads
              publish changed values
```

This sketch abbreviates [the source](../../proofs/013-mixed-calls/mixed.ui.zig#L5-L26).
In the generated helper, [Access.field and Access.write](../../proofs/013-mixed-calls/access.zig)
choose the instructions at compile time. The actual write targets the `done` child of `flags`.
A [read](../../proofs/011-observed-writes/runtime.zig#L219-L227) during evaluation records which
row and field the view used. The runtime [rebuilds those subscriptions](../../proofs/011-observed-writes/runtime.zig#L150-L169)
on each run. View callbacks run through function pointers. The direct-call claim applies to editing helpers.

## What the reviewers saw

| Independent review | Strongest choices in order | Biggest concerns in order |
| --- | --- | --- |
| [Claude Fable 5.2](fable.md) | Same source as a plain Zig control, compile-time binding analysis, rejecting unknown alias forms | Host ownership, hard-coded model names, field-specific types and limited compiler checks |
| [Gemini Neon](neon.md) | Statically specialized helpers, precise nested notifications, differential tests | Raw storage access, evaluation and teardown, rewriting and loss of read-only types |
| [Astra 6.3](astra.md) | Ordinary helper syntax, precise nested notifications, plain Zig comparison | Unchecked draft ownership, reference lifetime, separating reads from writes and publication |

All three put **ownership** first. The [host counterexample](../../proofs/013-mixed-calls/tests.zig#L219-L237)
passes a live row as a draft. The data changes and the badge stays stale.
Passing a self-contained value protects the [specific draft case](../../proofs/013-mixed-calls/tests.zig#L239-L266).
A struct containing a mutable slice still shares its backing memory. A stronger boundary would keep
storage behind an opaque owner and expose only checked operations.

The reviewers differ on **what to replace**. Fable would remove the concrete emitter and
test a field ID carried as data. Neon values static paths and would weigh the costs first.
Astra would keep both emitters for comparison. That last distinction matters. I tried
Astra’s `choosePair` with two live rows. The concrete emitter accepted both choices.
The generic emitter reported `SecondMixedAlias` on the second choice even though both
rows have the same type. [It treats an inferred type as a mismatch](../../proofs/013-mixed-calls/lower.zig#L186-L193).

## My independent stress test

Each stage picks one of two destinations using one independent input bit and passes
its choice to the next stage. The final helper toggles each selected flag in order.
There is one choice per function and a single final helper in the input.
Only one branch per stage executes at runtime. The test compiles these programs and
counts code. It does not execute the generated cases.

| Eight choices between | Debug LLVM definitions of the final helper | Optimized code bytes across the object |
| --- | ---: | ---: |
| Two rows, same field | 1 | 5,431 |
| Two rows, `flags` vs `backup` | 256 | 343,580 |
| A live row and a draft, same field | 256 | 142,718 |

The generic emitter writes one final declaration in every case. The explicit emitter
hits `TooManySpecializations` in the last two cases. Its limit applies to the jobs
it generates. Zig can independently specialize a generic declaration for each reachable
combination of types. The one-split-per-function rule does not bound growth across functions.

I would run two separate comparisons. First move the field ID into the reference value
and keep the field type static. Leptos uses a path value as a trigger key (Fable reference 7).
Then test a single editable reference type for both live and local targets, measuring the cost
of checking whether to notify on each write. A direct helper call can still contain a branch.
Moving field IDs alone leaves the draft case open. Neither change establishes ownership.

### Reproduce

Run `python3 growth.py --sizes` here. Omit `--sizes` to skip GNU size.
[All 18 results](results.txt) came from Zig 0.17.1, Linux x86-64, LLVM and GNU size 2.47.
The size column sums ELF `.text*` sections in the stripped generic probe object built
with `-O fast`. It includes supporting code. This is an adversarial example with every
combination reachable. Application frequency, final linked size and latency remain unknown.

For the original proof, run `zig build test` and `python3 inspect_calls.py` in
[013](../../proofs/013-mixed-calls). Both passed independently, including the
deliberately indirect call used to check the inspector. The repository root test is separate.

## Review method

All reviewers received the same prompt below. The local checkout path is abbreviated here.
The initial Astra session stopped before
reviewing. A fresh Astra 6.3 session ran alongside the other two. The local Neon alias
resolved to `gemini-4-neon-low`. Each report contains ten pinned examples. I retained the first
ten of Fable’s eleven, made links portable, and clarified a few claims about proxy eligibility,
mutation checks, shared ancestor keys and retry behavior. The rankings are the reviewers’ own.
Generated links under `zig-out` require building 013 locally. The project cache and the global
`zig-0-17-examples` library contain the cited paths.

```text
Independently review the entire current Z-Kit native reactive UI experiment in research/proofs/013-mixed-calls, including the implementation it uses from 011, tests, generated output, and earlier work as relevant. Use docs/architecture/preliminary for intent. Explore the token cache deeply, choosing your own comparisons. Read actual implementation files. The project cache pointer is <checkout>/.agents/token-cache.local.json. Global libraries are listed by mctl cache list --json.

Rank the three most effective design choices and the three most significant departures from sound practice. For each give concrete local evidence, reasoning, and a test that could change your conclusion. Explain what you would keep or replace and why. Choose up to ten mitigating examples from the cache. Give exact cache-relative paths with full pins and inclusive line ranges, mapping each to a finding. Distinguish observations from predictions. Return the review as text. Work read-only, without consulting other reviews, contacting others, editing files, or fetching external material.
```
