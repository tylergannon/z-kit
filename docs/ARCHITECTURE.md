# Z-Kit Architecture

Z-Kit is a unified, Zig-powered application ecosystem built around one shared Zig core and two first-class application targets:

1. **Z-Kit Web** — Ordinary SvelteKit applications backed by a native Zig server. Real SvelteJS owns the browser DOM; Zig owns the server, wire protocols, and optional headless domain logic.
2. **Z-Kit Native** — Svelte 5's fine-grained reactive paradigm (push-pull glitch-free `$state`/`$derived`/`$effect` signals and static-slot, zero-VDOM updates) compiled into idiomatic Zig with **zero JavaScript runtime**, targeting **Terminal (TUI)**, **Linux / Hyprland**, and **macOS**.
3. **Shared Zig Core** — Domain models, validation, the JSON Codec & Schema library, and state machines compiled natively into Web servers, Native apps, and (optionally) headless `wasm32-freestanding` modules.

> **Companion Compiler Boundary:** Z-Kit defines the runtime, C-ABI, and HMR contracts for native hot-reloading, and references a separate companion Zig compiler effort for sub-100 ms Apple Silicon delta patching. **This repository does not contain a Zig compiler fork or compiler source code.** See [COMPILER_AND_HMR.md](./COMPILER_AND_HMR.md).

---

## Ecosystem Overview

```mermaid
flowchart TD
    Core["Shared Zig Core<br/>(Domain Models, Validation, JSON Codec & Schema, State Machines)"]

    Core --> WebServer["Z-Kit Web Server<br/>(Native Zig HTTP / Dev Host + devalue Remotes)"]
    Core -.->|"Optional headless wasm32-freestanding<br/>(parsers, validation, CRDTs — NOT DOM)"| Browser["Browser<br/>(Real SvelteKit + SvelteJS owns the DOM)"]
    WebServer <-->|"HTTP / devalue / JSON"| Browser

    Core --> Native["Z-Kit Native<br/>(.zui -> .zig compiler + Non-GC Signals + Static Slots)"]

    Native --> Tier1["Tier 1: Batched ZvOp Buffer<br/>(Optional seam for native widget hosts)"]
    Native --> Layout["Shared Pure-Zig Retained Tree + Flexbox Engine<br/>(Integer cells for TUI, f32 points for GPU)"]

    Layout --> Tier2["Tier 2: Batched ZvDrawCmd C-ABI (~5 fns + mount_native_slot)"]
    Tier2 --> TUI["Terminal Host<br/>(Pure Zig cell-grid diff + Kitty kbd + ANSI/truecolor)"]
    Tier2 --> Hypr["Linux / Hyprland Host<br/>(Zig/C Wayland xdg/layer-shell + Vulkan/GL + HarfBuzz)"]
    Tier2 --> Mac["macOS Host<br/>(Swift + Metal + CoreText — zero raw objc_msgSend in Zig)"]
```

---

## 1. Shared Zig Core

Application logic that does not belong to a specific UI surface lives once in plain Zig:

- **Domain types & invariants**: Structs, tagged unions, and state machines compiled directly with zero serialization tax between server and native clients.
- **Zig JSON Codec & Schema**: First-class schema-driven serialization, validation, and projection replacing ad-hoc/projector prototypes.
- **Optional headless WASM**: Pure-Zig modules (parsers, form/schema validators, CRDTs, local-first sync engines) can compile to `wasm32-freestanding` for reuse inside SvelteKit web clients without coupling UI rendering to WebAssembly.

---

## 2. Z-Kit Web (SvelteKit + Native Zig Server)

Z-Kit Web takes an explicit position: **real SvelteJS owns the browser DOM.** We do not fight the browser DOM from Zig or replace SvelteKit's web runtime with a WASM UI renderer.

- **Why real SvelteKit on the Web**: The browser already has best-in-class HTML/CSS layout, SSR, SEO, text selection, `Cmd+F`, autofill, IME, accessibility (ARIA), and an enormous JS/CSS ecosystem. Re-implementing browser UI in Zig/WASM incurs interop friction and debugging pain for marginal benefit on standard web apps.
- **What Zig owns**:
  - The native HTTP server, dev host/proxy, static asset serving, and production runtime.
  - **SvelteKit Remote Functions** using the standalone **`tylergannon/devalue`** Zig package (`0.1.0`, upstream `devalue 5.9.4`, consumed as an external `build.zig.zon` dependency) alongside the upcoming **Zig JSON Codec & Schema** foundation for typed client/server RPC.
  - Shared business logic, database/storage drivers, and background jobs without a Node.js production runtime.
- **Where WASM fits (strictly headless)**: Only when a web client genuinely benefits from running identical pure-Zig domain logic locally (complex validation, binary parsers, offline CRDT sync). Even then, SvelteJS renders the UI and calls into the headless WASM module.

---

## 3. Z-Kit Native

Z-Kit Native applies Svelte 5’s reactive model to Zig. There is no JS engine, no garbage collector, and no Virtual DOM diffing.

### 3.1 Build-Step `.zui -> .zig` Compiler

Components use `.zui` files with Zig script and template expressions. The proposed `.zui.zig` suffix opts a standalone Zig module into the same reactive analysis without a template. Ordinary `.zig` files go directly to Zig. The [headless proof](../research/proofs/028-binding-baseline/README.md) routes explicit build inputs by suffix. Combining both paths in one reactive component remains open.

The native Zig tool runs through `Step.Run` and `addOutputFileArg` under `zig build --watch`. Svelte's state, derived values, effects, props and conditional and repeated blocks guide the semantics. The author-facing syntax is provisional.

- **Speed**: `<1 ms` per edited `.zui` file (native compiled Zig tool).
- **Exact diagnostics & debugging**: Compiler diagnostics report `.zui:line:col`, and emitted plain `.zig` gives LLDB real source lines and readable stack traces.
- **Incremental `Zcu` alignment**: The compiler emits plain nominal `State` structs **separately** from stateless `mount()` and `effect()` functions:
  ```zig
  // Emitted structure (conceptual)
  pub const State = struct {
      count: g.RwSignal(i32),
      doubled: g.Memo(i32),
  };

  pub fn mount(ctx: *zv.MountCtx, s: *State) void { ... }
  pub fn effect_0(ctx: *zv.EffectCtx, s: *const State) void { ... }
  ```
  Here `g` is `reactive_graph`. The handle types are real; the emitted shape is a sketch until the compiler exists.

  Zig's `Zcu.PerThread.updateZirRefs` (`Zcu.mapOldZirToNew`) hashes each top-level declaration individually (`getAssociatedSrcHash`). Editing markup, styling, or an event handler only changes the hash of one function—`State`'s `src_hash` stays untouched, avoiding `type_layout` invalidation and parent-component cascades, and feeding directly into single-function Delta Patch HMR (see [COMPILER_AND_HMR.md](./COMPILER_AND_HMR.md)).

### 3.2 Why NOT a `comptime` `.svelte` String Parser

We audited Zig's compiler internals (`HEAD a9e3188c`) and explicitly rejected parsing `.svelte` template strings inside Zig `comptime` (`@embedFile("App.svelte")`):

1. **Zig `comptime` cannot synthesize executable code**: `@Fn` (`src/Sema.zig`) only interns a function *type* signature, and `@Struct` produces data-only types with an always-empty namespace (`// this type's namespace is always empty`). Zig has no `eval()`, AST macros, or string-to-expression compilation. Parsing `{count + 1}` or `onclick={count += 1}` from a string at `comptime` would force a slow, untyped runtime expression interpreter—destroying Zig's type checker and native codegen.
2. **Comptime call memoization is disabled under `-fincremental`**: `src/Sema.zig:7185-7188` explicitly disables comptime call memoization during incremental compilation. Every edit would re-interpret ZIR parsing loops from scratch, burning `@setEvalBranchQuota` and adding tens to hundreds of milliseconds per template.
3. **`InternPool` has no garbage collection yet**: `src/InternPool.zig:974` is append-only during `--watch` sessions. Every edited `@embedFile` buffer, parsed AST slice, and reified struct leaks into `InternPool` for the lifetime of the dev session.
4. **Generic type captures cascade invalidations**: Passing an `@embedFile` value into a generic type constructor (`const Foo = Svelte(@embedFile(...))`) alters `declared.captures`, minting a brand-new `struct_type` identity on every 1-character edit and cascading `type_layout` invalidations through every parent component.

**What Zig `comptime` DOES power instead** (where it excels):
- Strongly typed `RwSignal(T)` / `Memo(T)` handles and typed `reactive_stores` field projections.
- Static slot layout computation and compile-time prop/style validation.
- `@typeInfo` recursive schema generation for automatic HMR state migration (Phase 1 & Phase 2 fallback).

### 3.3 Non-GC Push-Pull Signals Runtime

The official Z-Kit Native reactive runtime is two packages in this repository. Generated code, the native UI, and applications use their public APIs. Nothing builds a second signal store beside them.

1. **[`packages/reactive_graph`](../packages/reactive_graph/README.md)** — the graph and its scheduling:
   - A single-threaded, allocator-explicit port of the synchronous graph and UI task model from Leptos `reactive_graph`. The caller owns one `Runtime`, pins it, and releases it last.
   - `RwSignal(T)`, `Memo(T)`, `Effect`, `RenderEffect`, and the rest are copyable generational handles into the runtime's arena rather than heap pointers held by application code. A stale handle reports `error.Disposed`; it never reaches a reused slot.
   - **Push-pull and glitch-free** (`dirty` / `check` / `clean`): a write pushes a possible change down subscriber lists without recomputing; a read pulls and validates sources in read order, so diamond graphs stay consistent and an unread memo costs nothing.
   - Edges between nodes are weak in both directions, so the graph holds no reference cycles. Shared `Arc` handles are counted on the UI thread and released explicitly.
2. **[`packages/reactive_stores`](../packages/reactive_stores/README.md)** — structured state on that graph:
   - By-value stores with typed field, index, and keyed projections. A projection is a copyable description, never a retained interior pointer.
   - `patch` reconciles a new value against keyed rows, so an editor attached to a row follows it when it moves.

**Hierarchical `Owner` scopes give deterministic teardown.** This is the role earlier documents called `EffectScope`.

- Every signal, memo, effect, store, `{#if}` branch, and `{#each}` item belongs to an `Owner` scope with a parent.
- Closing a scope closes its child scopes, runs cleanup callbacks in registration order, stops its effects synchronously, and drops its arena items — zero reference cycles, zero GC pauses, zero leaked subscriptions.
- External resources are released through `onCleanup`. Test suites prove teardown under `std.testing.allocator`.

> **Historical note.** Earlier drafts of this section, and the [signal runtime proposal](architecture/signal-runtime.md), described a host-owned generational slot map named `SignalStore` addressed by `SignalId(T)` / `DerivedId(T)`. That design was not built. The two packages above replaced it, and they keep its invariants: no GC, generational handles that reject stale use, and deterministic scope teardown. [COMPILER_AND_HMR.md](./COMPILER_AND_HMR.md) still describes hot-reload state preservation in the older terms, keyed by `(component_id, slot_name)`. How live state survives a reload on the current runtime is not yet specified.

---

## 4. Batched 2-Tier C-ABI Renderer SDK (`zvelte_sdk.h`)

A naive question is whether the renderer boundary should be a pure-Zig `comptime` generic (`fn App(comptime R: type)`) or a C-ABI interface. Z-Kit uses **both at the right layers**:

- **Zig `comptime` inside the reactive core**: Zero-overhead signals, static template slots, compile-time prop/style checking, and zero VDOM.
- **Batched C-ABI (`zvelte_sdk.h`) at the platform host boundary**:
  - **Multi-language platform hosts**: macOS can be written in idiomatic Swift + Metal + CoreText instead of wrestling with raw `objc_msgSend` in Zig.
  - **Rock-solid `.dylib` HMR seam**: Zig's `.auto` ABI is not stable across builds or generic instantiations. A versioned `extern struct` C-ABI lets an immortal native host load hot-reloaded `app_N.dylib` / `patch_N.dylib` modules without ever rebuilding the host shell.
  - **Negligible call overhead**: Commands are batched in a per-frame Zig bump arena and flushed across the ABI in **one call per frame**, never one FFI call per widget.
  - **Explicit cross-FFI memory rule**: Slices and command buffers passed to the host are valid only until `submit_frame()` / `apply_ops()` returns; the host copies anything it retains. Zero cross-FFI allocator mismatch.
  - **Compile-once UI core**: App code does not monomorphize over the backend type, keeping incremental `Zcu` builds fast and backend-agnostic.

### Two-Tier Boundary Design

```mermaid
flowchart LR
    Signals["Native Signals & Compiled Templates<br/>(Zig comptime + reactive_graph)"]
    Signals --> T1["Tier 1: ZvOp Stream<br/>CREATE_ELEMENT / INSERT / REMOVE / SET_TEXT / SET_PROP"]
    T1 -.->|"Optional direct consumer"| NativeWidgets["Native Widget Hosts<br/>(AppKit / GTK4 / etc.)"]
    T1 --> Retained["Pure-Zig Retained Node Tree<br/>+ Shared Flexbox Layout Engine"]
    Retained --> T2["Tier 2: ZvDrawCmd Stream<br/>(Primary for TUI, Hyprland, macOS)"]
    T2 --> Hosts["Thin Platform Hosts (~500–1,500 LOC)<br/>Terminal | Hyprland | macOS"]
```

#### Tier 1: `ZvOp` Semantic Retained-Node Ops (Optional Seam)
Mirrors Svelte 5's `createRenderer` semantics over dense `u32` `NodeId` handles:
- `CREATE_ELEMENT`, `CREATE_TEXT`, `CREATE_COMMENT` (structural anchors for `{#if}`/`{#each}`), `INSERT`, `REMOVE`, `SET_TEXT`, `SET_PROP`, `SET_STYLE`.
- Flushed in a single `apply_ops(ctx, const ZvOp* ops, usize len)` call per reactive commit.
- Serves as the internal feed into Z-Kit Native's retained tree and as an optional integration seam for hosts that prefer mapping semantic nodes directly to native OS widgets.

#### Tier 2: Shared Zig Flexbox + Batched `ZvDrawCmd` (Primary Boundary)
For **Terminal**, **Linux/Hyprland**, and **macOS**, wrapping disparate native widget toolkits (`AppKit`, `GTK4`, terminal cells) under one reactive abstraction causes severe layout and behavioral divergence. Following the proven GPUI / Ghostty / Clay architecture, Zig owns **both** the retained node tree **and** a shared pure-Zig Flexbox layout engine (integer cells for TUI, `f32` points for GPU).

The entire host C-ABI shrinks to ~5 core functions:

```c
// Host -> Zig (Guest / App Core)
void zv_resize(ZvApp* app, float width, float height, float scale_factor);
void zv_dispatch_event(ZvApp* app, const ZvEvent* ev);

// Zig -> Host (Provided via versioned ZvHostVTable)
ZvSize measure_text(void* host_ctx, const uint8_t* utf8, size_t len, const ZvTextStyle* style);
void   submit_frame(void* host_ctx, const ZvDrawCmd* cmds, size_t len);
void   mount_native_slot(void* host_ctx, uint32_t slot_id, ZvRect bounds, const ZvNativeSlotDesc* desc);
```

- `ZvDrawCmd` encodes flat GPU/TUI primitives: filled/stroked rectangles, SDF rounded borders, clip-rect push/pop, image/texture quads, and positioned text runs / cell spans.
- `mount_native_slot` is the deliberate escape hatch for capabilities that should never be re-implemented from scratch: OS IME text composition overlays, native macOS menu bars / popovers, system file pickers, and platform media surfaces.

### 4.1 Thin Platform Hosts (~500–1,500 LOC Each)

| Target | Host Language & Stack | Rendering & Input Model |
|---|---|---|
| **Terminal (TUI)** | **Pure Zig** | Integer-cell Flexbox layout, 2D cell-grid rasterizer with dirty-cell diffing, Kitty keyboard protocol, ANSI/truecolor escape sequences, Unicode grapheme & `wcwidth` measurement. |
| **Linux / Hyprland** | **Zig / C** | Wayland `xdg-shell` (normal windows) + `zwlr-layer-shell` (bars, launchers, overlays), Vulkan / OpenGL 2D instanced quad + SDF-border + glyph-atlas renderer, HarfBuzz/FreeType shaping, `zwp_text_input_v3` IME. |
| **macOS** | **Swift** | `NSWindow` + `CAMetalLayer`, Metal 2D instanced quad/SDF/glyph-atlas pipeline, CoreText shaping & `measure_text`, `NSTextInputClient` IME, native menus/file dialogs via `mount_native_slot`. Zero raw `objc_msgSend` in Zig. |

### 4.2 Honest Abstraction Boundaries (Where Platforms Diverge)

We design upfront for the places where a single UI abstraction genuinely leaks:

1. **Integer Cells vs. Subpixel HiDPI**: Terminals have coarse `1ch x 1line` cells (no fractional padding, variable font sizes, or drop shadows). Z-Kit Native uses shared structural primitives (`Box`, `Row`, `Col`, `Text`, `Scroll`, `Input`, `List`) with **capability-tiered styles** (e.g., `border: .rounded` draws Unicode `╭─╮` in Terminal and an SDF rounded rect on Metal/Vulkan).
2. **Text Shaping & IME**: Terminals delegate shaping and IME to the terminal emulator; desktop hosts own CoreText / HarfBuzz shaping and OS IME composition state.
3. **OS Chrome & Accessibility**: Window management, macOS menu bars/vibrancy/`NSAccessibility`, Hyprland tiling/layer-shell/AT-SPI, and terminal raw-mode/alt-screen stay inside each thin platform host rather than leaking into portable `.zui` components.

---

## Related Documents

- [COMPILER_AND_HMR.md](./COMPILER_AND_HMR.md) — The 2-Phase "Vite for Native Apps" HMR design, companion Zig compiler contract, and rejected alternatives.
- [ROADMAP.md](./ROADMAP.md) — Phased implementation plan and multi-model engineering delegation split.
- [PARTITIONING.md](./PARTITIONING.md) — Factoring rules, parallel lane map, and the two-worktree acceptance test. No file-size or line-count rules.
