# Z-Kit Agent & Contributor Guidelines

Read [`README.md`](README.md), [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md), [`docs/COMPILER_AND_HMR.md`](docs/COMPILER_AND_HMR.md), and [`docs/ROADMAP.md`](docs/ROADMAP.md) before making architectural changes.

## 1. Toolchain & Verification Baseline

- **Zig version:** `0.17.1` (pinned in `.zigversion` and `build.zig.zon`).
- **Cross-platform hygiene:** Do not assume macOS-only development or hardcode machine-local paths (e.g., `/Users/...`). Keep platform-specific host code isolated behind `zvelte_sdk.h` / build target guards so `zig build test` passes on both Linux and macOS.
- **Required gate:** Every change must pass `zig build test` cleanly with zero warnings and zero memory leaks under `std.testing.allocator`.

## 2. Repository Scope Boundaries

- **No Zig compiler fork or compiler source in this repo.** `z-kit` implements the Z-Kit Web stack, Z-Kit Native ("Zvelte") runtime/compiler/hosts, and HMR host-side loader/IPC. The companion `--hmr-host` / Delta Patch compiler work lives in a separate Zig compiler repository and communicates strictly through the contracts in [`docs/COMPILER_AND_HMR.md`](docs/COMPILER_AND_HMR.md).
- **`devalue` is an external package.** The SvelteKit `devalue` codec lives in standalone `tylergannon/devalue`. Consume it via `build.zig.zon` instead of re-implementing it inline.
- **No legacy projector resurrection.** The early `modules/projector` prototype was retired in favor of the upcoming Zig JSON Codec & Schema library.

## 3. Core Architectural Invariants

1. **Z-Kit Web:** Real SvelteJS owns the browser DOM. Never build a Zig/WASM DOM replacement; restrict `wasm32-freestanding` strictly to optional headless domain logic.
2. **Zvelte `.zvelte -> .zig` Compiler:** Always implement as a native Zig build-step tool (`Step.Run` + `addOutputFileArg`), never as a `comptime` `@embedFile` string parser. Emit nominal `State` structs separately from stateless `mount()` / `effect()` functions to preserve Zig's per-declaration `Zcu` incremental hashing.
3. **Non-GC Signals:** Reactive state lives in the host-owned generational `SignalStore` with deterministic `EffectScope` teardown — no reference cycles, no GC assumptions.
4. **Batched C-ABI (`zvelte_sdk.h`):** Flush `ZvOp` / `ZvDrawCmd` buffers once per commit/frame from a per-frame Zig bump arena; buffers are valid only until `submit_frame()` / `apply_ops()` returns (zero cross-FFI allocator sharing).
5. **Darwin HMR Safety:** Always emit monotonically unique dylib paths (`app_N.dylib` / `patch_N.dylib`), never call `dlclose()` on old guest/patch images, and never mutate signed `__TEXT` pages.

## 4. Contract-First Multi-Model Workflow

Z-Kit splits engineering work across two tiers with strict verification gates (see [`docs/ROADMAP.md`](docs/ROADMAP.md) for the full matrix):

- **Frontier Models (Architects / Verifiers):**
  - Lock public `.zig` and C-ABI (`zvelte_sdk.h`) interfaces, `@sizeOf`/`@offsetOf` ABI assertions, `comptime @typeInfo` migration invariants, reactive graph state machines, and golden test fixtures before implementation fans out.
  - Review diffs for lifetime safety, ABI compliance, and architectural drift before integration.
- **DeepSeek / High-Throughput Workers (Implementers):**
  - Own scoped, self-contained directories/modules with deterministic specs (`.zvelte` compiler passes, pure-Zig Flexbox layout engine, TUI cell-grid/ANSI/Kitty host, `devalue`/JSON test matrices, platform boilerplate).
  - Iterate against locked interfaces and tests until `zig build test` is completely green with zero leaks.
