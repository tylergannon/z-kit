# Z-Kit

**One Zig core. Real SvelteKit on the Web. Zero-JS Svelte-style reactivity on Native.**

Z-Kit is a unified Zig application ecosystem spanning **Web**, **Terminal (TUI)**, **Linux / Hyprland**, and **macOS** — built around a shared Zig domain core, uncompromising platform pragmatism, and sub-100 ms **"Vite for Native Apps"** hot module reloading.

---

## The Unified Vision

### 1. Z-Kit Web — SvelteKit + Native Zig Server
- **Real SvelteJS owns the browser DOM.** Z-Kit does not fight HTML/CSS, SSR, accessibility, IME, or the browser DOM from Zig or a WASM UI canvas.
- **Zig owns the backend.** A native Zig HTTP server and dev host replace Node.js in production, powering typed **SvelteKit Remote Functions** via standalone [`tylergannon/devalue`](https://github.com/tylergannon/devalue) alongside the upcoming **Zig JSON Codec & Schema** foundation.
- **Optional headless WASM only for shared domain logic.** Pure-Zig validators, parsers, and sync/CRDT engines can compile to `wasm32-freestanding` for reuse inside SvelteKit clients while SvelteJS renders the UI.

### 2. Z-Kit Native — Svelte 5 Reactivity in Zero-JS Zig
- **Push-pull, glitch-free signals without a GC or JS runtime.** `$state`, `$derived`, and `$effect` compile into idiomatic Zig backed by the in-repo reactive runtime, [`packages/reactive_graph`](packages/reactive_graph/README.md) and [`packages/reactive_stores`](packages/reactive_stores/README.md): generational handles in a caller-owned `Runtime` and deterministic hierarchical `Owner` scope teardown — zero Virtual DOM, zero GC pauses.
- **Native build-step compiler.** Components use `.zui`. Standalone Zig modules can opt into transformation with `.zui.zig`. The [headless proof](research/proofs/028-binding-baseline/README.md) exercises both input paths separately.
- **Batched 2-Tier C-ABI Renderer SDK (`zvelte_sdk.h`).**
  - **Tier 1 (`ZvOp`)**: Optional semantic retained-node stream for native widget hosts.
  - **Tier 2 (Shared Pure-Zig Flexbox + `ZvDrawCmd` + `mount_native_slot`)**: One pure-Zig layout engine (integer cells for TUI, `f32` points for GPU) flushing one batched draw buffer per frame into thin (~500–1,500 LOC) platform hosts:
    - **Terminal (TUI)** — Pure Zig cell-grid diffing, ANSI/truecolor, Kitty keyboard protocol.
    - **Linux / Hyprland** — Zig/C Wayland (`xdg-shell` + `zwlr-layer-shell`), Vulkan/GL, HarfBuzz.
    - **macOS** — Idiomatic Swift + Metal + CoreText (zero raw `objc_msgSend` in Zig).

### 3. "Vite for Native Apps" & Companion Compiler HMR
Z-Kit uses a **two-phase hybrid HMR** architecture so native development feels like Vite without sacrificing native tooling or Apple Silicon fidelity:
- **Phase 1 (100% Stock Zig):** Immortal platform host + monotonically unique `app_N.dylib` guest reload (no `dlclose`) + `comptime @typeInfo` automatic state migration and HMR component error boundaries.
- **Phase 2 (Companion Zig Compiler Fork):** On Apple Silicon (`aarch64-macos`), pairs with a thin companion Zig compiler mode (`--hmr-host` 12-byte `__TEXT` stubs jumping through writable `__DATA` slots + throwaway `-O0` FastISel `patch_N.dylib` delta emission) for **~30–75 ms** edit-to-live-frame HMR with full native LLDB DWARF symbols and automatic Phase 1 fallback on struct layout changes.

> **Repository Scope Notice:** This repository defines and integrates with the companion Zig compiler HMR contract (`--hmr-host`, `$ZKIT_HMR_SOCK`, and Delta Patch `.dylib` loading), **but does NOT contain a Zig compiler fork or any Zig compiler source code.**

---

## Documentation

| Document | Contents |
|---|---|
| [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) | Unified ecosystem diagram, Shared Zig Core, Z-Kit Web, Native `.zui -> .zig` compiler & non-GC signals, and the batched 2-tier `zvelte_sdk.h` C-ABI. |
| [Signal runtime proposal](docs/architecture/signal-runtime.md) | Historical proposal that preceded `packages/reactive_graph` and `packages/reactive_stores`. Kept for its reasoning on batching, ownership and teardown. |
| [`docs/COMPILER_AND_HMR.md`](docs/COMPILER_AND_HMR.md) | 2-Phase "Vite for Native Apps" HMR flow, Darwin `dyld`/AMFI rules, companion `--hmr-host` Delta Patch contract, `$ZKIT_HMR_SOCK` IPC, and why Rosetta 2 / premature `MachO2` were rejected. |
| [`docs/ROADMAP.md`](docs/ROADMAP.md) | Phase 0–3 execution plan and contract-first multi-model engineering delegation matrix. |
| [`docs/PARTITIONING.md`](docs/PARTITIONING.md) | How the code is divided for parallel worktrees: factoring rules, lane map and acceptance test. No file-size or line-count rules. |
| [Native UI research ledger](research/README.md) | Preliminary proposals, runnable Zig experiments, counterexamples and independent reviews. |

---

## Repository Status

Z-Kit is currently at its **clean-slate architecture reset (Phase 0)**:
- The early rough-draft scaffold (preserved in git history at commit `b66ae37`) was intentionally cleared to make room for the unified architecture above and the upcoming **Zig JSON Codec & Schema** library.
- The standalone SvelteKit `devalue` wire codec already lives in [`tylergannon/devalue`](https://github.com/tylergannon/devalue) and will be consumed as a Zig package dependency rather than duplicated here.
- Minimum Zig version is **`0.17.1`**. Verify the clean baseline with:

```sh
zig build test
```

## License

MIT — see [`LICENSE`](LICENSE).
