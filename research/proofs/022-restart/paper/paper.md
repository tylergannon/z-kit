# Restoring a native editing session after a Zig rebuild

## Abstract

Can a developer change application code and recover a half-written draft within half a second? We tested a supervisor that replaces a Linux process after each successful build. We repeated one editing scenario across 100 tiled and 20 floating GTK restarts. Median time from source edit to restored paint was 110.7 milliseconds for tiled windows and 96.8 milliseconds for floating windows. The draft and caret matched after every restart. Typing resumed correctly at the end of each series. Every first paint began at the wrong list position. Five exploratory swaps avoided observed tiling but exposed an interval with no window. Visual continuity remains unresolved.

## 1. Research question

A developer adjusting a task editor may spend longer reconstructing a particular screen than waiting for compilation. A useful reload must therefore recover the context of the next action. For this study, the decisive action was inserting a letter in the middle of an unfinished draft while a particular filtered item remained selected.

Z-Kit proposes keeping the native host alive and replacing application code inside it. We tested a supervisor that launches a new executable. It asks the outgoing application for values the replacement understands. This approach raises two questions. Can a fresh process reconstruct the editing session quickly enough? What happens on screen while two windows compete for space?

Before formal measurement, we set a target of less than 500 milliseconds for the median warm edit through restored GTK paint. We checked the running revision, selected item and draft at every replacement. We tested the next keystroke only twice, once after each series. Either an incorrect value or a failed typing check would invalidate that series. Recording window geometry allowed us to detect disruptive transitions even when the application values matched.

## 2. Experimental design

We ran stock Zig 0.17.1 debug builds on an AMD Ryzen 7 255 under x86_64 Linux. GTK 4.24.2 used Cairo on a private headless Sway 1.12 desktop with software rendering. A Python driver measured elapsed time with a monotonic clock. All source edits occurred in disposable project copies.

The compiler experiment varied the number of generated Zig functions across 10, 100 and 1,000. Each initially added a different constant. A dispatch table called every function to compute a revision displayed by the application. We changed one function per edit and checked the executable’s reported revision. Each size received 20 edits with incremental compilation enabled and 20 with it disabled. Both modes kept Zig’s watcher running with a delay of five milliseconds to collect filesystem events.

An initial check exposed stale installations. For three consecutive revisions, the compiler output reported the requested number while the installed executable continued to report zero. We therefore copied each successful compiler output to a fresh file and renamed it into place. Build times include this step. We excluded initial builds, which took 1.35 to 1.44 seconds with warm global caches.

The window experiment used 100 generated functions. Each process rebuilt 10,000 deterministic rows. Filtering for “pear” left 1,000 matches and placed item 500 at position 50. The driver typed “red pear” into a separate draft field and moved the caret left four characters. It introduced a compilation error, then typed “x” into the surviving window. That produced “red xpear” before the first successful replacement.

After each build, the supervisor requested the filter, selected identifier, draft, caret position and scroll offset. It passed those values as arguments to the replacement. Each replacement explicitly focused the draft field. The driver checked the widgets, revision and compositor focus before retiring the previous process. It requested another paint to check the original dimensions. After each series, typing “y” without refocusing produced “red xypear”. We report medians and nearest-rank 95th percentiles.

## 3. Results

Median incremental build times were 28.9, 30.8 and 33.2 milliseconds in order of increasing function count. Corresponding full rebuilds took 338.7, 331.5 and 343.8 milliseconds. These synthetic functions varied code volume while leaving the interface unchanged. They give limited information about projects with complex dependencies.

The five values matched at the restored paint in all 120 repetitions of the same case. In the tiled series, requesting the snapshot took a median 0.15 milliseconds. Launching the replacement through its first paint took a median 63.8 milliseconds. Every first paint reported zero scroll. Our fixture waited for layout before restoring 1,000 pixels. After an early attempt settled at 996 pixels, we added one retry and retained the original target.

Median times to restored paint were 110.7 milliseconds tiled and 96.8 milliseconds floating. The tiled 95th percentile was 111.2 milliseconds. The later measurement at the original window size includes supervisor checks and an explicit redraw. The slowest such observation took 144.0 milliseconds. Neither measurement establishes when a physical display presented the frame.

Sway divided the 1,000-pixel workspace into two equal tiles during every tiled handoff. The original dimensions returned after the old process exited. Floating windows retained their placement throughout. Their smaller dimensions and different placement policy prevent attributing the timing difference solely to tiling.

In a separate pilot, we prepared five transparent replacements at the original size. Each reused the same executable and fixed input values. We closed the old process before revealing its successor. We observed no split. Sway reported an empty workspace in every transition. We first observed the focused replacement 15.9 to 19.3 milliseconds after initiating closure. Polling cannot establish how long the screen appeared empty.

## 4. Interpretation and conclusion

Process replacement met the latency target for one editing scenario on this machine. Repeating that scenario establishes timing consistency under these conditions. The experiment cannot establish recovery for arbitrary drafts, changes to the shape of stored data or other desktops. Setting focus explicitly leaves open whether the framework could identify which control held focus before an edit.

We did not compare process replacement with a persistent host. A decisive comparison would run both on the same hardware-rendered desktop, vary the focused control and draft at every edit, inject keystrokes during handoff and capture displayed frames. Until then, the evidence supports the feasibility of a quick restart. It cannot establish which architecture best preserves the editing experience.
