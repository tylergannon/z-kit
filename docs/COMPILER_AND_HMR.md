# Companion Zig Compiler Contract & Native HMR ("Vite for Native Apps")

> **Repository Scope Notice (Read First):**
> This document defines the Hot Module Reloading (HMR) runtime architecture and the exact compiler/IPC contract that Z-Kit expects from a **separate companion Zig compiler fork**. **The `z-kit` repository does NOT contain a Zig compiler fork or any Zig compiler source code.** Phase 1 works on completely stock, unmodified Zig; Phase 2 plugs into the companion compiler fork when present.

---

## 1. Goal: `<100 ms` State-Preserving Native HMR

Web developers take Vite's feedback loop for granted: save a file, keep live application state intact, and see the updated UI in under 100 ms. Native application development typically suffers multi-second rebuilds and cold restarts that destroy window state, scroll positions, GPU resources, and in-memory state.

Z-Kit targets **true Vite-grade HMR for native Zig apps**:

| Target Platform | Compiler Strategy | Function / Template Edit -> Live Frame | Structural / Layout Edit -> Live Frame |
|---|---|---|---|
| **Linux (`x86_64`)** | Stock Zig self-hosted incremental (`Elf2`) + Guest/Delta HMR | **~15–40 ms** | **~50–150 ms** (auto-migrated) |
| **macOS (`aarch64`) — Phase 1** | **Zero compiler fork** (stock Zig) + Immortal Host / Guest `.dylib` | ~300–800 ms (small/medium guest) | ~300–800 ms (auto-migrated) |
| **macOS (`aarch64`) — Phase 2** | **Companion thin (~1.5–2.5k LOC) Zig fork** (`--hmr-host` + Delta Patch `.dylib`) | **~30–75 ms** | ~150–400 ms (Phase 1 fallback + auto-migration) |

### Why Zvelte Makes Native HMR Dramatically Easier

Generic native C++/Zig hot-reloaders fight one brutal problem: live state is scattered across stack frames, anonymous globals, and heap structs whose layouts change. Zvelte's architecture dissolves 95% of that problem:

1. **State is decoupled from view code**: Reactive `$state` lives in the host-owned **`SignalStore`** keyed by stable `(component_id, slot_name)` identifiers, not buried inside ad-hoc view structs.
2. **Templates compile to stateless functions**: `.zvelte -> .zig` emits nominal `State` structs separately from `mount()` and `effect()` functions, matching Zig's per-declaration `Zcu.mapOldZirToNew` hashing.
3. **Most edits never shift layouts**: Editing markup, styles, layout rules, event handlers, or `$derived` logic only dirties 1–5 functions. Even adding a new `$state` variable merely allocates a new `SignalId` entry in `SignalStore` without shifting existing signal layouts.

---

## 2. Two-Phase Hybrid HMR Architecture

```mermaid
sequenceDiagram
    participant Dev as Developer (Cmd+S)
    participant Zc as .zvelte -> .zig (<1 ms)
    participant Zig as Zig Compiler (--watch / Zcu)
    participant Host as Immortal Native Host (Swift/Metal, Wayland, TUI)

    Dev->>Zc: Edit .zvelte or .zig
    Zc->>Zig: Updated .zig file (<1 ms)
    Zig->>Zig: Incremental Zcu AstGen + Sema (2–10 ms)

    alt Phase 2 Fast Path (~95% of edits: body/template/style only)
        Zig->>Zig: Lower 1–5 dirty funcs via throwaway delta_llvm_object (-O0 FastISel, 10–25 ms)
        Zig->>Zig: Link tiny patch_N.dylib (-dylib -undefined dynamic_lookup) + ad-hoc sign (15–35 ms)
        Zig-->>Host: IPC { type: "delta_patch", dylib: "patch_N.dylib" }
        Host->>Host: dlopen(patch_N.dylib) -> atomic __DATA slot swap (1–3 ms)
        Host->>Host: Remount dirty component EffectScope bound to SAME SignalIds
    else Phase 1 / Structural Fallback (~5% of edits: layout_changed)
        Zig->>Zig: Rebuild guest app_N.dylib
        Zig-->>Host: IPC { type: "guest_reload", dylib: "app_N.dylib", layout_changed: true }
        Host->>Host: dlopen(app_N.dylib, RTLD_NOW | RTLD_LOCAL)
        Host->>Host: comptime @typeInfo schema diff -> migrate state (or reset component boundary)
    end
```

---

## 3. Phase 1: Zero Compiler Fork (Stock Zig)

Phase 1 ships on **unmodified stock Zig** and remains the permanent structural-change fallback in Phase 2.

### 3.1 Immortal Host + Hot-Reloaded Guest `.dylib`

The platform host executable (macOS Swift/Metal, Linux Wayland/Vulkan, or Terminal Zig host) stays running for the entire dev session. It owns:
- OS window, Metal/Vulkan swapchain, glyph atlas, and terminal raw-mode state.
- The root allocator and `SignalStore` backing memory.
- The versioned C-ABI vtable (`zvelte_sdk.h`).

Application code compiles into a hot-reloaded guest shared library (`app_N.dylib` on macOS, `app_N.so` on Linux) exporting a tiny C-ABI entrypoint table (`zv_hmr_init`, `zv_hmr_schema`, `zv_hmr_migrate`, `zv_dispatch_event`, `zv_resize`).

### 3.2 Mandatory macOS `dyld` & AMFI Discipline

Phase 1 and Phase 2 both obey three non-negotiable Darwin dynamic-linker rules:

1. **Monotonically unique filenames (`app_N.dylib` / `patch_N.dylib`)**: Reloading the same path causes `dyld` to return the previously mapped handle, and overwriting a signed Mach-O in place trips AMFI's vnode `cs_blob` cache (`SIGKILL`). Every reload writes a brand-new inode with a fresh `LC_ID_DYLIB` and `LC_UUID`.
2. **Never `dlclose()` old images**: On macOS, `dyld` silently pins any dylib containing Objective-C metadata (`__DATA,__objc_*`), Swift metadata, or thread-local descriptors (`MH_HAS_TLV_DESCRIPTORS`)—`dlclose()` returns `0` without unmapping. Worse, unmapping code while another thread or event callback could still return through it is unsound. Old images sit harmlessly in cold paged-out VM; a dev session comfortably tolerates 1,000–4,000 reloads (especially 16–64 KB delta patches).
3. **Symbol visibility discipline**:
   - Phase 1 full guests (`app_N.dylib`) load with `RTLD_NOW | RTLD_LOCAL` so symbols never collide with pinned `app_{N-1}.dylib`.
   - Phase 2 delta patches (`patch_N.dylib`) resolve against host exports and load with `RTLD_NOW | RTLD_GLOBAL` (or register newly introduced globals into the host symbol table) so `patch_{N+1}.dylib` can reference globals introduced by `patch_N.dylib`.

### 3.3 `comptime @typeInfo` Automatic State Migration & HMR Boundaries

Both `app_{N-1}.dylib` and `app_N.dylib` export a `comptime`-generated recursive schema table derived from `@typeInfo`:

```zig
pub const FieldDesc = extern struct {
    name_ptr: [*]const u8,
    name_len: usize,
    type_hash: u64,
    offset: usize,
    size: usize,
    default_ptr: ?[*]const u8,
    kind: FieldKind, // scalar, struct_val, optional, slice, signal_id
};
```

On guest reload:
1. **Identical `layout_hash`**: Zero-copy pointer handoff (`0 ms`).
2. **Compatible struct edit** (field added, removed, reordered, or widened): The generic migrator allocates the new struct, copies matching fields by name, populates newly added fields from `@typeInfo` default values, and recurses through nested structs/optionals/slices.
3. **Incompatible type change or runtime panic during render/update**: Vite-style **HMR component boundary reset** re-initializes only the failing component's `EffectScope` and state while keeping the window, GPU state, and sibling components alive, displaying an error overlay until the next save.

---

## 4. Phase 2: Companion Zig Compiler Fork (macOS ARM64 Delta Patch HMR)

On Linux `x86_64`, Zig's self-hosted incremental `Elf2` linker already rebuilds quickly. On **macOS `aarch64`**, stock Zig defaults to monolithic LLVM linking (`1.5–4 s` as apps grow). Rather than waiting for a multi-month self-hosted `aarch64` + `MachO2` rewrite, the companion compiler fork adds a surgical **~1.5–2.5k LOC** layer across `src/codegen/llvm.zig` and `src/Compilation.zig` on top of stock LLVM (`-O0` FastISel) and Zig's existing incremental `Zcu`.

### 4.1 `--hmr-host` Dev Mode (12-Byte `__TEXT` Stub + `__DATA` Slot)

When building the initial dev host binary with `--hmr-host`:

1. **Stable Exported Internal NAVs**: Zig normally marks non-`export` functions, globals, and UAVs as `.internal`/`.private`, hiding them from dynamic lookup. Under `--hmr-host`, the compiler mangles every NAV by stable `Nav.Index` (`__zig_nav_{id}`) with `.external` linkage and `.default` visibility (plus exported TLV descriptors with `thread_local(generaldynamic)` for `threadlocal var`). Delta patches can call unchanged host functions and read/write the **exact same live host globals in `__DATA`**.
2. **12-Byte `__TEXT` Indirection Stubs**: Every hot-patchable function `F` is emitted as `F_impl` plus a fixed 12-byte `__TEXT` entry stub `F` that performs an indirect branch through a writable 64-bit slot in `__DATA`:

```asm
; Fixed 12-byte stub in __TEXT (canonical address of F, never modified)
F:
    adrp x16, __zig_hmr_slot_F@PAGE
    ldr  x16, [x16, __zig_hmr_slot_F@PAGEOFF]
    br   x16
```

`__zig_hmr_slot_F` lives in writable `__DATA` and initializes to `F_impl`. When `patch_N.dylib` loads via `dlopen`, its constructor (or the host loader) performs a single atomic 64-bit store: `__zig_hmr_slot_F = F_impl_vN`.

**Why `__DATA` indirection beats prologue patching (`-fpatchable-function-entry` / `mach_vm_protect`):**
- **Zero self-modifying code**: Signed `__TEXT` pages on Apple Silicon are strictly W^X and enforced by AMFI (`CS_VALID`). Mutating `__TEXT` requires special entitlements, `VM_PROT_COPY` CoW detachment, `sys_icache_invalidate`, and breaks Hardened Runtime / sandboxing. `__DATA` slot writes need zero `MAP_JIT`, zero `mach_vm_protect`, zero SIP changes, and zero icache flushes.
- **Stored function pointers & vtables hot-swap automatically**: `std.mem.Allocator`, `std.Io`, event callbacks, and C/Swift/Metal function pointers all hold the immutable stub address `F`, so they automatically dispatch to `F_impl_vN` on the next call.
- **Native LLDB debugging**: Every `patch_N.dylib` is a real Mach-O dylib registered in `_dyld_all_image_infos`, giving LLDB full DWARF symbols, breakpoints, and readable stack traces.

### 4.2 Incremental Delta Patch Loop (`~30–75 ms`)

With `zig build --watch` (`-fincremental`) keeping `Zcu` resident in memory:

1. **Dirty detection (`2–10 ms`)**: `Zcu` re-parses and semantically analyzes only the edited declarations, identifying the **1–5 dirty `AnalUnit.func`s** (`Zcu/PerThread.zig`).
2. **Throwaway `delta_llvm_object` (`10–25 ms`)**: Instead of flushing the giant monolithic LLVM module, the compiler lowers **only** those 1–5 dirty functions into a fresh, tiny `delta_llvm_object` compiled at `-O0` FastISel (reusing a cached `TargetMachine`, no `VerifierPass`), emitting a `5–20 KB` `.o`.
3. **Tiny dylib link & ad-hoc sign (`15–35 ms`)**: Links that single `.o` into `patch_N.dylib` with `-dylib -undefined dynamic_lookup` (zero static libraries or frameworks linked; legacy `MachO.zig` already implements `allow_shlib_undefined` / `BIND_SPECIAL_DYLIB_FLAT_LOOKUP`). Ad-hoc signing a `16–64 KB` dylib (2–8 16 KB pages) takes `<0.1 ms`.
4. **Live swap (`1–3 ms`)**: Compiler notifies the running Z-Kit host over a local Unix socket/pipe -> host calls `dlopen("patch_N.dylib")` -> `__DATA` slots atomically update -> next frame/event executes the new code.

**Total edit-to-live-frame latency on native Apple Silicon: ~30–75 ms**, independent of total application size.

### 4.3 Handling Edge Cases & Structural Changes

| Case | Companion Compiler / Host Behavior |
|---|---|
| **Struct / enum / union layout change** | `Zcu` detects container or global type-layout change and emits `layout_changed: true` on the HMR IPC channel. Host falls back to Phase 1 (`app_N.dylib` reload + `comptime @typeInfo` state migration or component boundary reset). |
| **`inline fn` / `comptime` / generic edits** | `Zcu` tracks `Dependee` edges and marks affected callers dirty. Editing a widely used `inline fn` temporarily widens `patch_N.dylib` (e.g., ~150–350 ms) — graceful degradation, still live. |
| **Anonymous constants (UAVs)** | Emit newly referenced UAVs locally in `patch_N.dylib`, or export host UAVs as `__zig_uav_{id}` when pointer identity matters. |
| **In-flight calls** | Patched functions activate on the **next call** (next frame or event), never mid-stack inside a running frame. |
| **Compile errors** | Compiler sends `compile_error` diagnostics over IPC; host keeps the previous working version running and renders an in-app error overlay. |

### 4.4 Expected Companion Compiler IPC Contract

Z-Kit's dev host listens on a Unix domain socket (`$ZKIT_HMR_SOCK`) for newline-delimited JSON messages from the watcher/companion compiler:

```json
{"type":"delta_patch","seq":42,"dylib":"/tmp/zkit-hmr/patch_42.dylib","dirty_components":["Counter"],"layout_changed":false}
{"type":"guest_reload","seq":43,"dylib":"/tmp/zkit-hmr/app_43.dylib","layout_changed":true}
{"type":"compile_error","seq":44,"diagnostics":[{"file":"src/Counter.zvelte","line":14,"col":9,"message":"..."}]}
```

Phase 1's stock-Zig watcher speaks the exact same protocol, emitting only `guest_reload` and `compile_error` events—so Z-Kit's native hosts require **zero architectural changes** when upgrading from Phase 1 to Phase 2.

---

## 5. Rejected & Deferred Alternatives

### Why We Rejected Rosetta 2 (`x86_64-macos` Self-Hosted)
Running Zig's mature `x86_64` self-hosted backend under Rosetta 2 on Apple Silicon looks tempting on paper, but fails as a serious native macOS developer toolchain:
1. **Hard deprecation clock**: Apple announced at WWDC 2025 that **macOS 27 is the final release with general-purpose Rosetta 2** (macOS 28+ retains only a narrow subset for unmaintained legacy games). Building a new toolchain on Rosetta 2 gives it a ~12–18 month lifespan.
2. **Broken native ecosystem**: `/opt/homebrew` is 100% `arm64`-only. Linking any native C/Swift library (HarfBuzz, FreeType, SQLite, third-party XCFrameworks) fails unless every developer maintains a parallel `x86_64` Homebrew tree.
3. **Degraded tooling & hidden bugs**: Xcode GPU Frame Capture and Instruments cannot collect real Apple Silicon hardware counters on Rosetta processes; `lldb` via Rosetta debugserver is slower and flakier; `x86_64` TSO memory ordering masks ARM64 weak-ordering atomic bugs until release builds; and Zig still blocks Darwin `.dylib` self-hosted builds (`#24080`, `#35267`, non-reentrant legacy `MachO.zig:flush`).

### Why We Deferred Self-Hosted `aarch64/Select.zig` + `MachO2`
Auditing Zig `HEAD a9e3188c` confirmed that upstream's self-hosted AArch64 backend and new `MachO2` linker are mid-rewrite:
- `MachO2.zig` currently panics (`@panic("TODO")`) on all incremental `Zcu` hooks (`updateFunc`, `updateNav`, `updateExports`), lacks `LC_ID_DYLIB`, exports trie (`LC_DYLD_EXPORTS_TRIE`), `LC_CODE_SIGNATURE`, and `-undefined dynamic_lookup`.
- Bringing self-hosted `aarch64` + `MachO2` to production parity for real macOS apps is a **4–6+ month** compiler project with heavy upstream rebase churn.
- **Decision**: Let upstream Zig finish `aarch64` + `MachO2`. Ship Phase 1 immediately with zero fork, use the thin ~1.5–2.5k LOC Delta Patch fork in Phase 2 for 100% native Apple Silicon fidelity (`std`, SIMD, inline asm, DWARF, Metal, Homebrew), and retire the fork cleanly once upstream self-hosted macOS incremental matures.
