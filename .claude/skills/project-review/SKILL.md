---
name: project-review
description: Reviews the current branch or uncommitted changes for correctness, stuck states, unbounded work, superlinear complexity, duplication and readability. Use when asked to review "my changes" or a branch.
---

# Review

Review committed and uncommitted changes against the main branch. Read-only: no edits, commits or posted comments.

1. Verify, don't assume: report a finding only after checking it against the code or running it. Label it `verified` (how) or `reasoned, not run`.
2. For every new loop over data that can grow, state n, who controls it and the complexity.
3. For every status, lock or cache entry written, trace success, failure, crash between steps and retry to a terminal state.
4. Check that comments, names and tests claim only what the code does.
5. Readability: would someone opening this cold in six months understand it? Give a concrete rewrite. Prefer the plain version when n is small.
6. Run the project's build and tests; report results plainly.

## Report

Verdict (Ready / Ready after fixes / Not ready), then Blocking, Should fix, Minor. Each finding: `file:line`, concrete scenario, smallest fix, evidence. End with what you checked and what you did not.
