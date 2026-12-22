# Critique of Peer Drafts (SPRINT-0001)

## 1. Codex Draft (`SPRINT-0001-CODEX-DRAFT.md`)

**Architecture & Completeness:** Strong, pragmatic architecture with clean module boundaries (`src/native/`, `hosts/gtk/`, `include/zvelte_sdk.h`). Its standout contribution is **attachment generation** for native input, directly informed by its clean-room reader: detaching a subtree invalidates outstanding input even if the subtree is later reinserted via Undo, while attached moves preserve it. It also specifies Undo successor fallback (appending at section end if the saved successor was removed).

**Ordering & Feasibility:** Excellent Phase 1 ("Open the window"): it reaches a real, interactive desktop window with typing, Add, and rename immediately, rather than deferring interactivity to later phases. Four phases are realistic and tightly scoped.

**Risks & Acceptance Criteria:** The DoD is thorough—notably measuring **both logical and host table capacity** across 10,000 remove/restore cycles and separating Tyler's manual walkthrough from automated Wayland/Sway keyboard checks.

**Concrete Gaps & Resolutions:**
- **Mid-dispatch listener mutation & nested dispatch:** Mentioned in one sentence ("snapshot the registration cutoff... defer reclamation"), but lacks a concrete data structure or dedicated test for `removeEventListener`/`destroyTree` during dispatch. *Resolution:* Adopt intrusive lists with tail-sentinel snapshotting and `dispatch_depth` tombstones, plus a dedicated re-entrancy test.
- **Cross-section focus risk:** Deferred to Open Questions instead of probed early. *Resolution:* Run a quick Phase 1 check on cross-section focus behavior.
- **Batch count assertion & observation separation:** Does not explicitly assert `apply_ops == 1` per commit in DoD, and blends Q020/Q027 observations into Overview. *Resolution:* Add an explicit `apply_ops` counter assertion and a short "Earlier observations vs. planned results" block.

---

## 2. Claude Draft (`SPRINT-0001-CLAUDE-DRAFT.md`)

**Architecture & Completeness:** Crisp, contract-first design. Its strongest reusable idea is **all-or-nothing `insert` with pre-reservation**, informed by its clean-room reader: validate all preconditions, reserve op-list capacity for every fragment child, then link so nothing can fail mid-transfer. Its 5-child fragment OOM sweep across every allocation index is an ideal test. It also cleanly separates earlier Q020/Q027 observations from planned results and includes a requirement traceability table.

**Ordering & Feasibility:** Phase 1 wisely probes cross-section focus early and proposes a clever fallback (one `GtkBox` holding both sections with comment anchors so every move is a same-box reorder). However, Phase 1 only renders hardcoded rows, delaying a truly interactive desktop experience until Phase 4.

**Risks & Acceptance Criteria:** Strong DoD with an explicit `apply_ops` call-count assertion, small-width generation wrap test, and clear separation of automated vs. manual desktop walkthroughs.

**Concrete Gaps & Resolutions:**
- **Delayed input across detach + Undo:** Validates only slot generation on dispatch. Because `remove` preserves the slot and generation, a stale event queued before deletion could still mutate the row after Undo. *Resolution:* Adopt Codex's attachment generation and its detach-undo-stale-edit test.
- **Mid-dispatch listener mutation:** Queues GTK events during `apply_ops`, but does not address a Zig handler calling `removeEventListener`, `addEventListener`, or `destroyTree` mid-dispatch. *Resolution:* Add `dispatch_depth` deferred tombstones and a nested-dispatch test.
- **Host-side storage bound & layout:** The 10,000-cycle test checks only Zig slot count, not GTK widget table growth, and placing `gtk.c` under `apps/todo/` couples the host to one example. *Resolution:* Measure host table capacity too, and keep the host under `hosts/gtk/` (or `src/host/`) with `include/zvelte_sdk.h`.

---

## Summary of Best Reusable Synthesis

Merge **Codex's interactive Phase 1**, **attachment generation**, and **host+logical 10k-cycle capacity check** with **Claude's all-or-nothing pre-reserved `insert` + OOM sweep**, **Phase 1 cross-section focus probe**, **single-`apply_ops` assertion**, and **requirement traceability table**, backed by **depth-counted tombstone listener dispatch**. This delivers a visible, interactive desktop app early while closing every lifetime, re-entrancy, and allocation-failure gap.
