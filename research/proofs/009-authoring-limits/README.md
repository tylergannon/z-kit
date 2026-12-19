# Q009 · Does Relay pass the authoring test?

**Counterexample.** A developer should be able to add a badge to an existing
editor without editing the model, its writers, or a dependency list. That is
the [proposal's central test](../../../docs/architecture/preliminary/zig-ui.md#the-authoring-test).
[Relay](../008-relay/README.md) demonstrates correct updates for a model and
18 bindings wired together by hand. Its tests cannot establish this claim.

**The most consequential result** was the smallest change. Adding an unused
boolean to the domain type broke the build. After a manual fix, adding a
binding for it compiled, but the application registered zero new readers.
The binding worked when mounted by hand. This is evidence against treating
Relay as a demonstration of automatic authoring. The missing compiler work
might be tractable.

This is isolated, disposable research. None of the design choices below
constitutes a product decision.

## Reproduce

On Linux x86_64 with Zig 0.17.1 and Python 3, from the repository root run

```sh
cd research/proofs/009-authoring-limits
zig build test --summary all
zig build
```

The first command runs the Zig probes and [domain changes](evolve.py) in
temporary copies. The second writes the generated modules into `zig-out/`.
Keep the sibling proofs present. No display, C libraries for rendering or
network access are needed. **A passing counterexample test means it reproduced
the problem.** Revisit the recorded finding if a future fix reverses it.

## What broke in existing code

| Experiment | Observation | Scope |
| --- | --- | --- |
| [Move a binding into a struct](case.zui) | Two identical reads compiled to different flags. The nested badge remained open after the record was marked done. | 001 visits only top-level functions. A nested body is outside its intended subset but accepted silently. |
| [Grow the task model](evolve.py) | Six additions compiled with the original Zig writers. All six broke Relay before a view even read the new field. | A schema-specific sampler, scalar comparison and the helper type gate each impose different restrictions. |
| [Reuse a formatting buffer](text.zig) | The app recomputed “points: 4”. A copying widget still showed “points: 3”. Checking the borrowed sink alone reported 4. | 004 assumes stable prior text. Relay uses immutable strings, so its own display avoids this failure. |
| [Dispatch a captured event to another board](tests.zig#L141) | The original board rejected a retired callback. Another board accepted it and changed an unrelated task. | The owner check is missing at this boundary. Relay runs a single local queue. It does not misroute clicks on its own. |

## What breaks when extending the concept

| Proposed shortcut | Evidence against it |
| --- | --- |
| Give every mutable argument an independent copy. | [One transfer](identity.zig) matched all 65,536 distinct task pairs. When both paths named one task, neither commit order worked in 254 of 256 cases. |
| Track only fields visible in the source. | [An ordinary helper](policy.zig) changed its answer at five points. A compiled binding that tracked only the caller's fields stayed stale. |
| Track every existing row and stop at the current length. | [An append](tests.zig#L14) introduced the first match. No recorded row changed. Observing the first absent position fixed it. |
| Reuse a live task handle as a submission ID. | [Two requests](editor.zig) had identical handles and equal title bytes. Under a latest-submission rule the same rejection required opposite decisions. |
| Restore selection from saved values alone. | [Undo and duplicate](identity.zig#L62) produced identical data and fresh generations. The desired selection differed. A generation protects an incarnation, while logical identity must survive restoration if the application requires it. |

[Detailed controls, compiler paths and limits](evidence.md)

## Decision

I would keep **one resolved edit target per helper** for the next trial.
Reject state-bearing code outside the compiler's covered syntax. Keep opaque
value helpers possible with conservative observation. Treat persistent item
identity, store ownership and individual operations as separate questions.

The next test should let a second author add a conditional badge to a
filtered editor with a mutable title, an optional owner, and saving or
rejected states. Freeze the domain and writers first. Allow one component
edit. Require a copying host to stay correct through a same-length rename,
filter change, undo, and out-of-order completion. Count every manual
registration, sampler edit and extra ownership annotation. A handwritten
adapter for that badge would fail the authoring test even if all pixels match.

**Sign-off by Codex.** 19 Zig tests passed, the six expected Relay
compilation failures reproduced, and both the sampler and mounting controls
ran. Sol investigated nested bindings and drafted a guard. Opus supplied
the output lifetime experiment. Claude Fable proposed the transfer and undo
cases. Gemini Neon challenged the editable-list assumptions. Codex built
the scan compiler, strengthened the nested example with a plain Zig control,
integrated the experiments and ran the checks. No timing or cross-platform
claim. [Research ledger](../../README.md)
