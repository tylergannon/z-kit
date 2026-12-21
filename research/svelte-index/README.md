# Svelte source index for Z-Kit Native

Start with the [architecture brief](../SVELTE-ARCHITECTURE.md) for one edit end to end, or [choose a question](routes.md) to go straight to source. Each note contains inclusive line ranges, an implementation detail worth preserving and a comparison to try. Proposed Zig experiments are distinct from observations about Svelte.

## Three useful paths

- **A helper edited a record and the view stayed wrong.** Follow [compiler lowering](compiler/lowering.md) → [proxy writes](reactivity/writes.md) → [dependency validation](reactivity/graph.md). Check whether the write was visible before debugging the scheduler.
- **A row moved while someone was typing.** Compare [keyed reconciliation](renderer/keyed.md) → [renderer operations](renderer/dispatch.md) → [upstream test renderer](renderer/conformance.md). Record which node moved and where the next input landed.
- **A developer saved a change.** Start at [hot replacement](components/hmr.md), then inspect [effect ownership](reactivity/effects.md). Separate function replacement from keeping an editor's contents.

## Read the evidence

The source is the full read-only [sveltejs/svelte checkout](https://github.com/sveltejs/svelte/tree/5ae4b5933d31688bcd449c904ceaabd84404e865) in the Z-Kit token cache. The package declares **5.61.1**. The commit pins the actual text. The earlier 5.62.0 renderer trace is separate evidence.

From the Z-Kit root, set `SVELTE_ROOT` to your checkout at the pinned commit and run the following. See the [project pointer](../../docs/SEMANTIC-INDEX.md) for the commit and check command.

```sh
python3 research/svelte-index/lookup.py 'which sibling moves in a keyed each block'
nl -ba "$SVELTE_ROOT/packages/svelte/src/internal/client/dom/blocks/each.js" | sed -n '679,744p'
```

A reference like `packages/svelte/src/internal/client/dom/blocks/each.js:L679-L744` starts at that snapshot root. For an uncatalogued variant, search nearby samples with `rg --files "$SVELTE_ROOT/packages/svelte/tests" | rg 'each.*(move|order)'`.

## Scope and upkeep

The 28 notes sample the compiler, runtime, components, host interfaces, web rendering and regression tests across 10,710 cached files. They prioritize Svelte 5 runes and native portability. Legacy migration, the playground, packaging tooling and benchmark infrastructure have no dedicated routes. Experimental renderer behavior may change. Source inspection here includes skipped cases marked as such. This build did not execute Svelte's suites.

Before adopting a deviation, record the upstream function, a fixture, the Zig or platform constraint and a comparison that could disprove the need to diverge. Check [Svelte's own counterexamples](reactivity/decisions.md) first.

On a pin change, review affected passages and fixtures before updating the pointer. Check the [retrieval cases](.semantic-index/evals.jsonl) with `python3 research/svelte-index/lookup.py --check`. Rerun the df-semantic-index benchmark and metrics helpers.
