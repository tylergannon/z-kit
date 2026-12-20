# Restoring a native editing session after a Zig rebuild

## Abstract

Can a developer change application code and resume editing the same draft within half a second? We tested a development supervisor that replaces an entire Linux process after each successful build. Across 100 tiled and 20 floating GTK restarts, every replacement recovered the checked editing state. Median time from source edit to a restored paint was 111 milliseconds for tiled windows and 97 milliseconds for floating windows. Yet every first paint began at the wrong list position. Five exploratory swaps prepared a transparent replacement before closing the original. They avoided observed tiling but exposed a brief interval with no window. The results support process replacement for a narrow development workflow. Visual continuity remains unresolved.

## 1. Research question

A developer adjusting a task editor may spend longer reconstructing a particular screen than waiting for compilation. A useful reload must therefore recover the context of the next action. For this study, the decisive action was inserting a letter in the middle of an unfinished draft while a particular filtered item remained selected.

Z-Kit proposes keeping the native host alive and replacing application code inside it. We investigated a simpler alternative that leaves the compiler and operating system responsible for producing and launching ordinary executables. The supervisor asks the outgoing application for a few values that the incoming application understands. This design trades the problem of replacing running code for two questions. Can a fresh process reconstruct the editing session quickly enough? What happens on screen while two windows compete for space?

Before formal measurement, we set a target of less than 500 milliseconds for the median warm edit through restored GTK paint. We treated lost edits, incorrect selection, stale code and failure to resume typing as independent reasons to reject a run. We also recorded window geometry because matching application values can conceal a disruptive transition.

## 2. Experimental design

We ran stock Zig 0.17.1 debug builds on an AMD Ryzen 7 255 under x86_64 Linux. GTK 4.24.2 used Cairo on a private headless Sway 1.12 desktop with software rendering. A Python driver measured elapsed time with a monotonic clock. All source edits occurred in disposable project copies.

The compiler experiment varied the number of generated Zig functions across 10, 100 and 1,000. Each initially added a different constant. A dispatch table called every function to compute a revision displayed by the application. We changed one function per edit and checked the executable’s reported revision. Each size received 20 edits with incremental compilation enabled and 20 with it disabled. Both modes kept Zig’s watcher running with a delay of five milliseconds to collect filesystem events.

An initial check exposed stale installations. For three consecutive revisions, the compiler output reported the requested number while the installed executable continued to report zero. We therefore copied each successful compiler output to a fresh file and renamed it into place. Build times include this step. We excluded initial builds, which took 1.35 to 1.44 seconds with warm global caches.

The window experiment used 100 generated functions. Each process rebuilt 10,000 deterministic rows. Filtering for “pear” left 1,000 matches and placed item 500 at position 50. The driver typed “red pear” into a separate draft field and moved the caret left four characters. It introduced a compilation error, then typed “x” into the surviving window. That produced “red xpear” before the first successful replacement.

After each build, the supervisor requested the filter, selected identifier, draft, caret position and scroll offset. It passed those values as arguments to the replacement. Each replacement explicitly focused the draft field. The driver checked the widgets, revision and compositor focus before retiring the previous process. It requested another paint to check the original dimensions. After each series, typing “y” without refocusing produced “red xypear”.

## 3. Results

Median incremental build times were 28.9, 30.8 and 33.2 milliseconds in order of increasing function count. Corresponding full rebuilds took 338.7, 331.5 and 343.8 milliseconds. These synthetic functions varied code volume while leaving the interface unchanged. They give limited information about projects with complex dependencies.

All 120 replacements met the state checks. In the tiled series, requesting the snapshot took a median 0.15 milliseconds. Launching the replacement through its first paint took 63.8 milliseconds. Every first paint reported a scroll offset of zero. Our fixture waited for layout before restoring the requested 1,000 pixels. An early attempt settled at 996 pixels, so the experiment allowed one correction after layout.

For tiled windows, the 95th percentile from edit to restored paint was 111.2 milliseconds. The median time to a further paint at the original dimensions was 127.1 milliseconds, with a maximum of 144.0 milliseconds. The corresponding floating median was 110.8 milliseconds. This later measurement includes supervisor checks and an explicit redraw. No measurement identifies the instant at which a physical display presented the frame.

Sway divided the 1,000-pixel workspace into two equal tiles during every tiled handoff. The original dimensions returned after the old process exited. Floating windows retained their placement throughout. Their smaller dimensions and different placement policy prevent attributing the timing difference solely to tiling.

In a separate pilot, we prepared five transparent replacements at the original size. Each reused the same executable and fixed input values. We closed the old process before revealing its successor. Sway reported an empty workspace in every transition. We first observed the focused replacement 15.9 to 19.3 milliseconds after initiating closure. Polling cannot establish how long the screen appeared empty.

## 4. Interpretation and conclusion

Process replacement met the initial latency target on this machine. The strongest evidence concerns recovering a known task. The experiment reconstructed predictable data, always focused one field and tested typing at the ends of two series. It leaves open whether input arriving during startup survives, whether a changed data structure can accept an older draft and whether other desktops preserve placement.

The next experiment should combine live snapshots with transparent preparation, inject keystrokes throughout the transition and record displayed frames. A missing character or visible blank frame would justify investigating a persistent native window. For this workload, the evidence favors testing that boundary before investing in compiler modifications.
