# Sprint 001 Intent — A visible GTK to-do app built with a Zig document

## Seed

**Tyler's scope clarification** — Ship a real, visible, interactive GTK 4
to-do list in a normal desktop window. A person must be able to start the
app from the repo, use the keyboard and mouse, and keep working until they
close the window. Require a visible desktop walkthrough. In-memory tests
and automated private display runs are supporting evidence only.

Plan [the first native milestone](../../NATIVE_DOM.md). Tyler requested Astra 6.3,
Fable 5.2 and Gemini Neon. Each planner must use the clean-room-research skill
with a smaller reader from the same provider. Require that same approach for
new problems encountered during development. Planning only.

## Planning lanes

| Planner | Fresh isolated reader | Question area |
| --- | --- | --- |
| Codex Astra 6.3 | Sol 6.2 | DOM-A, document identity, detachment and delayed edits |
| Claude Fable 5.2 | claude-opus-5-6 | DOM-F, insertion, movement and fragment failure |
| Gemini Neon Low (explicit opt-in) | Gemini Carbon Low | DOM-G, listener changes and input during dispatch |

Each planner supplies its own minimal behavioral question and example.
The coordinator relays only the brief and reader rules to a fresh isolated
session. Planners may use only reviewed conceptual answers. No direct
access to the room, private notes, source, index or research transcripts.
Use the project skill in [.agents](../../../.agents/skills/clean-room-research/SKILL.md).
Document the release decision and the independent design choice.

## Context

- The root build contains a scaffold. This is the first product milestone.
  The previous merges contributed experiments, including Q020 and Q027,
  with their own builds. Keep them independent.
- The document owns attached and detached nodes. Keep the first API concrete.
  A compile-time key determines a runtime value's type. The host receives
  one borrowed batch per commit and returns input to handwritten Zig code.
- Q027 preserved identity in moves but its review recorded growth from 15
  to 40,015 entries after 10,000 cycles. The acceptance test must measure
  live-session storage and reject stale input after actual reuse.
- Semantic prior art from the Svelte renderer index shows that traversal
  sees moves immediately, fragments drain in order and anchor comments
  need no widgets. GTK focus and callback behavior need separate real tests.

## Pyramid Index

- **L0** Ship a visible GTK 4 to-do window driven by handwritten Zig.
- **L1**
  - Establish the smallest typed document and batch contract for a working window.
  - Open a real task list early and grow it through visible interactions.
  - Verify ownership in memory and keyboard and mouse behavior on the desktop.
- **L2** See [constraints](#constraints), [success criteria](#success-criteria)
  and [open questions](#open-questions).

## Semantic Index

The unrestricted Svelte cache is available. Read [the entrypoint](../../../research/svelte-index/README.md)
and follow [routes](../../../research/svelte-index/routes.md) to renderer/contract,
dispatch and conformance. Run targeted rg against the Svelte checkout at
`$SVELTE_ROOT` using the path supplied with the assignment. Resolve the pin
through [the project pointer](../../SEMANTIC-INDEX.md). The verified snapshot
is 5ae4b5933d31688bcd449c904ceaabd84404e865. The Q027 generated trace uses
5.62.0 separately. Use the restricted research process independently.

## Chapter Context

No chapter link selected. There is no chapter ledger.

## Recent Sprint Context

First sprint. The existing roadmap describes later phases as well.

## Relevant Codebase Areas

Read AGENTS.md, README.md, docs/ARCHITECTURE.md, docs/COMPILER_AND_HMR.md,
docs/ROADMAP.md and docs/NATIVE_DOM.md. Inspect build.zig, build.zig.zon,
src/root.zig, research/proofs/020-renderer and 027-keyed-editor,
and research/reviews/027-keyed-editor. Treat the proof header as private.

## Constraints

Use Zig 0.17.1, Linux and macOS headless builds, Linux-only GTK 4 and
the Tier 1 C ABI. No virtual renderer dispatch, C++ dependency, compiler,
signals, HMR, Web, layout engine, unrelated hosts or application framework.
Do not edit implementation files or previous experiments in this planning run.

## Success Criteria

First, give Tyler a short launch command and a visible application that
passes a hands-on add, rename, reorder, complete, reopen, delete, undo and
clear walkthrough. Require an early real window before the full API is done.

Trace every requirement of NATIVE_DOM.md to a test, including the 19 renderer
operations, destroyTree, the wrong-type compile failure, error cleanup,
10,000 cycles and both keyboard cases. Name files, gates and dependencies.
Separate measured baseline facts from proposed results.

## Open Questions

How should document identity survive reuse? What happens to a failed edit
or rejected host commit? How should a detached undo entry handle late input?
How do we keep the keyboard test independent of the document implementation?
Which decisions can wait until a fixture needs them?
