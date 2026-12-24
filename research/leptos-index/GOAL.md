# Goal · Prove a faithful Leptos port through a real map application

**Deliverable** — One reviewed, source-backed report and its supporting Markdown checklists. The research is finished when another team can pick a subsystem, find its upstream behavior, inspect a meaningful Maps workflow and decide whether the port preserved that behavior.

## Scope of the bet

Use Leptos as the design authority for the first port. Preserve internal divisions, public concepts, operation names, timing and surprising edge cases wherever Zig permits. Prefer a temporarily awkward translation over a premature redesign. Keep an explicit record of each necessary change and its evidence. Separate allocator placement, borrow lifetime, thread safety and cleanup decisions from later ergonomic choices.

Target a self-contained Zig 0.17.1 reactive library with a substantial OpenStreetMap-based desktop trip planner as its first client. The client uses ordinary Zig. No ZUI compiler, Z-Kit renderer or browser stack is a prerequisite. Leave room for a second application with different stresses, such as a spreadsheet, using the same public API. Revisit upstream minor releases by comparing old and new behavior before adapting Zig.

## Research checklist

- [x] Freeze the [common brief](brief.md) and source pin. Give Claude the full mapping and planning task independently, in parallel with Codex.
- [x] Build both maps. Index every file of the reactive graph, stores and companion store macro, including tests and package metadata. Supply multiple routes through the same evidence, by source, behavior and lifetime.
- [x] Check citations and retrieval, including cross-subsystem queries. Keep a lightweight Markdown coverage record. Distinguish source coverage from proven behavior.
- [x] For every subsystem define a feature, an independent manual walkthrough, a counterexample or observable failure, evidence that the library does the work, and one to three specific Zig risks. Make limits of visual evidence explicit.
- [x] Derive an implementation order from the maps. Each increment starts with something people can do in Maps and ends with a decision to proceed or revise. Include the earliest useful subset and defer unrelated features.
- [x] After both independent plans exist, have Claude critique Codex and Codex critique Claude. Preserve the critiques, check contentious claims against the pin and record dispositions.
- [x] Synthesize a single readable report, link both independent studies and reviews, verify links and source coverage, and run the repository gate.
- [x] Give the user a concise handoff for discussion, with limitations and decisions still open.

## Boundaries

Only Markdown research belongs in the checkout. Keep the token cache read-only. No implementation, code examples, automated acceptance tests, new indexing software, or change to the existing ZUI sprint. A future human or agent should use the real application and inspect its library usage. A passing unit suite, plausible pixels, or a checked source inventory alone cannot certify a port.

## Handoff

[Final synthesis](../leptos-port.md) · [Codex index](README.md) · [Claude index](../leptos-reviews/claude-study/README.md) · [Codex critique](../leptos-reviews/codex-on-claude.md) · [Claude critique](../leptos-reviews/claude-on-codex.md)

The completed marks above concern the research only. The application evidence is outstanding. First decide whether an independent viewer can subscribe, update and retire cleanly through the public API. Leave allocator failure policy, executor integration and generated field ergonomics subject to evidence in the proposed increments.

### One-minute briefing for our next conversation

I'd bet on the Leptos design. Keep its internal divisions even when the first Zig version feels a little awkward. The first thing I'd want to see is a small map with a live overview. Pan it. Hide the coordinates. Close the overview, take your hand off the mouse and see whether the last sleeping task actually goes away. Then switch the start of a trip from GPS to a pin at exactly the same spot. Nothing should move. Walk down the street. If the route follows you, the library got the first picture right and the dependencies wrong. Those two demonstrations tell us early whether we can trust cleanup and changing dependencies. Then I'd build the itinerary editor, where deleting a stop can leave a perfectly plausible stale value on screen even in Leptos. That's where we learn what the app itself has to own.
