# Q026 · Can new compiled logic use the same live reactive values?

Plan written before running. The project's proposed first phase keeps a
native host alive and swaps a Zig library. Test that specific boundary
with the unchanged Q016 store as a stand-in. No state transfer, second
store, or hand-maintained subscription list.

One Linux GTK process, one window, one button and one label. Hold two
integer signals in the host across a sequence of three separately loaded
Zig shared objects. Build B while A is running. Go back to A's behavior
in another image. Switch only between callbacks on the GTK thread.

* A button event adds 2 to left. The label computes twice left.
* B adds 3 to right. The label computes three times right plus one.
* Seed both fields by changing them after startup. At each swap change the
  old dependency once more, leaving its reader queued. Remount. Preserve
  both current values including that last write, cancel the old run and
  evaluate the new formula exactly once.
* Before and after both swaps, independently change each field. Only the
  currently read field may trigger evaluation. Check actual guest invocation
  counts, the host values and the GTK label after paint. Trigger the real
  GTK button by keyboard in each generation.
* Schedule a host-routed GLib event before each switch for delivery after
  the switch. A retired generation must execute no handler. A matching
  event through the same route must work. Replay the first generation's
  ticket when A's behavior returns. No change in retired image counters.
* Check process, GTK object, store and slot identity at every step.
  Require one live reader after every flush and zero after teardown.
  Run the whole sequence five times with different starting edits. Reject
  any mismatch. Separately test the store lifecycle under the Zig testing
  allocator, including repeated replacements.

No latency objective. No claim about arbitrary callbacks bypassing the host,
threads, text ownership, component or schema changes, compiler-generated
code, production ABI, unloading, or other platforms. Retain all images
for the process lifetime. Record failures and corrections.
