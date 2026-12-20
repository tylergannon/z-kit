# Q022 · Paper and academic review

[Revised text](paper.md) · [Original submission](submitted.md) ·
[Review request](review-request.md) · [Claude Fable 5.2 review](fable-review.md)

Each manuscript contains 1,000 words of prose, including the abstract and
excluding titles, headings and table material. The [experiment](../README.md)
reports the tiled and floating measurements and gives reproduction commands. The [exploratory pilot](pilot/README.md) has
a separate protocol.

## Review record

Claude Code identified the responding model as `claude-fable-5-2`. It
received the request and original manuscript with no tools. The review
is reproduced verbatim. The reviewer recommended major revision and has
not evaluated the revised paper.

## Author response

1. **Recovery.** The revised paper distinguishes the five values checked
   on every restart from the two actual typing checks. All trials repeated
   one state, and the application explicitly focused the draft control.
   The scroll retry changed the implementation. The expected offset stayed
   at 1,000 pixels.
2. **Timing.** The original results omitted two medians. The raw records
   support both the tiled median of 110.7235 ms and the nearest-rank 95th
   percentile of 111.192 ms. The reviewer's inference that one label must
   be wrong does not follow. Table 1 separates the two endpoints and gives
   the sample size, median, 95th percentile and maximum for each.
3. **Decision.** The half-second result establishes feasibility on this
   fixture. The study did not compare against a persistent host or time a
   full nonincremental rebuild through restored paint. The revised conclusion
   leaves architecture selection open. A comparison under continuous input
   with displayed frames captured remains future work.
