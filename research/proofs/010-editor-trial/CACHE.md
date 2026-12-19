# Evidence used in the editor and write trials

Paths are relative to the indicated Mission Control cache. Ranges are inclusive.
These are source comparisons. The experiments make independent choices.

## Z-Kit project

- `repos/5c82cad75d9184267683c8e0/5ae4b5933d31688bcd449c904ceaabd84404e865/packages/svelte/src/internal/client/runtime.js:L959-L975`
  distinguishes the dependencies actually read during a run. Exercise
  branch replacement even when two branches display identical text.
- `repos/5c82cad75d9184267683c8e0/5ae4b5933d31688bcd449c904ceaabd84404e865/packages/svelte/src/internal/client/dom/blocks/each.js:L907-L925`
  checks duplicate keys. Test an error after staging a label replacement.
- `repos/ae6a1dc01259753035397975/032864f6af722ccade00705b47c2144cf7290239/src/lib.rs:L156-L164`
  describes Salsa backdating. Count reruns separately from visible changes.
- [Leptos and Svelte implementation passages](../../cache-review/inventory.tsv#L3)
  give the exact pins and line ranges behind [011](../011-observed-writes/README.md).
  Leptos was available in the later index. It informed 011.

## Global library `zig-0-17-examples`

- `repos/e8560d13cdcf044250bb10d4/e32dd4ed58c75daaa3ba697c1f3ab3fbcd572a87/src/schema.zig:L69-L76`
  walks field names alongside types. Reuse this pattern for structural
  comparison and typed field identities.
- `repos/e8560d13cdcf044250bb10d4/e32dd4ed58c75daaa3ba697c1f3ab3fbcd572a87/tests/adversarial.zig:L712-L731`
  injects allocation failures and checks preserved diagnostics. Sweep
  failure points, inspect old output and retry the affected publication.
- `repos/65ed390e4825008fbd087096/d5d94472e9300056916306df249a69f7cee06e41/zig/tests/robustness.zig:L63-L68`
  overwrites and frees the original input before inspecting owned data.
  Verify retained display text independently of application storage.
