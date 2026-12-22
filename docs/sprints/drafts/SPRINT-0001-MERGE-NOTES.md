# Sprint 0001 merge notes — The GTK todo list

## Planning lanes

Tyler explicitly requested all three planners, including Gemini. Each
read the [current skill](../../../.agents/skills/clean-room-research/SKILL.md)
and selected a question before drafting. The coordinator relayed each
question to a fresh reader in the separate read-only workspace, passed
the answer straight back and resumed the same planner for both the draft
and the review of its two peers.

| Planner | Reader | Artifacts |
| --- | --- | --- |
| Astra 6.3 (`gpt-6.3-astra`) | `gpt-6.2-sol` | [Draft](SPRINT-0001-CODEX-DRAFT.md) · [Critique](SPRINT-0001-CODEX-CRITIQUE.md) |
| Fable 5.2 (`claude-fable-5-2`) | `claude-opus-5-6` | [Draft](SPRINT-0001-CLAUDE-DRAFT.md) · [Critique](SPRINT-0001-CLAUDE-CRITIQUE.md) |
| Neon (`gemini-4-neon-low`) | `gemini-4-carbon-low` | [Draft](SPRINT-0001-GEMINI-DRAFT.md) · [Critique](SPRINT-0001-GEMINI-CRITIQUE.md) |

All three planners ran in the actual checkout via `agent`. The first Sol
session could not read the index. A fresh Sol session succeeded with native
read-only access. Carbon ran through `agy` directly after the wrapper could
not start it in the read-only mount. Opus reported a shell limitation and
read the material using its file tools. Treat the [three takeaways](../../../research/clean-room.md)
as design leads to test independently. No upstream behavioral test results
are claimed.

The [new intent](SPRINT-0001-INTENT.md) supersedes the
[aborted intent](aborted-001-intent.md). Only fresh drafts and
critiques enter this merge. The ledger helper uses four digits for YAML
sprint IDs. This is the first sprint, with no chapter link.

## Claude draft strengths

Fable identified the gap between reordering siblings and moving a widget
between containers. It proposed testing that distinction early, and checking
both the fragment and the pending batch after every failed allocation.

## Codex draft strengths

Astra made Add and rename the first visible checkpoint. It distinguished
the lifetime of a node from the lifetime of an input addressed to it,
specified an Undo fallback when a neighbor disappears and included host
storage in the reuse test.

## Gemini draft strengths

Neon made listener mutation observable during dispatch, included the
explicit checkbox control and placed the typed negative compilation case
beside the portable behavior tests.

## Consensus themes

All three planners want a real early window, document-owned generational
storage, typed attributes, a borrowed Tier 1 batch and a separate portable
test gate. Both reviewers of Astra favored its early editable window.
Both reviewers of Fable endorsed reservation before fragment transfer.
Both reviewers of Neon identified useful listener mutation checks.

## Valid critiques accepted

- Require the interface and recording fixture before the first live edit.
  Probe cross-section focus early alongside the required sibling cases.
- Compare pending payloads as well as length on an insertion failure.
  Deliberately reject a host batch after partial application.
- Destroy and recreate rows for storage testing. Detach and Undo exercise a
  different lifetime. Check the host table as well as Zig slots.
- Use a native key injector with readiness and timeout, and perform a
  separate desktop walkthrough. Do not make Tyler the only possible tester.
- Add package paths, compile-error fixtures in the portable gate and
  a requirement-to-test table. Zig 0.17.1 exposes `Compile.expect_errors`.

## Critiques rejected

- Treating nested dispatch as a requirement for synchronous recursion adds
  lifetime risk. Queue owned input and test ordering. Leave listener storage
  private until the tests demonstrate a need for more machinery.
- Translating invisible anchors entirely in C would force GTK to maintain
  a second logical tree. Translate at the batch encoder so the public
  document keeps insert-before semantics.
- Cross-section focus has less evidence than sibling reorder. Start with two
  containers and measure the result before complicating section traversal.
- Do not infer delayed input semantics across Undo from Q027's same-key
  replacement example. That example exercises a different lifetime.

## Interview refinements

Tyler explicitly required a real interactive window. A title and a button
alone would miss the point. The two follow-up choices concern cross-section
focus and a pre-delete edit arriving after Undo. Pending confirmation, the
plan measures cross-section focus and drops old edits after Undo. These
are proposed defaults, separate from the required sibling focus checks.

## Final decisions

Use `zig build run-todo` for normal desktop use. Put the GTK host outside
the portable module, keep the negative compilation check in `zig build test`,
and add a separate `test-gtk` target. Make a rejected commit fatal for this
milestone. Preserve a pending Undo entry when clearing attached completed rows.
Repeat the clean-room process for new problems during implementation.

The [merged sprint](../SPRINT-0001.md) remains planned pending Tyler's approval.
