# Sprint 0002 intent — Write and run the native todo app in ZUI

## Seed

Take over the renderer discussion and plan the [ZUI v0.1 subset](../../ZUI.md)
against the current native DOM. Identify the missing APIs. The saved
specification at `b034a2f` supersedes the earlier read-only list sketch.
Deliver a plan. Implementation and desktop acceptance follow separately.

## Planning lanes

Use `agent` for Astra 6.3, Claude Fable 5.2 and Gemini Neon High as requested
in the handoff. Each designer asks at least five questions through the
[clean-room workflow](../../../.agents/skills/clean-room-research/SKILL.md).
The coordinator routes each question to a fresh read-only Sol 6.2 reader,
returns its plain-English answer directly and logs the takeaway. Keep source
and index isolated. Each designer also consults the unrestricted cache,
drafts independently, then reviews both peer drafts.

## Pyramid Index

- **L0** Replace the handwritten GTK todo builder and handlers with one compiled ZUI file.
- **L1**
  - Generate Zig that calls the existing document directly.
  - Specify the missing DOM and GTK contracts before splitting implementation.
  - Check lifetimes, identity and native behavior on the same generated module.
- **L2** [Context](#context) · [Constraints](#constraints) · [Success criteria](#success-criteria)

## Context

- At `5d72283`, the build shares a handwritten `todo` module between the
  recording tests and desktop session. Native probes depend on its row
  accessors, markers, fields and edit counters.
- The document already owns generational handles, attributes, fragments,
  attachment stamps, listener cleanup and a serialized commit queue.
  Listener eligibility is target-only. GTK encodes field activation as a click.
- [Sprint 0001](../SPRINT-0001.md) is still in progress. Its
  [evidence](../../native-todo.md) separates private Sway from an ordinary
  desktop and macOS cross-compilation from execution. Preserve that distinction.
- The Svelte renderer contract separates placement, removal and listener
  ownership. Snippet declarations can be called from script. Input tests need
  selection and the next keystroke as well as the displayed value.

## Semantic index

Available. Read the [entrypoint](../../../research/svelte-index/README.md)
and [routes](../../../research/svelte-index/routes.md), open relevant leaves,
then inspect cited lines and run targeted `rg` searches in the pinned Svelte
snapshot at `$SVELTE_ROOT` supplied in the assignment. See the
[cache configuration](../../SEMANTIC-INDEX.md). The index check resolved
287 ranges and returned all 28 expected first choices.

## Chapter context

No chapter selected. This repository has no chapter ledger.

## Recent sprint context and relevant code

Read Sprint 0001 and its blocker record. Inspect `src/native/{document,events,batch}.zig`,
`include/zvelte_sdk.h`, `hosts/gtk/host.c`, `examples/todo/{app,main}.zig`,
`build.zig`, `tests/native/` and `tests/gtk/`. Prefer runnable code to earlier
architecture sketches. Look at Q020, Q027 and Q028 for focused precedents.

## Constraints

Follow AGENTS.md and the architecture, compiler/HMR and roadmap documents.
Freeze interfaces, ABI checks and golden fixtures first. Use stock Zig 0.17.1,
a host build tool, separate State and mount, explicit writes, the concrete
document and the existing batch boundary. Scope ends at the saved spec.
No reactivity, template control flow, cross-file components or new host.

## Success criteria

Plan a complete Todo.zui with local typed snippets, four bubbling event types,
lookup and explicit edits. Include a generated counter, negative diagnostics,
failure injection, independent desktop and portable proof, real keys, Undo,
cross-section observations, bounded 10,000-cycle reuse and caption rebuild.
Make each dependency and handoff testable. Preserve all gates in the spec.

## Open questions

- Which additions belong in the document and which can the compiler deliver in parallel?
- How do by-value events stop propagation safely across listener mutations?
- How can keydown preserve normal typing, one Enter submit and edit batch counts?
- How will generated code keep authored diagnostics and the existing probe coverage?
