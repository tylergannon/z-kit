# Transitions, FLIP and reactive motion

Separate DOM geometry and animation playback from algorithms that evolve a reactive value over time.

- **Transition lifecycle.** A transition manager on the active effect retains options during reversals and makes outgoing elements inert. `animate` reads the counterpart's progress and scales duration by remaining distance. `fade` derives CSS from computed opacity. `packages/svelte/src/internal/client/dom/elements/transitions.js:L241-L258` `packages/svelte/src/internal/client/dom/elements/transitions.js:L290-L321` `packages/svelte/src/internal/client/dom/elements/transitions.js:L402-L439` `packages/svelte/src/transition/index.js:L73-L81`
- **FLIP.** Measure the first and last rectangles. For changed bounds, invert the displacement and scale around the transform origin, then play toward the final position. DOM zoom and computed styles enter the calculation. A Zig implementation would need equivalent layout snapshots. `packages/svelte/src/internal/client/dom/elements/transitions.js:L104-L132` `packages/svelte/src/animate/index.js:L13-L57`
- **Spring.** Estimate velocity from the previous sample, apply stiffness and damping, then stop when displacement and remaining error fall below precision. Elapsed time is capped at one thirtieth of a second. `packages/svelte/src/motion/spring.js:L23-L39` `packages/svelte/src/motion/spring.js:L250-L279`
- **Tween.** After the delay, cancel older tasks, take the current value and interpolate with eased elapsed time. Immediate updates cancel pending tasks. `packages/svelte/src/motion/tweened.js:L249-L297`

Start with a controlled frame clock. Reverse a moving spring with momentum preserved, then test cancellation of two queued tweens. `packages/svelte/tests/motion/test.ts:L43-L58` `packages/svelte/tests/motion/test.ts:L142-L156`
