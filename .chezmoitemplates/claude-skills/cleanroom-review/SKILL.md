---
name: cleanroom-review
description: Use it before merging any branch, and after you fix review comments on one: the clean-room review loop. Not a substitute for context-sonnet: a diff of loaded text gets both.
---

# Clean-room review loop

The reviewer, `cleanroom-opus`, knows the target and the repository's rules,
never what was done to the branch. You orchestrate; it judges.

## Each round

1. Push the branch. Note the head sha.
2. Dispatch `cleanroom-opus` with only: the target (`<owner>/<repo>#<n>`, or
   the branch and its base) and the head sha. Never your account of the
   fixes, a diff summary or the list of comments you addressed: that is what
   the clean room keeps out.
   - Pass `model: "fable"` when a miss would be costly: a migration, deletion
     or retention, access or permissions, anything a revert cannot undo. Say
     so in one line. The operator may ask for it on any branch. This is the
     one Fable seat you start unasked (operator, 2026-12-01: "a way to bump it
     to fable when we think would really make a difference"); `review-fable`
     still waits to be named.
3. Read its reply. `DONE`: nothing is open; the loop ends, go on to the
   repository's other merge reviews. `DONE_WITH_CONCERNS`: something is open.
   `BLOCKED` or `NEEDS_CONTEXT`: read the report and act on it.
4. Fix **everything** left open at once: every `FAIL` thread and every new
   finding, in one batch (one `work-sonnet` per independent piece, or
   yourself for a dependent chain). Never one fix per review.
5. Back to 1, on the new head.

## Limits

- A third round that is still open goes to `unstick-fable`, with the three
  reports.
- On a pull request the reviewer posts its own findings, replies and
  resolutions. Do not resolve a thread it marked `FAIL`, or one a teammate
  opened.
- A new commit of the branch's own voids the round, and the next head is
  reviewed whole; merging the base in does not.
