# Sprint 0001 intent — A real GTK todo list driven by a Zig document

## Seed

Plan [the first native milestone](../../NATIVE_DOM.md). Tyler wants a
**real, visible, interactive todo list** in a normal desktop window.
The person who launches it can type, click, change their mind and keep
working until they close it. A private display or a headless test alone
cannot satisfy that requirement. Deliver a plan only in this run.

## Planning lanes

Tyler requested three independent planners and a smaller same-provider
reader for each. Gemini is explicitly enabled.

| Planner | Reader | Initial research topic |
| --- | --- | --- |
| Astra 6.3 | Sol 6.2 | Identity, detachment, retirement and delayed edits |
| Fable 5.2 | claude-opus-5-6 | Insertion, movement, fragment validation and failure |
| Gemini Neon Low | Gemini Carbon Low | Changing listeners and nested input during dispatch |

Every planner must read the [rewritten clean-room skill](../../../.agents/skills/clean-room-research/SKILL.md).
Send just your own general question through the coordinator to a fresh
read-only reader in the separate room. Ask it to look up Lightpanda and
explain the general algorithm in plain English or say why it is blocked.
The coordinator returns the answer directly and logs a line per question.
No project code or chat goes into the room. Its source and index stay there.
Apply this same process to additional problems during development. Keep
all implementation and tests independent. Ignore the aborted run.

## Pyramid Index

- **L0** Make the first Zig document useful in an actual GTK window.
- **L1**
  - Establish the smallest typed API and batch contract for a visible first feature.
  - Build task editing, movement, one undo and permanent clearing through that API.
  - Check lifetime, real input and visible desktop behavior separately.
- **L2** See [context](#context), [constraints](#constraints) and
  [success criteria](#success-criteria).

## Context

- The root module is a scaffold. All research proofs have independent builds.
- Q020 covers the nineteen operation names. Its GTK experiment distinguished
  an in-place move from detach and reinsert by checking keyboard focus.
- Q027 kept editor identity through reorders. Its review grew a logical table
  from 15 to 40,015 slots in 10,000 cycles. Measure reuse during the session.
- Semantic prior art shows that logical traversal sees edits immediately,
  fragments drain in order, anchors may be invisible, and listeners need a
  teardown policy. GTK can call back during a programmatic change.

## Semantic Index

Available. Follow [the Svelte index](../../../research/svelte-index/README.md)
and [routes](../../../research/svelte-index/routes.md) to renderer/contract,
dispatch and conformance. Run targeted rg searches against the unrestricted
Svelte snapshot at `$SVELTE_ROOT`, supplied in each assignment. See
[the pin](../../SEMANTIC-INDEX.md). Q027 used 5.62.0 separately.
Only the isolated reader uses the restricted research cache.

## Chapter context

No chapter selected. There is no chapter ledger.

## Recent sprint context

First sprint. The aborted planning attempt has no completed sprint.

## Relevant codebase areas

Read AGENTS.md, README.md, docs/ARCHITECTURE.md, docs/COMPILER_AND_HMR.md,
docs/ROADMAP.md and docs/NATIVE_DOM.md. Inspect build.zig, build.zig.zon,
src/root.zig, research/proofs/020-renderer and 027-keyed-editor and
research/reviews/027-keyed-editor. The proof header is private.

## Constraints

Use Zig 0.17.1, pure Zig for the document, Linux-only GTK 4 and one
borrowed Tier 1 batch per commit. Keep the root tests display-free on
Linux and macOS. Respect the explicit exclusions in NATIVE_DOM.md.
Keep this experiment independent of the compiler and signals.

## Success criteria

Show a visible window early. Give Tyler a launch command, a real desktop
walkthrough and independent keyboard tests. Trace all requirements of
NATIVE_DOM.md to checks including all nineteen operations, destruction,
negative compilation, allocation failure, bounded reuse and both focus
cases. Separate earlier observations and planned results.

## Open questions

What is the smallest useful first window? How do we preserve focus, prevent
input echoes and reject stale work across undo and storage reuse? What
happens if an allocation or a host commit fails? What must be tested with
actual native input?
