> **Independent draft by Claude.** Preserved for comparison. Read [Codex’s corrections](../codex-on-claude.md) and the [joint synthesis](../../leptos-port.md) before adopting its claims. Source paths are portable. Use the [checked file ledger](../../leptos-index/coverage.md) for exact ranges.

# Coverage, route check, and exact gaps

## 1. What was done

* Every file under `reactive_graph/`, `reactive_stores/` and `reactive_stores_macro/` (manifests, sources, tests) appears in a source map with a leaf id and line references.
* Method: direct reading with read/grep/glob only; no delegation; no execution of anything. Semantically dense files were read in full; repetitive wrapper files were indexed by item outline with line numbers; some were read in ranges.
* Four walks: by source (`10-`, `11-`), by behaviour (`20-` § A), by data flow (§ B), by lifetime (§ C).
* Nothing in the cache was modified. Only Markdown under `the independent report folder` was written.

## 2. Reading depth — counts

| Area | Full | Partial | Outline only | Test names only |
|---|---|---|---|---|
| `reactive_graph` manifests/build/README | 4 | – | – | – |
| `reactive_graph/src` (57 files) | 46 | 7 (`arc_write`, `write`, `memo`, `action`, `multi_action`, `wrappers`, `send_wrapper_ext`) | 4 (`arc_read`, `read`, `trigger`, `async_derived`) | – |
| `reactive_graph/tests` (13 files) | 4 | 1 | – | 8 |
| `reactive_stores` manifests/README | 3 | – | – | – |
| `reactive_stores/src` (15 files) | 6 | 4 | 5 | – |
| `reactive_stores/tests` (12 files) | – | – | – | 12 |
| `reactive_stores_macro` (4 files) | 4 | – | – | – |

File counts were confirmed against a directory listing of the cache at the end of the review (108 files: 74 in `reactive_graph`, 30 in `reactive_stores`, 4 in `reactive_stores_macro`); every listed file has a leaf in the source maps.

## 3. Exact gaps

### 3.1 Source not read in full (behaviour inferred from outline, neighbours or naming)

| File | Unread portion | Why it matters | Risk if inference is wrong |
|---|---|---|---|
| `reactive_graph/src/wrappers.rs` | L126–354, L455–1712 except item signatures | `Signal`/`ArcSignal` method bodies, the long `From` list, `MaybeProp` bodies, `SignalReadGuard` | S9 API surface could miss a variant or a tracking nuance |
| `reactive_graph/src/actions/action.rs` | L1–97, L568–1088 | `Action` arena wrapper, docs | Low; wrapper mirrors `ArcAction` |
| `reactive_graph/src/actions/multi_action.rs` | L1–354, L701–end | `MultiAction` arena wrapper bodies, `Submission` tail | Low to medium |
| `reactive_graph/src/computed/memo.rs` | L1–95, L343–end | docs, conversions | Low |
| `reactive_graph/src/computed/async_derived/async_derived.rs` | all bodies | arena wrapper over `ArcAsyncDerived` | Low |
| `reactive_graph/src/signal/arc_read.rs`, `read.rs`, `trigger.rs` | all bodies | thin types | Low |
| `reactive_graph/src/signal/arc_write.rs`, `write.rs` | outside L110–149 / L140–194 | thin types | Low |
| `reactive_graph/src/send_wrapper_ext.rs` | L151–193 | tail of wrapper | Low; not ported |
| `reactive_stores/src/keyed.rs` | L1–137 (traits read by outline), L400–555, L752–855, L964–1081, and all test bodies | `KeyedSubfield` trait impls beyond `StoreField`, parts of `AtKeyed` | **Medium–high**: S11 is the subtlest subsystem; the port of S11 must begin with a full read of this file |
| `reactive_stores/src/iter.rs` | L1–59, L139–219, tests | `AtIndex` trait plumbing | Low |
| `reactive_stores/src/option.rs` | L1–63, L134–212, tests | `OptionSubfield` plumbing | Low to medium |
| `reactive_stores/src/arc_field.rs` | L200–end bodies | conversions and trait impls | Low |
| `reactive_stores/src/field.rs`, `deref.rs`, `slotmap.rs`, `serde.rs`, `signal_or_fn.rs` | all bodies | erased handle, deref field, optional features | Medium for `deref.rs` (RST-12 exists because of an ancestor-tracking bug there) |

### 3.2 Tests indexed by name and line only (bodies not read)

`reactive_graph/tests/`: `effect.rs`, `memo.rs`, `async_derived.rs`, `effect_immediate.rs`, `signal.rs`, `watch.rs`, `transition.rs`, `hash_eq_contract.rs`; `sandboxed_arena.rs` beyond L80.
`reactive_stores/tests/`: all twelve files.
In-file store tests in `lib.rs` were read; in-file tests in `keyed.rs`, `iter.rs`, `option.rs`, `arc_field.rs`, `field.rs`, `slotmap.rs` were not.

Consequence: where a dossier cites a test as pinning a behaviour, the citation rests on the test's *name* plus the implementation lines read, not on the assertions. Before any test is re-expressed in Zig its body must be read. The four `async_derived.rs` tests at L11, L25, L46, L60 and the five `hash_eq_contract.rs` tests are cited by line only; their names were not captured.

### 3.3 Statements made with reduced confidence

* **C9** ("triggers live as long as the store"): no trigger-removal code was seen in the portions read; unread parts of `keyed.rs` could prune per-key triggers.
* **S8** ("version" semantics): dossier explicitly asks the porter to confirm against RG-49 L265–309.
* **B1** distinction between the two `ReactiveNode` impls in RG-29 (blanket versus direct on the locked set, the latter taking the subscriber list): recorded as observed; which types use which was not traced exhaustively.
* **C8** pause semantics for `ImmediateEffect` versus task effects: inferred from RG-11 L511–544 and test names.
* Dependencies outside the three crates (`any_spawner`, `guardian`, `or_poisoned`, `send_wrapper`, `async-lock`) were not in scope and were not read; their behaviour is assumed from use sites.

### 3.4 Not verified at all

* Anything about Zig 0.17.1 specifically (see `40-…` § 0).
* Any claim of feasibility by experiment: none was run. No port exists.
* OpenStreetMap usage constraints (tile usage policy, geocoder terms) — outside the brief's evidence; a real app must check them.

## 4. Route check: coverage

Leaves never cited by any route in `20-routes.md`:

| Leaf | Reason | Action |
|---|---|---|
| RG-01, RG-02, RS-01, RS-02, RM-01…RM-03 | manifests | Covered in `40-…` § 6 (features) |
| RG-47 diagnostics | warning-suppression only | Mentioned in S9 header; no route needed |
| RG-53, RG-55, RG-56 | conversion conveniences | Reached via A9/S9 collectively |
| RG-54, RG-57, RG-58, RS-16, RS-17 | excluded or deferred | `40-…` § 6 |
| RG-60 hydration | excluded | `40-…` § 6 |
| RS-12 `len`, RS-18 `signal_or_fn` | small | RS-12 in slice 4; RS-18 only via S9 |
| RGT-08 hash/eq contract, RGT-13 sandboxed | not on a route | RGT-08 belongs to S1 identity (risk S1-1); RGT-13 to D5 |

Every other leaf is on at least one route; the cross-route table at the end of `20-routes.md` shows each subsystem reached by two or more independent walks, with stated exceptions.

## 5. Route check: usefulness

Self-assessment by trying each route as a porter would:

| Route | Enough to implement from? | Weak point |
|---|---|---|
| A1 + B1 + B2 | Yes for signals/memos | Effect task loop needs RG-41 read alongside |
| A3 + C3–C5 | Yes | Deferred cleanup is terse; read RG-11 L289–334 directly |
| A4 + B5 + C7 | Orientation only | `spawn_derived!` (RG-36 L264–458) must be read in full when porting; the route does not replace it |
| A5 | Orientation only | Depends on gaps in § 3.1 |
| A6 + B6 + B7 | Yes | — |
| A7 + B8 | Partly | Gap in `keyed.rs`; the test-name checklist compensates for *what*, not *how* |
| A8 + B9 | Yes for derive side | `patch.rs` keyed-vector algorithm (RS-13 L390–489) deserves its own leaf-level notes at port time |
| A9 | Orientation only | Gaps in `wrappers.rs` |
| C6 | Yes | — |
| C10 | Partly | Thread behaviour is deferred to slice 10 by design |

The index is strongest for S1, S2, S4, S5, S6, S10, S12, S14 and weakest for S8, S9, S11, S13 — matching the reading depth. Slices are ordered so that the weakly indexed subsystems (S11 at slice 5; S8, S9, S13 at slices 8–9) are reached only after a fuller read can be scheduled.

## 6. Brief compliance checklist

- [x] Every file in the three crates mapped, with repo, revision and line ranges
- [x] Semantic index built from scratch; four walks; entry point, routes, evidence leaves, checklists
- [x] Reviewed sources distinguished from future acceptance work
- [x] Routes checked for coverage and usefulness (§ 4, § 5)
- [x] Every subsystem has a Maps feature, prose walkthrough, what must be seen, failure signature, library-use inspection, 1–3 hard Zig risks, screen-insufficiency flags
- [x] Upstream divisions/names preserved; deviations D1–D11 justified; library standalone
- [x] Slice order from first visible feature; human decision per slice; second application reserved
- [x] Markdown only; no code, tests, automation, infrastructure or cache changes; no claim of a running port
- [ ] Full-depth read of every file — **not achieved**; see § 3
