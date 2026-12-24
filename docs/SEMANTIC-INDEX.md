# Svelte source reference

## Token Cache

The unrestricted Svelte snapshot lives at `$SVELTE_ROOT`. For a local
Z-Kit cache, set it to the directory below `$CACHE_ROOT` (the local token
cache root) that contains the pinned checkout.

```sh
export SVELTE_ROOT="$CACHE_ROOT/repos/5c82cad75d9184267683c8e0/5ae4b5933d31688bcd449c904ceaabd84404e865"
```

An independent checkout of the same revision works too. For Lightpanda,
use the [clean-room skill](../.agents/skills/clean-room-research/SKILL.md)
with a separate reader. Keep that index in its own workspace.

## Semantic Index

**Status** Available

**Entrypoint** [research/svelte-index/README.md](../research/svelte-index/README.md)

Follow the [routes](../research/svelte-index/routes.md) to the relevant
notes, then inspect their cited ranges relative to `$SVELTE_ROOT`.

The [Svelte source index for Z-Kit Native](../research/svelte-index/README.md) links to
the [Svelte source at commit `5ae4b5933d31688bcd449c904ceaabd84404e865`](https://github.com/sveltejs/svelte/tree/5ae4b5933d31688bcd449c904ceaabd84404e865).
Use a local checkout or the matching snapshot in the Z-Kit token cache.

From the Z-Kit root, set `SVELTE_ROOT` to the source checkout and run:

```sh
python3 research/svelte-index/lookup.py --check
```

The check resolves indexed source ranges and runs the retrieval cases.
The December 20 check covered 287 ranges in 147 files and returned the
expected first note for all 28 retrieval cases after tuning the headings.
Those cases were used during tuning.

## Leptos reactive graph and stores

The [Leptos research index](../research/leptos-index/README.md) covers the graph, stores and store derive companion for the standalone Zig port study. Follow [upstream responsibilities](../research/leptos-index/topics.md), [Maps interactions](../research/leptos-index/themes.md) or the [file ledger](../research/leptos-index/coverage.md).

Resolve source ranges under the project token cache's `repos/a71be8edcfd66b91eb9624f4/5385e265e6affb527d3bffe77d8fe6f24803195d/` directory, or an independent checkout of the [same upstream revision](https://github.com/leptos-rs/leptos/tree/5385e265e6affb527d3bffe77d8fe6f24803195d). The study's open application checks are prospective. They do not change the ZUI v0.1 milestone.
