# Preliminary architecture proposals

These are **proposed ideas** for Z-Kit. The examples sketch possible APIs and
the tests describe behavior we want to demonstrate. Names, syntax, package
boundaries, and milestone order are open for review.

> what would it look like if we had a language for describing reactive user interfaces?
>
> — Rich Harris, [The truth about Svelte](https://gist.github.com/Rich-Harris/0f910048478c2a6505d1c32185b61934)

Our first question is how much of that language Zig already gives us.

**Start with [`zig-ui`, a native Zig port of Svelte's reactive component model](zig-ui.md).**
Build a counter twice, first by hand against a signals library and a custom
renderer, then with a component compiler. Follow it with a task editor where
adding a binding to nested state requires no changes to the model or handlers.
Compare the observable behavior and the machinery each version needs.
This experiment can stand on its own
before we build a router, a desktop host, or Web remote functions.

The [research ledger](../../../research/README.md) records which questions
have runnable proofs and the limits of each result. These experiments provide
inspiration for future design decisions.

`zig-ui` is a working name. `uiml` is another candidate. The existing
[architecture](../../ARCHITECTURE.md), [compiler and HMR design](../../COMPILER_AND_HMR.md),
and [roadmap](../../ROADMAP.md) use *Zvelte*. We retain their file and ABI
names when referring to those contracts.

Two further proposals describe the application frameworks around the UI layer.

- [Native navigation and lifetimes](native-navigation.md) follows an open
  document through a pane switch, a background save, and a second window.
  Which state should survive each transition?
- [What Web and Native should share](shared-code.md) follows the same domain
  operation through both platforms. Where can one Zig implementation serve
  both, and where would it force the wrong lifetime or trust model on a caller?

Before promoting a proposal into the architecture or roadmap, record the
decisions the experiment settled, the evidence for them, and the remaining
tradeoffs.
