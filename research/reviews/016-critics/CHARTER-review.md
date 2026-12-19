# Brief for a design review of the handle store and the native-widget direction

This is the second brief, written after the first one's wording and setup
caused one provider's safety filter to stop its runs. It asks for a review of
the algorithm and the direction, and leaves the search for memory-safety
defects to a tool built for that.

## Purpose

This is a quality review of the owner's own unreleased research code, done
at his request. The aim is to find design problems early, so that what gets
built next is correct, scales, and is safe. It is not security testing.

The code is a small library that keeps a user interface in step with
application data. It runs only inside its own unit tests on this machine. It
has no network code, no users and no deployed copies.

The project is trying to do something hard in Zig, a language with manual
memory management: give authors the convenience of a reactive framework such
as Svelte **without** opening the door to memory errors. Stale references,
strings freed too early and items removed while something still points at
them are the dangers the design must rule out. The owner wants a design in
which those mistakes cannot be made, or are caught when they are. Your
review serves that goal.

## What you are looking at

Z-Kit wants to let people build native applications in Zig the way they
build web applications in Svelte: write state and a template, and have the
screen update when state changes. This repository holds research toward
that, not a product.

- `research/sessions/2026-12-19-from-013-to-handles.md` is a record of the
  session that produced the current design. Read it first. It has the
  owner's requirements in his own words (section 2), the experiments'
  numbers (section 4), a direction traced on a voice call (section 6) and a
  list of 24 open assumptions (section 7).
- `research/proofs/016-handles/store.zig` is the design now favoured. Code
  that edits UI state does so through a small "handle", and the runtime sees
  each write. Its write-up is the `README.md` beside it.
- `research/proofs/014-snapshot-control` and `015-keyed-list` are the two
  earlier experiments it was compared with.
- `research/README.md` is the ledger of all sixteen experiments.
- `AGENTS.md` and `docs/` describe an older architecture that the new
  direction contradicts.

The direction traced on the call, and not yet built in any part: templates
compile to calls on a small renderer interface modelled on Svelte's
experimental custom renderers, and each platform (macOS, iOS, Linux under
Hyprland) has a backend that creates that platform's real widgets directly
from Zig.

The record and the code were written by one AI model in one session. Treat
the record as its author's view. Its numbers can be rerun. Its reading of
them is one opinion.

## What we want from you

A written review, in your own judgement, of these questions. Agreement is
of little use to the owner. A well-supported objection is what helps.

1. **Is the algorithm correct?** Does the store always re-run the views
   that need it and no others? Reason about its rules: what a read
   subscribes to, what a write wakes, what happens to subscriptions when
   list items are added, removed and reordered, and in what order views
   re-run. Say where the rules are incomplete or contradict each other.
2. **Does it scale?** For each kind of event, how does the work grow with
   the number of items, the number of views, the number of changes in one
   event, and the depth of the state? Where is the growth worse than the
   record says? What about memory?
3. **Does it cover what a real application needs?** Compare with what
   Svelte, Solid, Vue, Leptos or Dioxus offer: values computed from other
   values, effects, nested lists, views that create other views, more kinds
   of data. Which of these can be added to this design, and which would
   force a different design?
4. **Does the design make memory mistakes hard?** As a matter of design,
   not of testing: which rules does an author have to remember, and how
   could the interface be changed so that the compiler or a debug check
   enforces them? What do other Zig, C or C++ libraries do here?
5. **Is the list of borrowed and invented parts accurate?** Is there an
   existing answer for a part the record calls new?
6. **Is the direction sound?** Will real platform widgets driven from Zig
   work? Does a renderer interface shaped like a web page fit AppKit, UIKit
   and a Linux toolkit? What have earlier projects with this goal learned?
7. **Are the goal and the requirements the right ones?** What already
   exists that does this, or makes it unnecessary?
8. **What assumptions has nobody written down?**
9. **Anything else** you think matters more than the above.

## What is already covered, and not your job

Other reviewers have already found defects in how the store handles removed
items, the ownership of text, and running out of memory. Those are being
fixed, and the owner is sending the code through a dedicated tool for
finding memory-safety defects. Please do not spend time hunting for more of
that kind, and do not write programs that demonstrate them.

## What you may do

- Read anything in your copy of the repository. Build it and run its
  existing tests. Zig 0.17.1 and Python 3 are installed.
- Write a small test only if it helps you check a claim about correctness
  or growth. Make it an ordinary unit test that states the correct behaviour,
  so it can be kept as a regression test.
- Read the token cache, a local library of other projects' source code at
  recorded commits. Its location is in your prompt. An inventory is at
  `research/cache-review/inventory.tsv`.
- Use the web if your tools allow it.

Work only with the files in your directory. You have no need to inspect
this machine, its processes or its network. Do not commit, push, open pull
requests or issues, or contact anyone.

## Evidence

Mark each claim one of three ways.

- **Ran:** you executed something. Give the command and the number.
- **Read:** you opened a file or page. Give the path or URL.
- **Unchecked:** you believe it from memory or inference. Say so.

A claim about another project that you did not open is unchecked.

## What to hand back

Write `REVIEW.md` at the top of your working directory. Then give a summary
of five lines or fewer as your final answer.

The owner reads plain language. Use short sentences and ordinary words.
Define any term a working programmer outside this project would not know.
Put the biggest risk first.

Beyond that, the shape is yours. The review must contain at least:

1. **Your verdict in five sentences or fewer.** Continue as planned, change
   direction, or stop, and why.
2. **What is most likely wrong, in order of how much it matters.** For each:
   the evidence, what a person using an app would see, how you would repair
   it, and the cheapest check that would settle it.
3. **Assumptions the record does not list.**
4. **What you ran,** with commands and results.
5. **What you did not check.**

Stay under about 2,500 words. Do not soften findings, and do not pad with
praise.
