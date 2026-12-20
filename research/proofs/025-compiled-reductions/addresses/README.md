# Address instrumentation

The native [driver](driver.zig) parses the original file with `std.zig.Ast`.
It extracts a single `for` body from a zero-initialized `usize` sum and uses
that body to compute one row's contribution. It accepts `+=` and simple
`sum = sum + term` forms. A single literal unit increment needs just one bit.
The emitted module uses the original public structs and keeps ordinary
pointers. Value captures and struct arguments to pure readers become
temporary const borrows so the reader can observe individual fields.

The [runtime](runtime.zig) maps byte offsets to leaf bits using Zig's actual
field layout. Each evaluation starts a fresh mask. Only executed reads set
bits, even inside helpers. Writes check the registered slice bounds, recover
the row and field by address, and queue a row at most once. Direct row fields
have a known relative offset. Aliases into substructures use the general
stride and remainder calculation. Draft writes have no cache entry.

Each row has a packed contribution, mask and queue flag. The first dirty
index lives in the plan. Additional indices use preallocated storage of one
`usize` per row. The public task case takes nine bytes per row at initialization
on a 64-bit host. Capacity can grow on append and stays allocated after
removal. Flush subtracts the old contributions and sums replacements
separately, then publishes only a net change.

## Limits

The incremental subset covers ordinary value structs of integers, booleans,
nested structs and borrowed immutable byte strings. It expects one direct
slice loop, local constants, conditions, arithmetic and direct calls to
named functions. A collection or accumulator read inside the contribution,
index-dependent loop, pointer-bearing schema or unsupported expression
selects the original scan. That path calls the original edits and counts
the full slice on every flush.

This is a syntax pass for the trial's standalone files. Unsupported module
declarations and signatures can fail compilation. Generated names use
`__` prefixes plus the required `Plan` and `incremental` exports. Readers must
be pure. Keep addresses stable through each synchronous batch, route all
writes through generated edits, and report structural changes at clean batch
boundaries. The plan neither owns string bytes nor checks escaped pointers.
