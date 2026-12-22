# Sprint 0002 merge notes — ZUI v0.1

## Planning lanes

The renderer discussion requested Astra 6.3, Fable 5.2 and Gemini Neon High
through `agent`. All three provided drafts and reviewed the two peers.
Neon wrote its draft before the CLI timed out during revision. Its review ran in a fresh session. Each designer posed five questions.
Fifteen independent Sol 6.2 readers worked in the read-only clean room.
The [research log](../../../research/clean-room.md) records the takeaways.

| Designer | Draft | Peer review |
| --- | --- | --- |
| Astra 6.3 | [Plan](SPRINT-0002-CODEX-DRAFT.md) | [Review](SPRINT-0002-CODEX-CRITIQUE.md) |
| Fable 5.2 | [Plan](SPRINT-0002-CLAUDE-DRAFT.md) | [Review](SPRINT-0002-CLAUDE-CRITIQUE.md) |
| Neon High | [Plan](SPRINT-0002-GEMINI-DRAFT.md) | [Review](SPRINT-0002-GEMINI-CRITIQUE.md) |

Astra and Neon consulted the pinned Svelte snapshot directly. Fable could
read the index but its session blocked direct cache access and file writes.
The coordinator supplied targeted search excerpts from the same snapshot
and saved Fable’s returned text. The drafts record proposals. The
[merged plan](../SPRINT-0002.md) governs execution.

## Draft strengths

- **Astra** specified a single listener cutoff, rejection of stale input,
  preflight of incoming IDs and the Undo successor fallback.
- **Fable** called out the fallible destruction path, relative imports from
  generated files and the need to probe Enter before committing to an ABI.
- **Neon** separated the compiler and native work, proposed a key controller
  and called out existing probes that read application state.

## Consensus and accepted critiques

Freeze contracts and small golden fixtures before parallel work. Keep one
generated module for all consumers. Migrate tests in the same change as
the application. Count Add invocations, edits and batches separately.
Preserve markers and application counters so comparisons stay meaningful.

The [renderer contract](../../../research/svelte-index/renderer/contract.md)
supports moving existing nodes and keeping listener ownership explicit.
At Svelte `5ae4b593`, `SnippetBlock.js` lines 94–100 explain script access.
The custom renderer path in `events.js` lines 67–82 calls handlers directly.
Native bubbling is a ZUI requirement. The [input notes](../../../research/svelte-index/platform/input.md)
motivate testing the next key as well as selection.

## Critiques rejected

- An entry activation cannot identify the key pressed. Probe a real key
  path and keep keyboard and checkbox payloads distinct.
- Avoid relying on `errdefer doc.destroyTree(root)`. It can allocate and
  misses unlinked children. A new public discard operation would require a
  second lifetime contract. Existing document teardown covers both cases
  when construction errors terminate the session.
- A connected move keeps the original event path. Detach followed by Undo
  invalidates it. The clean-room comparison also allowed later listener
  additions in some passes and synchronous nested events. Preserve ZUI’s
  stricter cutoff and the document’s existing queue.

## User direction and final decisions

Coding agents own the entire sprint, including the gaps in the current
native implementation. Keep one sprint and use the simplest failure
path. Propagate errors to the session owner and run ordinary teardown
while State remains valid. ABI v2 is proposed for the first contract review.

## Baseline checked during planning

At `5d72283` on Linux x86-64 with Zig 0.17.1 and GTK 4.24.2, the handwritten
application passed all 12 portable tests and both GTK tests under private
Sway. Both same-section probes and Undo produced `hXo` at caret 2 with one
accepted edit and one batch. Undo advanced the attachment from 1 to 2 and
rejected the old edit. The cross-section probe kept editor 24 and selection
[1,4) but lost focus. Typing left `hello` unchanged and delivered zero edits.
These measurements establish the comparison for the generated app.

Commands used were `zig build test --summary all`,
`python3 tests/gtk/keyboard.py --native`, `zig build test-gtk-keys` and its
`-Dkeyboard-move=undo` and `-Dkeyboard-move=cross` variants. No ordinary
desktop walkthrough or macOS run was attempted for this plan.
