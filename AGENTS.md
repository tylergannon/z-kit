# Z-Kit Agent & Contributor Guidelines

Read [`README.md`](README.md), [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md), [`docs/COMPILER_AND_HMR.md`](docs/COMPILER_AND_HMR.md), and [`docs/ROADMAP.md`](docs/ROADMAP.md) before making architectural changes. Read [`docs/PARTITIONING.md`](docs/PARTITIONING.md) before splitting, moving, or adding files, and before starting work beside another agent.

## 1. Toolchain & Verification Baseline

- **Zig version:** `0.17.1` (pinned in `.zigversion` and `build.zig.zon`).
- **Cross-platform hygiene:** Do not assume macOS-only development or hardcode machine-local paths (e.g., `/Users/...`). Keep platform-specific host code isolated behind `zvelte_sdk.h` / build target guards so `zig build test` passes on both Linux and macOS.
- **Required gate:** Every change must pass `zig build test` cleanly with zero warnings and zero memory leaks under `std.testing.allocator` (necessary baseline hygiene, never sufficient proof of done for user-facing features).
- **Landing on `main`:** Always push the feature branch, open a GitHub PR, squash-merge into `origin/main` (deleting the branch), and fast-forward local `main`. Never leave "merged" work sitting unpushed in a local checkout.

## 2. Repository Scope Boundaries

- **No Zig compiler fork or compiler source in this repo.** `z-kit` implements the Z-Kit Web stack, Z-Kit Native runtime/compiler/hosts, and HMR host-side loader/IPC. The companion `--hmr-host` / Delta Patch compiler work lives in a separate Zig compiler repository and communicates strictly through the contracts in [`docs/COMPILER_AND_HMR.md`](docs/COMPILER_AND_HMR.md).
- **`devalue` is an external package.** The SvelteKit `devalue` codec lives in standalone `tylergannon/devalue`. Consume it via `build.zig.zon` instead of re-implementing it inline.
- **No legacy projector resurrection.** The early `modules/projector` prototype was retired in favor of the upcoming Zig JSON Codec & Schema library.

## 3. Core Architectural Invariants

1. **Z-Kit Web:** Real SvelteJS owns the browser DOM. Never build a Zig/WASM DOM replacement; restrict `wasm32-freestanding` strictly to optional headless domain logic.
2. **Native `.zui -> .zig` Compiler:** Always implement as a native Zig build-step tool (`Step.Run` + `addOutputFileArg`), never as a `comptime` `@embedFile` string parser. Emit nominal `State` structs separately from stateless `mount()` / `effect()` functions to preserve Zig's per-declaration `Zcu` incremental hashing.
3. **Non-GC Signals:** [`packages/reactive_graph`](packages/reactive_graph/README.md) and [`packages/reactive_stores`](packages/reactive_stores/README.md) are the official Z-Kit Native reactive runtime. Use their public APIs; do not build a second signal store, registry, or polling path beside them. Reactive state lives in a caller-owned, single-threaded `Runtime` behind copyable generational handles. Every signal, memo, effect, and store belongs to an `Owner` scope, and closing a scope deterministically closes its child scopes, runs cleanups in registration order, and drops its items. Graph edges are weak in both directions — no reference cycles, no GC assumptions, and stale handles report an error instead of reaching a reused slot.
4. **Batched C-ABI (`zvelte_sdk.h`):** Flush `ZvOp` / `ZvDrawCmd` buffers once per commit/frame from a per-frame Zig bump arena; buffers are valid only until `submit_frame()` / `apply_ops()` returns (zero cross-FFI allocator sharing).
5. **Darwin HMR Safety:** Always emit monotonically unique dylib paths (`app_N.dylib` / `patch_N.dylib`), never call `dlclose()` on old guest/patch images, and never mutate signed `__TEXT` pages.

## 4. Contract-First Multi-Model Workflow

Z-Kit splits engineering work across two tiers with strict verification gates (see [`docs/ROADMAP.md`](docs/ROADMAP.md) for the full matrix):

- **Frontier Models (Architects / Verifiers):**
  - Lock public `.zig` and C-ABI (`zvelte_sdk.h`) interfaces, `@sizeOf`/`@offsetOf` ABI assertions, `comptime @typeInfo` migration invariants, reactive graph state machines, and golden test fixtures before implementation fans out.
  - Review diffs for lifetime safety, ABI compliance, and architectural drift before integration.
- **DeepSeek / High-Throughput Workers (Implementers):**
  - Own scoped, self-contained directories/modules with deterministic specs (`.zui` compiler passes, pure-Zig Flexbox layout engine, TUI cell-grid/ANSI/Kitty host, `devalue`/JSON test matrices, platform boilerplate).
  - Iterate against locked interfaces and tests until `zig build test` is completely green with zero leaks.

## 5. Partitioning for Parallel Worktrees

[`docs/PARTITIONING.md`](docs/PARTITIONING.md) holds the factoring rules, the map of lanes that can run in parallel, and the two-worktree acceptance test a split must pass before work fans out.

- **No deterministic file-size or line-count rules.** Never add, propose, or enforce a cap, target, budget, or lint on the length of a file, function, or struct, and never split a file because it is long. Justify every boundary by ownership, what can change beside it concurrently, and what proof covers it.
- **Rosters are flat and locked; shared invariants have one owner.** Lists that name every member (composition fields, test suites, saved keys, fixture tables, stylesheet order, build wiring) are filled by an integrator before fan-out. Locks, state machines, format versions, and ID schemes are claimed and sequenced, not split.
- **Single-integrator changes:** a new feature or lane, `data_version` or any saved key, `onSnapshot` paint order, a `Node` field, the `world_tiles` `Store` mutex, and shared IR unions.
- **Every proof compiles what it claims to cover.** App test steps depend on compiling the executable, and a test filter that matches nothing fails.
