# Prove the Zig reactive library through GTK Maps

Build one useful desktop app alongside a standalone Zig port of Leptos. Preserve upstream modules, API shape and behavior. Document necessary ownership and allocation changes. Use handwritten Zig and GTK, independent of ZUI. Keep the graph on the UI thread initially.

## 1 · Browse a neighborhood

1. Start with local, attributed OpenStreetMap streets and cafés. Verify an agent can operate the GTK window. Add pan, zoom, a hideable readout and a closable overview. Port signals, ownership, tracking and scheduled effects together.
2. Derive the sidebar from the visible area. Clicking a marker opens details. Choosing a row moves the map. Keep selection independent of the camera so users can pan away.
3. Add comparison panes, bookmarks and autosave through independent scopes, batching and watches.

**Investigate** — Can a closed view leak or receive old callbacks? Can a reader interrupt an unfinished write? Can equal results conceal a change in dependencies?

## 2 · Edit a trip

4. Save places and edit individual fields through nested stores.
5. Reorder and delete stops with an editor open. Give each visit its own identity, even at the same café.
6. Switch travel modes, reopen a trip and merge an imported revision using optional fields and patches.

**Investigate** — Could a note reach the wrong visit? Could a deleted stop linger or accept an old edit after restoration? What survives a failed allocation?

## 3 · Work while data arrives

7. Add overlapping searches, independent downloads, route recalculation and per-pane loading indicators.
8. Record and export a trail. Decode tiles on workers and return owned results to the UI. Review concurrent graph access separately before claiming support.

**Investigate** — Can older work erase newer changes? Can workers touch data they do not own? What happens when a pane closes mid-request?

## Who decides when it works

At every increment, give a computer-use agent a real errand without coaching. Ask an independent code reviewer whether public reactive primitives did the work. Direct cross-pane refreshes fail review. Give each relevant risk to a separate sub-agent for open investigation. Revisit earlier risks in every phase.

Unit tests support development. Independent agents judge usability, correctness and completeness. Record their evidence and doubts. Fix failures and seek fresh review before advancing. Leave unobserved behavior open.

Finally, challenge the same public API with a second client, provisionally a spreadsheet, before redesigning it.

[Detailed sequence and sources](leptos-port.md) · [Codex risks](leptos-reviews/codex-risks.md) · [Claude risks](leptos-reviews/claude-risks.md)
