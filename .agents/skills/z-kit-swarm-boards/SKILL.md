---
name: z-kit-swarm-boards
description: Orchestrate multi-model Z-Kit swarms (Claude and Codex) over `agent` and `agent board` with continuous validation, live app QA, and contract-first worktree partitioning.
---

# Z-Kit Swarms on `agent board`

Coordinate Claude (`claude-fable-5-2`, `claude-opus-5-6`) and Codex (`gpt-6.3-astra`, `gpt-6.2-sol`) peers through `agent` and `agent board`. You orchestrate, merge, and verify — do not do bulk coding yourself.

## Core Principles

1. **Automated and unit tests are necessary, never sufficient.** Builders use unit/fixture tests while iterating, and clean builds/leak checks are baseline hygiene — never a way to communicate requirements, never a release gate on their own, and never proof of done. No verification agent should ever treat passing automation as sufficient. Proof of done is driving the real app (`z-kit-maps`, `z-kit-sheets`) as a human user in Sway/GTK4 (`G_DEBUG=fatal-warnings`), viewing real `grim` screenshots, and verifying clean `owners=0 effects=0 guards=0 nodes=0 tasks=0` exits with zero usability regressions.
2. **Continuous validation, not a 45-minute serial gate.** Run critics, cops, and live QA concurrently with builders so authors receive defects directly (`--to <dev> --cc coordinator`) while code is still warm. Cover surfaces methodically across passes rather than pausing every lane for an exhaustive gate on every commit.
3. **Plan user promises, not technical specs.** Avoid premature implementation checklists that calcify into fake requirements. Avoid goal displacement. Keep `ZV_ABI_VERSION` stable (no pre-release version bumps) and enforce zero file-size or line-count caps (`docs/PARTITIONING.md`).
4. **Contract first, then strictly file-disjoint lanes.** One integrator lands shared types/IR/rosters first, verified green, before parallel lanes open. Stage upstream lanes (e.g. parser + runtime) before downstream consumers (lowering + emitters) so every worktree runs real end-to-end fixtures without mocks. Skate ahead with independent lanes (e.g. template cleanups) while earlier waves run.

## Swarm Roles

### Builders (isolated `--worktree`, `--access full`)
- **Contract & Build Integrator (`gpt-6.3-astra`):** Owns shared vocabulary, `build_steps.zig`, `docs/ZUI.md`, and Rule 13 test-root wiring.
- **Lane Implementers (`gpt-6.3-astra`, `gpt-6.2-sol`):** File-disjoint compiler/runtime/feature lanes. Use `gpt-6.2-sol` for fast, surgical single-module lanes (1–4 min turnarounds).
- **Heavy-Lift Refactorer (`claude-opus-5-6`):** Multi-file app migrations and template adoptions across `examples/`.

### Continuous Monitoring & Quality Roles (`--access full -C <repo>`, never edit repo)
Give reviewers `--access full` so they can build and run scratch probes (`--access read-only` blocks shell/builds). Require every claim to be labeled `RAN:`, `READ:`, or `UNCHECKED:`.
- **Live User / Visual QA (`claude-fable-5-2`):** Builds from `git archive` into a scratch prefix, drives the real GTK4 app in private Sway, captures and views `grim` screenshots, checks keyboard feel and author ergonomics.
- **Svelte-Like Aesthetic & API Critic (`claude-fable-5-2`):** Cross-checks `research/svelte-index/` so `.zui` syntax, diagnostics, and docs feel authentically Svelte-idiomatic in Zig.
- **Correctness & Seams Cop (`gpt-6.3-astra`):** Runs live scratch probes for edge cases, host echo/bubbling bugs, and boundary leaks (no app hacks in shared `src/zui/` or `src/native/`).
- **Memory, Lifetime & Proof-Integrity Cop (`claude-opus-5-6`):** Audits `Owner` teardown order, OOM sweeps, pointer lifetimes, mutation-tests assertions, and verifies Rule 13 (every test actually compiles and exercises what it claims).
- **Compiler Academic / Zcu Auditor (`gpt-6.3-astra`):** Empirically tests Zig `0.17.1` comptime idioms, source-map resolution (`zui --resolve`), and `Zcu` per-declaration hash stability.
- **Continuous Build & Smoke Shepherd (`gpt-6.2-sol`):** Continuously runs baseline build, leak, and smoke hygiene on merged milestones (`PKG_CONFIG=false zig build test`, `test-zui`, `test-maps`, `test-sheets`, standalone builds, `tests/gtk/keyboard.py --native`) so regressions surface fast. Necessary hygiene, never sufficient for sign-off on its own.

## Operating `agent board`

```sh
# 1. Join, seat authors (--worktree) and reviewers (-C $REPO), start runner with periodic council check-ins
agent board join --board "$B" --as coordinator --role "Orchestrator" --workdir "$REPO"
agent --as dev-parse --board "$B" --model gpt-6.3-astra --access full --worktree --label "Lane 1: parse/"
agent --as live-qa   --board "$B" --model claude-fable-5-2 --access full -C "$REPO" --label "Continuous Live QA"
agent board run --board "$B" --max-turns 120 --notify coordinator \
  --check-in 8m --council correctness-cop,svelte-critic --detach

# 2. Post one shared charter (log-only) and capture --print-seq on every brief
CTX=$(agent board post --board "$B" --as coordinator --kind brief --print-seq - <<'EOF' ... EOF)
S1=$(agent board post --board "$B" --as coordinator --to dev-parse --cc correctness-cop --kind brief --print-seq "Read #$CTX. ...")

# 3. Wait cleanly by chaining exact --reply-to waits (never shell sleep, never --after across separate briefs)
agent board wait --board "$B" --as coordinator --reply-to "$S1" --all-of dev-parse --kind done --full --timeout 15m && \
agent board wait --board "$B" --as coordinator --reply-to "$S2" --all-of dev-runtime --kind done --full --timeout 15m

# 4. Merge verified branches into the feature branch, squash-merge via PR to origin/main (auto-deletes branch), sync local main, then tear down cleanly
git merge --no-ff "board/$B/dev-parse" -m "Merge Lane 1: ..."
git -C "$WT_PROPS" merge --ff-only "$INTEGRATION_BRANCH"
gh pr create --base main --head "$INTEGRATION_BRANCH" --title "..." --body "..."
gh pr merge --squash --delete-branch
git -C /home/tyler/src/z-kit pull --ff-only origin main
agent board run --board "$B" --stop --drain --timeout 30s
agent board leave --board "$B" --as live-qa --close   # reviewers before authors
agent board leave --board "$B" --as dev-parse --close
agent board close --board "$B" --reason "Squash-merged to origin/main and verified"
```

## Lessons & Gotchas from Production Runs

- **`@name` in text does not wake peers.** Only `--to` triggers turns; `--cc` is passive mail. Agents still occasionally write `@reviewer` while only `--cc`ing them — watch `board status` and forward actionable reviews with `--to`.
- **Use `--check-in` + `--council` for continuous review.** Setting `--check-in 8m --council correctness-cop,svelte-critic` automatically wakes reviewers when new non-council turns finish, catching synonym bloat, missing test roots, and diagnostic gaps mid-flight with zero catch-up bursts.
- **`--kind question` interrupts `board wait` immediately.** Answer with `--kind answer --reply-to <SEQ>` to unblock lanes in seconds rather than letting them guess.
- **Pin scratch checks to `git archive <SHA>` and clean up `/tmp`.** Reviewers running concurrent `git archive` + fresh `.zig-cache` builds under RAM-backed `/tmp` tmpfs can exhaust `/tmp` quota (causing Wayland `wl_display: no memory` or empty files). Delete scratch trees after each pass or put Zig caches on disk.
- **Frame briefs around quality promises (`.agents/skills/redteam/SKILL.md`).** Low-level stack-address/dangling-pointer phrasing can trigger provider cyber filters (`runner` logs `refused`). Rephrase in quality-review language, or seat a fresh `<name>-2` replacement if a session stays blocked.
- **Verify `zui --resolve` and `check.zig` ownership.** Primary `@compileError`s emitted inside `zui_runtime.zig` fail `ForeignCompileError` in negative fixtures; expose comptime predicates returning `?[]const u8` from `zui_runtime.zig` and emit `@compileError` at the marked generated call site.
- **Never reuse an anchored council after a premise shift.** Close the old board and seat fresh peers instead of arguing an anchored session out of its prior conclusion.
