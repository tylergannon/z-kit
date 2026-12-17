# Z-Kit Roadmap & Multi-Model Engineering Plan

This roadmap tracks Z-Kit from its clean-slate repository reset through production-ready **Z-Kit Web**, **Z-Kit Native ("Zvelte")**, and **sub-100 ms Native HMR**, along with a practical delegation strategy for frontier models and high-throughput coding workers.

---

## 1. Execution Phases

```mermaid
flowchart LR
    P0["Phase 0<br/>Clean Slate & Contracts<br/>(SDK ABI, JSON Codec, devalue)"]
    P1["Phase 1<br/>Web Rewrite + Zvelte Core<br/>(.zvelte, Signals, Flexbox, TUI, Phase 1 HMR)"]
    P2["Phase 2<br/>GPU Hosts + Delta HMR<br/>(Hyprland, macOS Swift/Metal, Companion Fork)"]
    P3["Phase 3<br/>Hardening & Upstream<br/>(A11y, Bundling, Upstream aarch64/MachO2)"]

    P0 --> P1 --> P2 --> P3
```

### Clean Slate Reset
The repository was cleanly reset from the early rough draft (`b66ae37`, preserved in git history) with zero stale in-repo code:
- **External standalone dependencies (not in-tree)**: The SvelteKit remote-functions wire codec already lives in its own standalone repository (**`tylergannon/devalue`**, Zig package `0.1.0`, upstream `devalue 5.9.4`), and the brand-new **Zig JSON Codec & Schema** library replaces the deleted `modules/projector/` prototype. Both are consumed via `build.zig.zon` rather than carried in-tree.
- **Clean base**: Minimal `build.zig` / `build.zig.zon`, repository hygiene (`.gitignore`, `.zigversion`, root MIT `LICENSE`), and the architectural docs in `docs/`.

---

### Phase 0 — Foundations & Contracts
**Goal:** Lock down every cross-module interface and build-graph invariant before fanning out implementation work.

- [ ] **Clean workspace `build.zig` & test harness**: Single `zig build test` entrypoint covering shared core, web server, Zvelte runtime, and compiler tests.
- [ ] **External Codec Dependencies (`build.zig.zon`)**: Wire in **`tylergannon/devalue`** (standalone Zig package `0.1.0`, upstream `devalue 5.9.4`) and the new **Zig JSON Codec & Schema** library as clean external dependencies of Shared Zig Core and Z-Kit Web.
- [ ] **Versioned C-ABI Renderer SDK (`include/zvelte_sdk.h`)**: Define exact `extern struct` layouts for Tier 1 (`ZvOp`), Tier 2 (`ZvDrawCmd`), `ZvEvent`, `ZvHostVTable`, `mount_native_slot`, and the per-frame bump-arena memory contract.
- [ ] **HMR IPC & Guest ABI Spec**: Lock down the `$ZKIT_HMR_SOCK` NDJSON protocol (`guest_reload`, `delta_patch`, `compile_error`) and guest dylib export symbols (`zv_hmr_init`, `zv_hmr_schema`, `zv_hmr_migrate`).

**Exit Gate:** All contracts compile cleanly with C header ABI layout assertions (`comptime` `@sizeOf`/`@offsetOf` tests), and external `tylergannon/devalue` + JSON Codec/Schema integration tests pass `zig build test`.

---

### Phase 1 — Z-Kit Web Rewrite + Zvelte Core + Terminal Host + Phase 1 HMR
**Goal:** Ship a working end-to-end SvelteKit-on-Zig Web stack AND a working live-reloading Native Zvelte application in the Terminal on **100% stock Zig (zero compiler fork)**.

#### 1A. Z-Kit Web
- [ ] **Native Zig Web Server & Dev Host**: Clean HTTP server, Vite/SvelteKit dev proxy over Unix socket, and standalone production static + dynamic server.
- [ ] **Typed Remote Functions**: Connect SvelteKit remote calls over `devalue` + the new Zig JSON Codec & Schema library to Shared Zig Core handlers.
- [ ] **Headless WASM Core Example**: Demonstrate compiling a pure-Zig shared domain module (e.g., validation/parser) to `wasm32-freestanding` consumed by a real SvelteJS frontend (confirming SvelteJS stays in charge of the DOM).

#### 1B. Z-Kit Native ("Zvelte") & Phase 1 HMR
- [ ] **Non-GC Reactive Runtime**: Generational slot-map `SignalStore`, push-pull glitch-free `Signal(T)` / `Derived(T)` graph, and hierarchical `EffectScope` tree with deterministic teardown.
- [ ] **`<1 ms` `.zvelte -> .zig` Build-Step Compiler**: Pure-Zig lexer, template/rune parser (`$state`, `$derived`, `$effect`, `$props`, `{#if}`, `{#each}`), and emitter producing nominal `State` structs separated from stateless `mount()` / `effect()` functions, wired via `Step.Run` + `addOutputFileArg`.
- [ ] **Retained Node Tree & Pure-Zig Flexbox Engine**: Consumes `ZvOp`, computes integer-cell (TUI) and `f32`-point (GPU) layouts, emits batched `ZvDrawCmd`.
- [ ] **Phase 1 Host/Guest `.dylib` HMR Runtime**: Unique-filename `app_N.dylib` loader (no `dlclose`), `comptime @typeInfo` recursive state migrator, and Vite-style HMR component boundary reset + error overlay.
- [ ] **Terminal (TUI) Platform Host**: Pure-Zig Tier 2 host (~500–1,000 LOC) with 2D cell-grid diffing, ANSI/truecolor rendering, Kitty keyboard protocol, and grapheme/`wcwidth` text measurement.

**Exit Gate:**
- `zkit` runs a real SvelteKit app with native Zig remote functions end-to-end.
- A multi-component `.zvelte` TUI app runs inside `zig build --watch`, preserving live `SignalStore` state across template and struct edits via Phase 1 HMR.

---

### Phase 2 — Desktop GPU Hosts + Companion Compiler Delta Patch HMR
**Goal:** Bring native GPU-rendered Zvelte apps to **Linux/Hyprland** and **macOS**, and drop macOS edit-to-live-frame latency from ~300–800 ms down to **~30–75 ms**.

#### 2A. Desktop Platform Hosts
- [ ] **Linux / Hyprland Host (Zig/C)**: Wayland `xdg-shell` + `zwlr-layer-shell` (enabling native Wayland bars, launchers, and overlays), Vulkan/OpenGL 2D SDF-rounded-rect/quad/glyph-atlas renderer, HarfBuzz/FreeType text shaping, and `zwp_text_input_v3` IME. Pairs out of the box with Zig's fast `x86_64-linux` self-hosted incremental `Elf2`.
- [ ] **macOS Host (Swift + Metal + CoreText)**: Thin immortal Swift host owning `NSWindow`, `CAMetalLayer`, Metal 2D SDF/quad/glyph-atlas shaders, CoreText `measure_text` + glyph rasterization, `NSTextInputClient` IME, and `mount_native_slot` bridges for macOS menus and file pickers.

#### 2B. Companion Zig Compiler Delta Patch HMR *(Separate Compiler Repository)*
- [ ] **`--hmr-host` mode**: Export internal NAVs (`__zig_nav_{id}`), TLV descriptors, and emit fixed 12-byte ARM64 `__TEXT` stubs jumping through writable `__DATA` slots.
- [ ] **Throwaway `delta_llvm_object` emission**: Lower only `Zcu`'s 1–5 dirty functions at `-O0` FastISel into a `5–20 KB` `.o`, link `patch_N.dylib` (`-dylib -undefined dynamic_lookup`), ad-hoc sign (`<0.1 ms`), and notify `$ZKIT_HMR_SOCK`.
- [ ] **Automatic structural fallback**: Emit `layout_changed: true` whenever `Zcu` detects a container or global layout change so the macOS host seamlessly triggers Phase 1's `comptime` state-migrating guest reload.

**Exit Gate:**
- The same `.zvelte` application + Shared Zig Core runs across Terminal, Hyprland, and macOS with identical Flexbox layout and state behavior.
- Editing a `.zvelte` template or Zig function on Apple Silicon updates a live Metal window in **<75 ms** without losing GPU/app state or breaking LLDB symbols.

---

### Phase 3 — Production Hardening & Upstream Convergence
- [ ] **Accessibility & Native Polish**: `NSAccessibility` (macOS) and AT-SPI (Linux) tree exposure via the retained node graph, HiDPI multi-monitor transitions, and system clipboard/drag-and-drop hooks.
- [ ] **Release Packaging**: Dead-code-stripped static release builds (zero HMR stubs in `ReleaseFast`/`ReleaseSmall`), macOS `.app` bundling/notarization helpers, and single-binary deployment for Z-Kit Web servers.
- [ ] **Upstream Zig Convergence**: Track upstream Zig's self-hosted `aarch64` backend and `MachO2` linker; retire the companion Delta Patch fork as soon as upstream delivers comparable native macOS incremental speeds.

---

## 2. Multi-Model Engineering & Delegation Plan

Z-Kit is intentionally structured with crisp module boundaries and automated `zig test` gates so work splits cleanly between **Frontier Models** (architecture, compiler internals, hard invariants, verification) and **High-Throughput / Free Workers (DeepSeek)** (well-specced implementation and test suites).

### Ownership Matrix

| Workstream | Owner Tier | Rationale |
|---|---|---|
| **Architecture specs & ABI contracts** (`zvelte_sdk.h`, HMR IPC, `SignalStore` invariants) | **Frontier** (Neon / Claude / GPT) | Small surface area with massive downstream leverage; subtle ABI/lifetime bugs are expensive to unwind. |
| **Companion Zig compiler fork** (`llvm.zig`, `Compilation.zig`, Mach-O linking, ARM64 stubs, TLV/UAV rules) | **Frontier** | Deeply stateful compiler internals requiring exact reasoning over Zig `Zcu`, LLVM IR, and Darwin `dyld`/AMFI semantics. |
| **`comptime @typeInfo` state migration & HMR boundary reset** | **Frontier** | Subtle Zig `comptime` reflection, alignment/padding math, and partial-failure safety invariants. |
| **Signal graph core design & review** (glitch-free push-pull invariants, `EffectScope` ownership) | **Frontier** (design/review) + **DeepSeek** (unit/stress tests) | Core state-machine invariants must be airtight; exhaustive diamond/cycle/teardown test matrices are ideal for parallel workers. |
| **`.zvelte -> .zig` compiler passes** (lexer, AST parser, `{#if}`/`{#each}` lowering, emitter + golden fixtures) | **DeepSeek** (against Frontier-written grammar & golden tests) | Pure data transformation with deterministic input -> output fixtures and fast `zig test` feedback. |
| **Pure-Zig Flexbox layout engine** (algorithm + TUI integer-cell & GPU `f32` quantization + test fixtures) | **DeepSeek** | Well-specified CSS Flexbox math verifiable against reference layout test cases (e.g., Taffy/Yoga fixture suites). |
| **Terminal (TUI) host** (cell-grid diffing, ANSI/truecolor encoding, Kitty keyboard parser, `wcwidth`) | **DeepSeek** | Self-contained protocol parsing and buffer diffing with 100% deterministic unit tests. |
| **`devalue` & JSON Codec integration tests / fuzzers** | **DeepSeek** | High-volume round-trip, malformed-input, and remote-function wire integration coverage against external `tylergannon/devalue` and JSON Codec packages. |
| **Platform host boilerplate** (Wayland protocol bindings, Metal/Vulkan 2D SDF quad shaders, Swift host glue) | **DeepSeek** (implementation) + **Frontier** (FFI boundary & lifecycle review) | Repetitive platform wiring guided by the fixed `zvelte_sdk.h` contract. |

### Contract-First Delegation Workflow

To maximize throughput without letting implementation drift:

1. **Frontier defines the contract**: Writes the public `.zig` / `.h` interface, invariants, and a concise failing test suite (or golden input/output fixtures).
2. **Parallel DeepSeek workers implement**: Each worker owns an isolated directory/file set and iterates until `zig build test` passes cleanly with zero warnings or memory leaks (`std.testing.allocator`).
3. **Frontier verifies & integrates**: Reviews lifetime safety, edge cases, and ABI compliance, then merges into the main build graph before unlocking the next phase.
