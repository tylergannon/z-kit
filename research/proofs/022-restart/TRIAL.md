# 022-restart · Can stock Zig get back to a working window in half a second?

A Linux experiment for the first milestone in the [HMR discussion](../../../docs/COMPILER_AND_HMR.md).
Question and checks written before the first run.

* Time an actual change to one Zig function in a resident stock Zig build at
  10, 100 and 1,000 generated handlers. Use the same GTK program and data.
  Verify the revision produced by the executable on every run. Report warm
  changes separately from the initial build. Include linking and installation.
* On a private headless Wayland desktop, keep the old application alive
  through compilation. Request current state from it, start a fresh process
  with those values, check the replacement and only then retire the old one.
  Exercise a failed compile and recovery. Type into the restored draft.
* Check a 10,000-item filtered list, selection by item ID, draft text,
  caret, keyboard focus and vertical offset. Record geometry while both
  processes exist and after handoff. A matching snapshot alone cannot prove
  that a window didn't jump. A lost edit, wrong selection, stale build or
  failure to resume typing is a correctness failure irrespective of speed.
* Target a warm median under 500 ms from source edit to restored GTK paint.
  Also show slow samples, time to first paint, and time to regain the original
  window size. 100 ms is an aspiration. A GTK paint isn't a physical display.
* Deliberately exclude general serialization, state migration, a permanent
  window host, compiler modifications and production integration.
