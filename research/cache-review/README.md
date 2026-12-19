# Z-Kit Git source review

**Start with eight repositories. Keep 30 on the shortlist.** The project
index contains 292 Git snapshots, roughly ten times that shortlist. The
[sortable inventory](inventory.tsv) records a reason for every address.
This is a reading recommendation. No cache, index or registration changed.

| Priority | Indexed | Unavailable | When to use it |
| --- | ---: | ---: | --- |
| [First](inventory.tsv#L2) | 8 | 0 | Direct writes, dynamic reads, compiler boundaries and tests |
| [Control](inventory.tsv#L10) | 13 | 0 | Challenge a result with a second implementation or workload |
| [Platform](inventory.tsv#L23) | 9 | 0 | Native host, layout, terminal and window lifetime work |
| Reserve | 103 | 2 | Reopen for the specific question in the row |
| Defer | 159 | 21 | Overlap, wrong subject, no useful code at this pin, or weak evidence |
| **Total** | **292** | **23** | **315 registered Git sources** |

## Which comparison would change the experiment?

| Start here | Test to borrow or design |
| --- | --- |
| [Svelte](inventory.tsv#L3) and [Swift Observation](inventory.tsv#L4) | Pass a mutable field to an ordinary helper. Identify which writes rely on a proxy or compiler-enforced scope. Can Zig reject every unsupported escape? |
| [Leptos](inventory.tsv#L5) and [Slint](inventory.tsv#L6) | Change one sibling, then replace the parent. Check which bindings rerun and whether an absent child is dereferenced. |
| [ZLint](inventory.tsv#L2) and [zpool](inventory.tsv#L8) | Resolve a local alias by declaration, then reject an event targeting a recycled slot. These test separate compile-time and runtime identities. |
| [Alien Signals](inventory.tsv#L7) and [reactive-framework-test-suite](inventory.tsv#L9) | Switch to a different dependency with equal output. Change only the new dependency, then the old one. Assert both the displayed value and evaluation counts. |

Leptos is now present at `5385e265e6affb527d3bffe77d8fe6f24803195d`.
Its index note covers signal cloning. The [inventory](inventory.tsv#L5) goes
directly to field tracking, write guards and keyed accessor generation in
the same checkout. Index coverage alone is a weak measure of relevance.

## Retention and dissent

The 292 snapshots contain **8.81 GB** of regular files. All 30 priority
snapshots together account for **764 MB**. I'd prioritize 26 full trees
(204 MB), consult targeted passages in Swift, Ghostty and ZLS, and use the
installed Zig 0.17.1 sources. The [cached Zig](inventory.tsv#L10) identifies
itself as 0.18.0. These are logical file lengths in decimal units, excluding
symlinks and Git metadata. They do not estimate tokens or reclaimable disk.

Examples of misleading matches include [process signals](inventory.tsv#L213),
[digital signal processing](inventory.tsv#L210), [a lone .gitignore](inventory.tsv#L165)
and [a migration README](inventory.tsv#L166). Six pairs share an identical
commit, including [facebook/yoga](inventory.tsv#L112) and [react/yoga](inventory.tsv#L244).
Different commits in related forks remain separate in the inventory.

To challenge a ranking, name a [Z-Kit acceptance case](../../docs/architecture/preliminary/zig-ui.md#acceptance-cases)
or [open research question](../README.md#open-questions), point to a pinned
implementation or test, and state which outcome would change the design.
Prefer one reference per mechanism plus a control with different failure
modes. If one file suffices, keep a pointer. Unavailable sources remain
unverified. Preserve leads like [AccessKit](inventory.tsv#L98) for accessibility
and [Solid signals](inventory.tsv#L82) for a coverage check before retrying.

## Audit boundary

On 2026-12-18 the active project index was
`3c6bdfb8234d0a8d4dac5169eb24c06cf27598c64aac03ce11edd8e2ed8fc5db`.
I matched Git IDs in Mission Control's `sources.json` to acquisition state,
manifest pins, index notes and snapshot directories. All 292 local pins
agreed. Document URLs and global caches are outside this count.

The `passages` column gives paths relative to the project cache root and
inclusive line ranges. All 30 priority sources have inspected passages.
Rows marked `screened` reflect topic, index or overview checks only.
`unverified` means the address lacked a local snapshot. Priority is a
judgment about the present work. No third-party project was executed.
