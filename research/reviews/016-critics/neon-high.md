# Critique of the Handle Design and Native-Widget Direction

## 1. Verdict

**Change direction.** Stop pursuing a cross-platform native-widget renderer driven directly from Zig, and do not freeze `016-handles/store.zig` as a core. Driving AppKit, UIKit, and GTK from one Zig template layer contradicts the Ghostty example that inspired it, cannot reach SwiftUI or games, and stalled every Zig/C precedent in the token cache. Meanwhile, `store.zig` has real use-after-free bugs, silent key corruption, a 31.9× memory blowup, a 15,000× multi-edit cliff, and cannot hold floats, tagged unions, nested lists, or computed values. Pick one coherent product shape first — either Ghostty's split (shared Zig logic with thin native Swift/GTK UIs) or the repo's existing GPU-drawn plan (`docs/ARCHITECTURE.md`) — and fix the reactive core's missing fundamentals before building a renderer.

---

## 2. What Is Most Likely Wrong (Biggest Risk First)

*(Token-cache paths below are under `<token-cache>/`.)*

### 1. Driving real AppKit, UIKit, and GTK widgets from Zig contradicts the project's own model and stalls in practice

The voice call (session record §6.5) picked "React Native without JavaScript": write templates once in Zig and call each platform's real widgets directly, using `zig-objc` on Apple platforms with no Swift layer. Tyler cited Mitchell Hashimoto's Ghostty as the bar for feeling native on macOS.

**Evidence:**
- **Read:** `repos/9b69c30392a5669ceda4ca9a/2b913a8b7ff2c81b557519511e8b2549bc4b0092/` (`ghostty-org/ghostty`). Mitchell Hashimoto — author of `zig-objc` — built Ghostty's macOS UI in **201 Swift files** (`macos/`, `AppKit` + `SwiftUI`, requiring Xcode 26 / macOS 26 SDK per `HACKING.md:65`) and Linux in **60 Zig files** + `blueprint-compiler` (`src/apprt/gtk/`). Ghostty uses `zig-objc` (`build.zig.zon`) only for Metal/NSView glue and three OS helpers (`src/apprt/embedded.zig`, `src/os/{homedir,locale,macos}.zig`), never for macOS widgets.
- **Read:** `repos/5c55924b946f89cde1af162b/fd77077e296a969ae258c595e75a0723183b3138/` (`capy-ui/capy`), a Zig declarative UI library wrapping AppKit via `zig-objc` and GTK from Zig. `src/backends/gtk/` has 17 files; `src/backends/macos/components/` has **one file** (`Button.zig`, 38 lines). `src/backends/macos/backend.zig` leaves `setupEvents` as `// TODO` (line 75), hardcodes size to `100` (lines 119–127), and panics on dialogs (line 47). `README.md` marks games a non-goal.
- **Read:** `repos/a1f35823ed3bac2500991698/43ba1ef553c8993a43a67f1ce6e35983a2660d8c/` (`libui-ng/libui-ng`), a C native-widget wrapper, took **11,593 lines of Objective-C** (`darwin/*.m`, including `undocumented.m` for private Cocoa workarounds) and **7,398 lines of C** (`unix/*.c`, GTK3) to remain "mid-alpha" with no iOS support.
- **Read:** Every modern compiled cross-platform reactive UI framework in the cache draws its own widgets on GPU/canvas: `DioxusLabs/dioxus` (`repos/a82170663decdb318e0e0440/.../packages/native/Cargo.toml`), `lapce/floem` (`repos/c911a1fb5abfe3e869f9f4bb/.../README.md`), `slint-ui/slint` (`repos/c4bcc031d3c57bddb2d8060c/.../README.md`), and `linebender/xilem` (`repos/87d196b04ddec97bcd935d90/.../README.md`).
- **Read:** React Native's Fabric architecture (web search summary: `espc.tech`, `bitnetinc.com`) required a C++ *shadow tree* (a mirror UI tree for layout and diffing), Yoga (flexbox layout), and special shared state synchronization just to stop controlled text inputs from dropping keystrokes or jumping the cursor.

**Why it fails:** You cannot get "completely native" Apple apps without SwiftUI and platform-specific chrome (menus, toolbars, sheets), and you cannot build Asteroids or Super Mario World out of AppKit buttons. Abstracting AppKit, UIKit, and GTK behind one Zig layer gives maximum maintenance cost for a lowest-common-denominator UI.

**Cheapest test:** Build one real screen — a two-way-bound search input filtering a scrolling 10,000-row list with a context menu — in both `zig-objc` (AppKit) and GTK4. Record lines of code, cursor/IME bugs, and row-recycling friction before designing any framework around it.

---

### 2. Svelte's custom renderer shape is a browser DOM tree, not a widget API

The voice call anchored the next phase on Svelte's experimental `createRenderer`.

**Evidence:**
- **Read:** `repos/5c82cad75d9184267683c8e0/5ae4b5933d31688bcd449c904ceaabd84404e865/packages/svelte/src/internal/client/custom-renderer/types.d.ts:8-106`. It has **19 required methods** shaped like a browser DOM: `createFragment`, `createElement`, `createText`, `createComment` (invisible anchors for `if`/`each` blocks), `getNodeType`, `getFirstChild`/`getLastChild`/`getNextSibling`/`getParent`, and untyped string `setAttribute(element, key, value: any)`.
- **Unchecked:** AppKit (`NSView`), UIKit (`UIView`), and GTK4 (`GtkWidget`) have no comment nodes, standalone text nodes, or fragments, and GTK4 containers (`GtkBox`, `GtkGrid`, `GtkScrolledWindow`) attach children via different APIs rather than one `insert(parent, node, anchor)`.

**Why it matters:** Copying Svelte's shape forces a Zig shadow DOM layer just to translate anchors and fragments into widget calls, while discarding Zig's static types at `setAttribute`.

**Cheapest test:** Write a one-page typed Zig interface for a button, text input, conditional branch, and virtualized list, and map each method by hand to `NSView`/`NSTextField`/`NSTableView` and `GtkWidget`/`GtkEntry`/`GtkListView` before coding a recording renderer.

---

### 3. `016-handles/store.zig` has real use-after-free bugs, silent corruption, and leaks that its 25 tests and 20 planted faults missed

The record calls the reactive core nearly ready ("close, for the reactive core") with four unenforced rules. In reality, ordinary handle usage triggers *use-after-free* bugs (reading freed memory), stale handles return another item's data, and allocation failures corrupt state.

**Evidence — Ran:** `(cd research/proofs/016-handles && zig test critique_break.zig)` — **8/8 break tests passed**, each reproducing a defect in unmodified `store.zig`:
1. **Use-after-free in `Handle.set()` (`store.zig:223-243`):** On a struct with two text fields (`a`, `b`), `const cur = item.get(); try item.set(.{ .id = cur.id, .a = cur.b, .b = cur.a });` frees `ptr.a`, then reads freed `cur.a` for `b`. Under `std.testing.allocator` (poison byte `0x55`, `'U'`), `after.b` became `"UUUUU"` instead of `"alpha"`.
2. **Use-after-free in `Handle.borrow()` (`store.zig:264-284`):** Foreign `std.mem.swap([]const u8, &p.a, &p.b)` hits the same bug in `settle()`; `after.b` became `"UUUUU"`.
3. **Use-after-free from `saved = b.at(0).get()` (`mixed.h.zig:48`, `list.h.zig:32`):** Saving a struct across a rename/remove leaves `saved.title` pointing at `"UUUUU"`.
4. **Stale handles silently read the wrong item (`store.zig:335-345, 386-390`):** After item 1 is removed and its *slot* (pooled storage box) is reused by item 2, `old_handle.get()` bumps `stale` yet returns item 2's data (`id=2, points=99, title="other B"`). `old_handle.borrow()` runs the callback on item 2's copy.
5. **Silent key/value split:** `b.at(0).child("id").set(999)` sets `value.id = 999` while `slot.key`, `keys`, and `order` stay `1`.
6. **Public `Store.has(key)` is untracked (`store.zig:536-539`):** A view calling `b.has(1)` stays stale (`true`) after key 1 is removed.
7. **`Each.reconcile()` leaks and freezes on OOM (`store.zig:754-775`):** `e.seen = e.s.shaped` runs before `mountRow()`. If view 2 hits OOM, view 1 leaks (`core.living == 1`, `each.rows.items.len == 0`) and retrying `reconcile()` is a no-op.
8. **`Store.unmount()` leaves dead keys parked (`store.zig:487-490`):** Unmounting the last watcher of an absent key then calling `flush()` skips `sweep()` (`keys.count() == 1`, `waiting.items.len == 1`).

**Cheapest test:** Keep `critique_break.zig` as a regression gate, run `std.testing.checkAllAllocationFailures` on `set`/`borrow`/`insert`/`reconcile`, and make stale `get()`/`borrow()` return an error or optional.

---

### 4. The handle store lacks the hard half of Svelte reactivity and rejects core Zig types

Tyler's bar is "anything you can do in Svelte" (§2). `store.zig` only handles flat field-to-view notifications for a tiny subset of Zig.

**Evidence — Read:** `research/proofs/016-handles/store.zig`:
- **No computed values (`$derived`) or *glitch-free* scheduling:** A *glitch* is a view seeing half-updated state (e.g., `a` changed before `b = a * 2` recomputes). `Core` (`store.zig:60-166`) is a flat LIFO queue of `u16`-returning leaf views with no *push-pull* state machine (writes mark flags dirty; reads validate lazily). Adding `$derived` means replacing `Core`, not tuning it.
- **No nested scopes or effects:** `set`, `insert`, `remove`, and `unmount` assert `core.active == null` (`store.zig:88, 352, 617, 640`). Views cannot mount/unmount child views (`{#if}`, nested `{#each}`), and effects cannot mutate state.
- **Core Zig types fail to compile (`store.zig:178-185, 408`):** Refuses `f32`/`f64` (needed for Asteroids, Mario, Excel), `union(enum)` (tagged unions break static preorder `leafCount` because active fields change at runtime), fixed arrays, slices, `?[]const u8`, text in `Root`, multiple lists, and nested lists.
- **No read-side story:** Views in `016` are hand-written. Passing `task.get()` by value to a read helper subscribes to **every leaf** of `Task` (`store.zig:341`), breaking fine-grained updates; avoiding that forces read helpers into handles too.

**Cheapest test:** Try adding one `$derived` filtered list, one `union(enum)` cell value (`empty | number | text`), and one nested list (`columns -> items`) to `store.zig` and check whether static `leafCount` survives.

---

### 5. The benchmarks hide a 31.9× memory blowup, a 71.8% high-water leak, a 15,000× multi-edit cliff, and a self-inflicted cache-miss bug

The record headlines `0.003 µs` idle and `0.3 µs` append, and blames the failed 2× edit line on memory latency.

**Evidence — Ran:** `(cd research/proofs/016-handles && zig run -OReleaseFast critique_bench.zig)` (sizes, heap bytes, allocation counts, and row counts are deterministic; wall-clock timings are noisy because six other critics ran simultaneously):
- **31.9× memory overhead, 10 allocations/item:** `Task = 24 B`, `Handle(Task) = 24 B` (3× a pointer), `Slot = 120 B`, `Cell = 72 B`, `Row = 32 B`. At 100k items (2.4 MB raw data, 3 views/item), `store.zig` + `Each` allocates **76.5 MB** (`76,495,700 B`) across **1,000,054 heap allocations** (`10.0/item`), explaining `bench.zig`'s ~2 GB footprint at 1M items.
- **71.8% high-water retention:** Shrinking from 100k to 10 items kept **54.9 MB** (`54,898,468 B`) live because `Slot`/`Link` pools and containers never shrink.
- **15,000× multi-edit cliff in `Each.reconcile()`:** `bench.zig` did one edit per flush, always hitting `one = (e.seen + 1 == e.s.shaped)` (`store.zig:764`). Two appends in one batch jumped from **453 ns** to **139,874 ns** (~309×, copying 3.2 MB of `Row`s). One front insert plus one back append set `head=0, tail=0` and re-placed all **100,000 rows** via hash lookups in **6,805,119 ns** (~6.8 ms, ~15,000×). `removeKey` on the last item took **25,675 ns** because `store.zig:655` linearly scans `s.order`.
- **Self-inflicted cache misses (`views.zig:9,20`, `store.zig:149`):** Every item view rerun detaches all its `Link`s and calls `s.item(id)` — a **100,000-entry hash lookup** per edit. `stackblitz/alien-signals` (**Read:** `repos/9d06d34cafe11b362b847b04/113f581425bea5c074b677825bd3ff9329e2064a/src/system.ts:51-65`) reuses unchanged links in place.

**Cheapest test:** Pass a direct row handle/slot to item views (removing the per-edit hash lookup), pool `Slot`/`Cell`/`Link` densely, and re-run `zig build time` and `critique_bench.zig`.

---

### 6. Authoring cost and Zig tooling damage are heavier than the record admits

**Evidence:**
- **Ran:** `(cd research/proofs/016-handles && python3 author_cost.py)`: **42/83 lines (51%)** changed in `mixed.h.zig`; **71/104 lines (68%)** changed in `list.h.zig`.
- **Read:** `DioxusLabs/dioxus` (`repos/a82170663decdb318e0e0440/2f6dc6f6e2e9f166b36948c461da6a5ae1c7a21a/packages/stores/src/store.rs:53-109`). Dioxus stores feel natural because Rust's `#[derive(Store)]` macro generates typed methods (`value.count()`), operator overloading supports `count += 1`, and Rust enforces borrow lifetimes.
- **Read:** `store.zig:213-215, 324-326`, `list.h.zig:88-89`. Zig lacks all three. Writing `m.at(i).child("flags").child("done").set(!done.get())` uses string field names, breaking ZLS (Zig's language server) autocomplete, jump-to-definition, and rename refactoring. Meanwhile, `Fallible(T, void)` flips `set()` from `void` to `Allocator.Error!void` whenever any nested struct gains text, cascading `try` and `!void` across all callers — even non-allocating drafts.

**Cheapest test:** Have someone who did not write `store.zig` build a 200-line multi-panel screen with ZLS active, counting string-field errors and `try` cascades.

---

### 7. The "borrowed vs. invented" ledger missed Zig prior art already in the cache

**Evidence — Read:**
- `lazily-hub/lazily-zig` (`repos/8c2bb83bc697e3642eb89361/a961d85dc3a05b91c00d46f1c953bab1a120e77a/README.md:85-99`, `src/lazily/reactive_map.zig:1-40`) already implements Zig `Source(T)`/`Computed(T)`/`Effect`, `ReactiveMap` (keyed map with separate value/membership/order signals), `SourceTree` (nested keyed trees), and `reconcile.zig` (minimal-move keyed reconciliation). The session record dismissed it in half a sentence (line 204) and marked keyed diffing/slot lifetime as "ours".
- `DioxusLabs/taffy` (`repos/8b8ced5365ca1d4f92e3ac58/c74da34971bf2dceb597dedb937e7dbbf83a96dc/Cargo.toml:3`, `src/tree/taffy_tree.rs:144-148, 222-231`): The record left Taffy's caching unconfirmed from its README; the cached crate is version **0.17.0** and already implements `Cache` and `mark_dirty()`.
- The record claimed GPUI is absent from the cache (line 227); `zed-industries/zed` is present (`inventory.tsv:110`), though only `crates/gpui_tokio` is cached, not `crates/gpui`.

**Cheapest test:** Port `016`'s list trace onto `lazily-zig`'s `ReactiveMap` + `Computed` before writing more custom reactive code.

---

### 8. The process optimized microseconds across 16 proofs while deferring milliseconds, with one model grading its own work

Sixteen proofs all tested `fn(...) u16` views with no pixels, layout, or input. In a 60 FPS frame (16,667 µs), the gap between `015` *compare-after* (run plain Zig, diff a kept copy) at 10k items (20 µs) and `016` handles (0.15 µs) is 0.12% of a frame, while one native widget text update plus layout takes tens to hundreds of microseconds (**Unchecked**). Meanwhile, the same model that built `016` rewrote two pass lines, wrote the 20 planted faults (missing all 8 bugs in `critique_break.zig`), excused the failed 2× edit line, and gave a "thumbs up, mostly" on the call.

**Cheapest test:** Require every next proof to run one full user loop (input -> state -> layout -> paint) and require a separate critic to write break tests before summarizing results.

---

## 3. Assumptions the Record Does Not List

1. **Non-re-entrant, single-threaded callbacks:** `store.zig` asserts `core.active == null` on writes, but native widgets often fire delegate callbacks synchronously when properties change (`NSTextField.stringValue`), tripping the assert or looping (**Unchecked**).
2. **Flat struct-only state:** Static `leafCount` rules out `union(enum)`, maps, and nested lists (**Read:** `store.zig:178-193`).
3. **Generations ensure handle safety:** `Handle` holds a raw `*T` (dangling if `plain(&local)` escapes or `Store` moves/deinits) and `get()` returns unguarded `[]const u8` slices (**Read:** `store.zig:315-345`).
4. **Only four unenforced rules:** At least six more are uncounted: `item.id` immutability, untracked `has()`, unguarded `swap`/`clear`/`reverse`/`sort`/`borrow` while `active != null`, live/plain or cross-store text `swap()`, stale `get()` returning the new item, and keeping a struct from `get()` across edits/removals (**Ran:** `critique_break.zig`; **Read:** `store.zig`).
5. **High-water memory retention is fine:** Unfreed `Slot`/`Link` pools hurt apps opening/closing large documents, especially under iOS Jetsam (**Ran:** `critique_bench.zig`; iOS **Unchecked**).
6. **At most one list edit per event:** Two edits per flush hit a 300×–15,000× cliff in `Each.reconcile()` (**Ran:** `critique_bench.zig`).
7. **iOS shipping works without Xcode/Swift:** Signing, bundles, asset catalogs, and Swift-only frameworks (SwiftUI, WidgetKit, App Intents) are unexamined (**Unchecked**).
8. **Hyprland has one "native" widget look:** Hyprland is a tiling Wayland compositor; GTK4/libadwaita client-side decorations often clash with tiling (**Unchecked**).
9. **Hot reload (`AGENTS.md`, `docs/COMPILER_AND_HMR.md`) survives direct native widgets and generic handles:** Monomorphized `Handle`/`Store` types and live Objective-C/GTK objects break the C-ABI reload seam (`docs/ARCHITECTURE.md:115-120`, **Read**).

---

## 4. What I Ran

All commands ran in `<copy>` with Zig 0.17.1 and Python 3. Six other critics ran concurrently, so wall-clock timings are noisy; sizes, byte counts, allocation counts, and test passes are exact.

- `(cd research/proofs/014-snapshot-control && zig build test --summary all)` — **11/11 passed**.
- `(cd research/proofs/015-keyed-list && zig build test --summary all)` — **7/7 passed**.
- `(cd research/proofs/016-handles && zig build test --summary all)` — **25/25 passed**.
- `(cd research/proofs/016-handles && python3 author_cost.py)` — `013 handlers`: 42/83 changed (10 signatures); `015 list and text`: 71/104 changed (26 signatures).
- `(cd research/proofs/016-handles && python3 growth.py)` — 1 debug body of `finish` across `rows`/`paths`/`draft` up to 8 choices; `fast_text_bytes` at 8 choices: 3,962 / 4,010 / 3,882 B.
- `(cd research/proofs/016-handles && zig test critique_break.zig)` — **8/8 break tests passed** (proving all 8 defects in §2.3 above). Kept at `research/proofs/016-handles/critique_break.zig`.
- `(cd research/proofs/016-handles && zig run -OReleaseFast critique_bench.zig)` — `Task=24B`, `Handle(Task)=24B`, `Slot=120B`, `Cell=72B`, `Row=32B`. At `n=100,000`: `raw_data=2.4 MB`, `live_heap=76.5 MB` (**31.9×**), `allocs=1,000,054` (**10.0/item**); after shrink to 10: `54.9 MB` (**71.8% retained**). Noisy 100k timings: single append/remove `453 ns`, two appends/removes `139,874 ns`, front+back `6,805,119 ns` (**100,000 rows re-placed/event**), `append + removeKey(last)` `25,675 ns/pair`. Kept at `research/proofs/016-handles/critique_bench.zig`.

---

## 5. What I Did Not Check

- Did not run `015` or `016`'s full `zig build time` suites (noisy under six concurrent critics).
- Did not run `research/proofs/016-handles/faults.py` (read its source only).
- Did not build or run on macOS, iOS, or Apple Silicon, or test `zig-objc` directly against AppKit/UIKit.
- Did not read `proofs/001`–`013` in full beyond `research/README.md` and the session record, or run root `zig build test`.
- Did not benchmark `lazily-zig` or read Svelte Native, NativeScript, or Lynx source (absent from the cache).
