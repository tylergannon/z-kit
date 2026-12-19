---
name: redteam
description: Use when briefing critics or reviewers. Frames the review around delivering the code's promises safely, not attacking it.
---

# Red team

A red team here is a quality review of our own code. Its job is to show where the code falls short of its promises, so they can be kept.

Write the brief this way:

1. **State the purpose first.** Whose code it is, what it promises, and that the aim is safe, correct software.
2. **Ask about promises.** For each one: is it kept, how do you know, and what would keep it?
3. **Use quality words:** review, defect, regression test.
4. **Tests state the correct behaviour** and fail today, so they guard the fix later.
5. **Each finding says** what a user would see and how to repair it.
6. **Label evidence:** ran, read, or unchecked.
7. **Confine each run** to its own folder.
8. **Give every reviewer the same brief.** Combine the results afterwards.

Example: `research/reviews/016-critics/CHARTER-review.md`.
