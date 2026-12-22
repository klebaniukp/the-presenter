# Approval panel brief: S1 clicker tool, reviews of units 2 and 3

Read only these files, never the code:
- `work-tracker/S1-clicker-capture/agents/review-seize.md`: findings S1, S2 (Should fix), M1, M2 (Minor).
- `work-tracker/S1-clicker-capture/agents/review-tap.md`: findings 1 (Should fix) and 2 (Minor); vote on them as T1 and T2.
- `work-tracker/S1-clicker-capture/agents/changed-files.txt`: the changed-file list.

What the change is: a throwaway spike tool (`Spikes/clicker-capture/`) for a live session in which the owner tests whether a presentation clicker can be captured on macOS: by exclusive seize, by an event tap, or by key mapping. Its results table decides which route the product takes. No device command has been run yet.

Acceptance criteria that matter here:
1. The tool must never take the owner's keyboard away, and a seize or tap must never outlive its limit.
2. The results table shows a verdict only for what the tool observed; `works` or `doesn't` must not be recorded wrongly, because a wrong `doesn't` can reject a route and a wrong `works` can choose one.
3. A later run never hides an older result about another condition.
4. Each part ships with tests; scope is the spike, with no unrequested features.

Project rules (CLAUDE.md): spikes are throwaway; live-show code paths must never block or trap input; every claim is labelled verified or reasoned.

Vote per finding id (S1, S2, M1, M2, T1, T2): KEEP, DOWNGRADE:<Blocking|Should fix|Minor> or DROP, with a one-sentence reason and an optional question for the reviewer. Answer as JSON: {"approver": "<1|2>", "round": 1, "votes": [{"id": "...", "vote": "...", "reason": "...", "ask": null}]}.
