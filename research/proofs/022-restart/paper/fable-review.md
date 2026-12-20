# Review: "Restoring a native editing session after a Zig rebuild"

**Overall assessment:** The paper shows convincingly that a fresh process can be built, launched and repainted well inside the half-second target on one machine. The evidence that the *editing session* survives is narrower than the wording suggests, and the headline timings are reported inconsistently.

## Three successes, ranked

1. **The latency question is answered with a wide margin.** Section 3 breaks the delay into incremental builds of 28.9–33.2 ms, a 0.15 ms snapshot and 63.8 ms from launch to first paint. The slowest reported tiled milestone is 144.0 ms, under a third of the 500 ms target set "before formal measurement". The margin is wide enough that the conclusion "met the initial latency target on this machine" survives the reporting problems below.

2. **Success is defined by correctness, and the checks caught real faults.** Lost edits, wrong selection, stale code and failure to resume typing were each grounds for rejecting a run. The revision check exposed three stale installs that a timing-only study would have counted as fast successes. The mid-string caret test ("red xpear" to "red xypear") tests caret position, not just the text.

3. **Unfavourable findings and limits are reported plainly.** The paper states that every first paint had a scroll offset of zero, that Sway split the workspace in every tiled handoff, and that the transparent pilot left an empty workspace. It also concedes that no measurement captures the physical display and that the floating comparison is confounded. The abstract's "visual continuity remains unresolved" matches the evidence.

## Three failures, ranked

1. **"All 120 replacements met the state checks" overstates what was tested.**
   - **Demonstrated protocol gap:** Section 1 makes "failure to resume typing" a rejection criterion for a run, but Section 2 tests typing only "after each series", so twice in 120 replacements.
   - **Demonstrated design weakness:** each replacement "explicitly focused the draft field", so focus was hard-coded rather than restored. The test cannot tell the two apart.
   - **Demonstrated post-hoc change:** the scroll criterion was relaxed ("allowed one correction") after an early attempt settled at 996 pixels.
   - **Uncertainty:** all 120 runs appear to restore the same draft, caret, filter and selection over deterministically rebuilt rows. If so, they are 120 repetitions of one case, not 120 tests of state recovery.
   - **Decisive test:** randomise draft, caret, filter, selection, scroll and focused widget for each replacement, type after every one, and fix the scroll tolerance in advance.

2. **The headline timings do not match between abstract and results.**
   - **Demonstrated error:** the abstract gives a tiled *median* of 111 ms from edit to restored paint, while Section 3 gives 111.2 ms as the *95th percentile* and reports no median. At least one label is wrong.
   - **Demonstrated omission:** the floating 97 ms figure appears nowhere in the body, and the body's floating 110.8 ms refers to a different, later milestone.
   - **Demonstrated omission:** the abstract says the pilot "avoided observed tiling", but Section 3 reports no tiling observation for the pilot.
   - **Uncertainty:** which label is correct. The later milestone's 127.1 ms median and 144.0 ms maximum suggest a spread that makes a median almost equal to the 95th percentile unlikely.
   - **Decisive correction:** one table giving n, median, 95th percentile and maximum for each milestone in each condition, with per-run timings released.

3. **The closing recommendation rests on evidence that cannot bear it.** This is an unsupported claim, not a demonstrated error.
   - **The target does not discriminate.** By the paper's own numbers, a full rebuild (about 332 ms) plus launch (about 64 ms) also passes, so meeting it says little about the design.
   - **The deciding factors are unmeasured.** Input during the handoff and what is actually displayed are what separate process replacement from a persistent host, and neither was measured.
   - **The pilot is weak.** It has five swaps, uses "the same executable and fixed input values", and is polled, so it shows a gap exists but not its duration.
   - **There is no comparison.** Z-Kit was never run, and the test bed is a headless, software-rendered desktop.
   - **The stale-install cause is undiagnosed.** That weakens the claim that the compiler and operating system can simply be left "responsible".
   - **Decisive test:** the experiment the authors themselves propose, with keystrokes injected throughout the transition and frames captured. Run it on a hardware-rendered desktop, with an in-host baseline on the same fixture.

## Recommendation

**Major revision.** The feasibility result is credible and the candour is a real merit. The timing inconsistencies must be corrected, the state claim restated to match what was tested or strengthened with varied states, and the final recommendation tied to the proposed keystroke and frame experiment. With those changes, this would be a sound short feasibility note.
