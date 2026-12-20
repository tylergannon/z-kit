# 021 · Can we keep the same ordinary Zig helpers?

Run the same tasks.zui.zig as plain Zig and through two native build tools.
Keep the domain, author source and tests fixed across strategies. The host supplies
one stable, contiguous slice of live rows per call. Any task argument can name
a live row, even through another parameter or a subslice, or a disjoint draft.
The host never passes dangling pointers or a pointer into a different live store.
Public entry points borrow arguments only for that call. The host manages
generation checks between calls. A store may move between calls.

* Each strategy owns lower.zig exporting
  `pub fn lower(a: std.mem.Allocator, source: [:0]const u8) ![]const u8`
  (arena supplied), and runtime.zig. The generated module may import
  "domain" and "runtime". The latter may import "domain". Both generators
  must transform the actual source without recognizing specific function names
  or substituting handwritten handlers. Reject unsupported syntax with an error
  including in unused functions. Reject pointer returns, pointer to integer
  conversions and calls to unknown functions. No arbitrary Zig claim.
* Generate the same pub signatures with a leading `ctx: *d.Context`.
  Keep private helper names for counting. No per-path or per-choice clones.
  Handles converts at the entry to typed references carrying optional tracking
  information. Addresses retains raw pointers and resolves the location on
  access. Neither may scan rows, take snapshots, or use global observation state.
* Call ctx.read(slot, field) on each evaluated live scalar read, and
  ctx.write(slot, field) exactly once per changed live scalar write. No
  notifications for drafts, address taking, checking equality inside a setter
  or writing an unchanged value. Source reads still count in a handler.
  A slot is relative to ctx.rows. No assumption about the order of struct fields.
* Compare exact values to ordinary Zig, observe precise dependencies, switch
  branches on equal outputs, update a hidden row, coalesce writes, retire
  listeners deterministically and reject old callback tokens after slot reuse.
  Exercise all 256 live/draft choices for eight arguments. Inspect emitted
  helpers for growth. Debug and ReleaseFast must agree.
* Keep experiments isolated. From this directory run
  `zig build test -Dreactivity=handles` or `zig build test -Dreactivity=addresses`.
  Report supported syntax, remaining limits and any failed cases.

## Extension after the first run

Both paths passed the ten common cases. Add a value copy of a task from an
indexed slice, as a local draft inside a handler. A copy observes all four
leaves in declaration order (done, points, flags.urgent, backup.urgent).
Editing the copy must neither mutate the source nor notify the host. This
fixture contains no shared mutable payloads. Keep all original cases.

## Independent review extension

The original call contract classified slices as live subslices or disjoint drafts.
Relax it to allow a larger backing array containing both. On the first run the
address implementation reported both changes and the handle implementation
reported zero (it classified a slice by its first element). Keep the regression
test after the fix. Also capture a pointer selected by a live field and mutate
the condition before use, to distinguish remembering a target from looking it up again.
