# Charter for critics of the handle design and the native-widget direction

Every critic gets this same text. Nobody is assigned a part. Question all of
it.

## What you are looking at

Z-Kit wants to let people build native applications in Zig the way they
build web applications in Svelte: write state and a template, and have the
screen update when state changes. This repository holds research toward
that, not a product.

Three experiments were merged on 2026-12-19, with a record of the session
that produced them:

- `research/sessions/2026-12-19-from-013-to-handles.md` is the record. Read
  it first. It has the owner's requirements in his own words (section 2),
  the experiments' numbers (section 4), a direction traced on a voice call
  (section 6) and a list of 24 assumptions (section 7).
- `research/proofs/014-snapshot-control`, `015-keyed-list` and `016-handles`
  are the experiments. Each has a README and its own `zig build test`.
- `research/proofs/016-handles/store.zig` is the design now favoured: code
  that edits UI state does so through a small "handle" and the runtime sees
  each write.
- `research/README.md` is the ledger of all sixteen experiments.
- `AGENTS.md` and `docs/` describe an older architecture that the new
  direction contradicts.

The direction traced on the call, and not yet built in any part: templates
compile to calls on a small renderer interface modelled on Svelte's
experimental custom renderers, and each platform (macOS, iOS, Linux under
Hyprland) has a backend that creates that platform's real widgets directly
from Zig.

## Your job

Find what is wrong, weak or missing. The owner asked for this because he
wants to reduce risk before building further and to find assumptions nobody
has noticed. He asked for significant critics. Agreement is of little use to
him. A well-supported objection is the product.

The record and the code were written by one AI model in one session. Treat
the record as a claim by an interested party. Its numbers can be rerun. Its
reading of them is one opinion. Its list of assumptions is the author's own
and is certainly incomplete.

Everything is in scope, including:

- **The goal.** Is "Svelte-style reactivity compiled to native widgets, from
  Zig" a sound thing to build? What already exists that does it, or that
  makes it unnecessary?
- **The requirements.** Are they the right ones? Is anything important
  absent?
- **The handle design.** Is it correct? Can you break it? Does it meet the
  requirements, or only the tests its author wrote? What can Svelte do that
  it cannot? What does it cost an author that the record plays down?
- **The measurements.** Are they measuring the right thing? Would the
  conclusions survive a different machine, workload or shape of state?
- **Borrowed and invented.** The record says which parts come from other
  projects and which are new. Is that accurate? Is there an existing answer
  for a part it calls new?
- **The direction.** Will real platform widgets driven from Zig work? Does a
  renderer interface shaped like a web page fit AppKit, UIKit and a Linux
  toolkit? Where has this approach failed for others?
- **The process.** What is this way of working likely to get wrong?
- **Anything else** you think matters more than all of the above.

## What you may do

- Read anything in your copy of the repository. Build and run it. Zig 0.17.1
  and Python 3 are installed.
- Write new tests or small programs to break things. Keep them in your copy
  and name them in your report.
- Read the token cache, a local library of other projects' source code at
  recorded commits. Its location is in your prompt. An inventory is at
  `research/cache-review/inventory.tsv`.
- Use the web if your tools allow it.

## What you may not do

- Write outside your working directory.
- Commit, push, open pull requests or issues, or contact anyone.
- Spend effort on fixing or building. Break and question only.

## Evidence

Mark each claim one of three ways.

- **Ran:** you executed something. Give the command and the number.
- **Read:** you opened a file or page. Give the path or URL.
- **Unchecked:** you believe it from memory or inference. Say so.

A claim about another project that you did not open is unchecked.

## What to hand back

Write `CRITIQUE.md` at the top of your working directory. Then give a
summary of five lines or fewer as your final answer.

The owner reads plain language. Use short sentences and ordinary words.
Define any term a working programmer outside this project would not know.
Put the biggest risk first.

Beyond that, the shape is yours. The report must contain at least:

1. **Your verdict in five sentences or fewer.** Continue as planned, change
   direction, or stop, and why.
2. **What is most likely wrong, in order of how much it matters.** For each:
   the evidence, and the cheapest test that would settle it.
3. **Assumptions the record does not list.**
4. **What you ran,** with commands and results.
5. **What you did not check.**

Stay under about 2,500 words. Do not soften findings, and do not pad with
praise. If you find little wrong, say what you tried.
