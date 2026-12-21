# Svelte source reference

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
