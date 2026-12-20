# Scenario review

Review our own Z-Kit research so we can deliver correct, responsive native
apps with ordinary Zig helpers and safe, predictable updates. The owner wants
to know whether real uses rule out either approach, or both.

Start with proofs 021 and 023 and the source behind their claims. Consider
both generated handles and address lookup. In your assigned area, choose
one or two normal user actions that could leave a wrong screen, lose work,
require abandoning ordinary author code or take too long to feel responsive.
What would users expect, what happens, how do we know, what would keep the
promise and what is the cheapest check that would change the verdict?
Distinguish limits of these fixtures from costs inherent to the design.
Focus on design quality. Skip security testing, misuse and syntax trivia.

Write a short REVIEW.md in your assigned folder. Label evidence **Ran**
(command, result and conditions), **Read** (source path) or **Unchecked**.
Prefer a small reproducible check over speculation. A regression test
should assert the correct behavior, even if it fails today. If measuring,
use optimized code, observable results, realistic sizes, and identify
what was left out. Avoid treating operation counts as time. Use only local
sources. Keep all new files and run artifacts inside your own review
directory. Use Zig 0.17.1 and set ZIG_GLOBAL_CACHE_DIR to an absolute
path to .zig-cache/global in that directory if needed. Leave proofs and
other work untouched. No architecture changes, fixes, commits, delegation
or external actions. Summarize your strongest evidence and limits briefly.
