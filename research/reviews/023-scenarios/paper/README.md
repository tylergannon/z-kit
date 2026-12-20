# What should a keystroke recompute?

[Manuscript (Markdown)](paper.md) · [Review brief](brief.md) · [Claude Fable 5.2 review](fable-5-2.md)

The paper contains 1,000 words of prose, excluding headings, citation
markers and the artifact list. The Markdown manuscript and brief went to
Claude Code with tools disabled. Its response identified the model as
`claude-fable-5-2`. The review is preserved verbatim. It assesses the
manuscript alone and recommends **major revision**.

## Author’s notes on the review

* Both the slow and fast graphs were assembled manually. The generators
  observed accesses in ordinary helpers. Neither chose a graph for a loop.
  The review correctly flags potential ambiguity in the abstract.
* The [branch test](../latency/INCREMENTAL.md#round-4--a-formula-stops-reading-a-field)
  checked hidden rows under fixed storage. The proposed combined sequence
  of growth, removal, reordering and reactivation remains untested.
* [The scatter benchmark](../latency/incremental.zig) grouped 32,768
  individually committed edits into 16 timing samples. The review's 23 ms
  extrapolation describes approximate cumulative work across separate
  commits. It cannot establish latency for a single bulk command or a
  crossover point. Those need a matched batch experiment.
