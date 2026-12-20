## Verdict

**Yes, for the narrow claim.** Q026 shows that one host-owned Q016 store, one GTK window and one host-owned signal route survived two swaps of compiled behaviour. One host-side identity check is vacuous, and the Zig test result is asserted, not shown.

## Direct findings (code plus all 110 rows)

- **Dependencies changed.** After each swap, writing the old field leaves `runs` and `edges` flat (run 1: 6/5 after `probe_left` in generation 2). Writing the new field raises both. Tracking is Q016's own `get()` under `core.active`, reached through the guest's `host.read`.
- **Stale store work was excluded.** The host requires the old cell to be queued before `load()`. `install` then unmounts it, `runs` rises by exactly one, and the retired image's compute counter stays frozen (`a_compute` 5, later `b_compute` 4).
- **Stale events were excluded.** All ten pre-swap tickets and five replays were dropped, with retired press counters unchanged. This is a host integer comparison, so it only covers host-routed events.
- **Values persisted.** The driver's independent model matches every row, including the last pre-swap write (11/15 → label 46). This is nearly true by construction, since the guest holds no state.
- **The native control persisted.** `clicked` is connected once, and the keyboard press reached each generation's handler (per-image press counters). Sway reported one window for the same pid at the same geometry.
- **Images were distinct.** The host requires a different counter address for each loaded image.

## False positive

The identity checks in `painted()` cannot fail. `window`, `button` and `label` are never reassigned, `original` is a copy of them, and `&engine.store` and its field handles are static. Widget and store persistence rests on the code structure, the Sway check and the single signal connection.

## Not shown or untested

- No output of `zig build test` is supplied. The 1,024-replacement test reads as correct, but its result is not in evidence.
- The label is checked through the text getter, not pixels (acknowledged in the README).
- Unloading, guest-registered callbacks and mid-switch input are untested (acknowledged in the README).

## What transfers

- Source values can outlive the code that observes them.
- Replacing a cell is enough to rebind subscriptions, with no migration.
- Generation tickets retire host-routed events.

## Most consequential uncertainty

The host mounts the only reader itself, so it trivially knows everything to retire. The real design has compiled code creating many readers, and one missed cell would call into a retired image. The README lists multi-stage graphs as untested but not this enumeration problem.

## Smallest follow-up

Add a `mount` call to the ABI so the guest creates two readers, one derived from the other. Have the host tag them by generation, then swap with both queued. Require zero evaluations in the old image and exactly one per new reader. If that fails, the design needs a reader-ownership registry before the first phase.
