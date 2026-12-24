> **Independent draft by Claude.** Preserved for comparison. Read [Codex’s corrections](../codex-on-claude.md) and the [joint synthesis](../../leptos-port.md) before adopting its claims. Source paths are portable. Use the [checked file ledger](../../leptos-index/coverage.md) for exact ranges.

# Leptos reactive graph + stores → Zig 0.17.1: independent map and port plan

**Reviewer:** independent Claude reviewer (worked alone; no other reviewer's output was read).
**Evidence:** read-only cache of `leptos-rs/leptos`, repo id `a71be8edcfd66b91eb9624f4`, revision `5385e265e6affb527d3bffe77d8fe6f24803195d`.
**Source root:** `repos/a71be8edcfd66b91eb9624f4/5385e265e6affb527d3bffe77d8fe6f24803195d`
**Crates in scope:** `reactive_graph` 0.3.0-rc2, `reactive_stores` 0.5.0-rc2, `reactive_stores_macro` 0.5.0-rc2.

**Status of this report:** research and planning only. Nothing was compiled, executed or ported. No Zig exists. Every statement about Rust behaviour is a reading of the cited lines; every statement about Zig is a proposal. Reading depth per file is recorded honestly in [60-coverage-and-gaps.md](60-coverage-and-gaps.md).

## How to use this index

Line references are written `crate/path:L<start>–<end>` relative to the source root. Every source file has a **leaf id** (`RG-nn`, `RS-nn`, `RM-nn`, tests `RGT-nn` / `RST-nn`) defined in the source maps; routes and dossiers cite leaf ids.

| If you want to… | Start at |
|---|---|
| Find what a file is responsible for and where its key lines are | [10-source-map-reactive_graph.md](10-source-map-reactive_graph.md), [11-source-map-reactive_stores.md](11-source-map-reactive_stores.md) |
| Follow what a user of the library does (create, read, write, react, dispose) | [20-routes.md](20-routes.md) § A (behaviour routes) |
| Follow a change through the graph | [20-routes.md](20-routes.md) § B (data-flow routes) |
| Understand who owns what and when it dies | [20-routes.md](20-routes.md) § C (lifetime routes) |
| Plan or review the port of one subsystem, with its Maps feature and walkthrough | [30-subsystems-graph.md](30-subsystems-graph.md) (S1–S9), [31-subsystems-stores.md](31-subsystems-stores.md) (S10–S14) |
| See module layout, API shape and justified Zig deviations | [40-zig-port-proposal.md](40-zig-port-proposal.md) |
| Decide what to build next and what a human must accept | [50-slices.md](50-slices.md) |
| Check what was and was not read, and whether the routes hold up | [60-coverage-and-gaps.md](60-coverage-and-gaps.md) |

## Subsystem list (stable ids)

| Id | Subsystem | Main leaves |
|---|---|---|
| S1 | Graph core: node states, source/subscriber sets, observer | RG-05…RG-09 |
| S2 | Owner tree, cleanup, context | RG-11, RG-14 |
| S3 | Arena, storage, stored values | RG-12, RG-13, RG-15…RG-17 |
| S4 | Traits, signals, triggers, guards | RG-10, RG-18…RG-29 |
| S5 | Memo, selector, slices | RG-30…RG-34 |
| S6 | Effects: `Effect`/`watch`, `RenderEffect`, `ImmediateEffect`/`batch`, channel | RG-40…RG-46 |
| S7 | Async derived, scoped futures, suspense, transition | RG-35…RG-39, RG-04, RG-47 |
| S8 | Actions and multi-actions | RG-48…RG-50 |
| S9 | Wrappers, callbacks, value conversion, ancillary | RG-51…RG-60 |
| S10 | Store core: `ArcStore`/`Store`, paths, triggers, `StoreField`, `Subfield` | RS-04…RS-07 |
| S11 | Collection and shape fields: keyed, indexed, option, deref, enum variants, len | RS-08…RS-12, RS-16 |
| S12 | Patch | RS-13 |
| S13 | Type-erased fields: `Field`, `ArcField` | RS-14, RS-15 |
| S14 | Derive-generated behaviour (`Store`, `Patch`) | RM-04 |

## Three findings that shape everything else

1. **The library's correctness leans on Rust `Drop` in at least nine places** (write-guard notify, observer restore, owner restore, owner teardown, keyed write-guard key refresh, task handles, channel wake-on-drop, arena restore, effect cancellation). Zig has no destructors. This is the single largest porting risk and it is *invisible on screen when it goes wrong slowly* (leaks, stale observers). See [40-zig-port-proposal.md](40-zig-port-proposal.md) § 3.
2. **Effects are asynchronous tasks, not callbacks.** `Effect` and `RenderEffect` re-run inside a spawned task woken through `channel.rs`; coalescing of many writes into one run is a property of that task loop. A desktop app's frame loop must drive an executor seam. Building "effects as direct callbacks" would pass most screen checks and be wrong. See S6.
3. **Store reactivity is a path-keyed trigger table, not nested signals.** Notification direction is asymmetric (readers track ancestors' `this`; writers notify ancestors' `children`), and keyed fields use stable slot segments rather than indices. Any port that stores a signal per field would look right in simple demos and fail the keyed/patch tests. See S10–S12.

## Reviewed sources versus future acceptance work

* **Reviewed sources** are the Rust files in the cache. They are evidence of intended behaviour. The upstream test names listed in the source maps are evidence of *which behaviours upstream considers contractual*.
* **Future acceptance work** is everything in `30-`, `31-` and `50-`: the Maps features, walkthroughs and human decisions. None of it exists. Upstream tests are *candidates* to be re-expressed later as Zig tests; this report does not write them.
