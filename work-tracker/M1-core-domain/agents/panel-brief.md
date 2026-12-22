# Approval panel brief: M1 core domain

Read only: this file, the three review reports in this folder and `changed-files.txt`. Read no code, run nothing.

- `review-reducer.md`: findings 1–7, vote on them as `R1`…`R7`.
- `review-models-persistence.md`: findings F1–F7, vote as `F1`…`F7`.
- `review-security.md`: findings S1–S4, vote as `S1`…`S4`.

Some findings describe the same defect from two reports (R3 and F2; F4 and S1; F3 and S3). Vote on each id anyway; say "duplicate of <id>" in the reason where you see one.

## Task
M1 of a native macOS stage-playback app for live events: the platform-neutral core. A pure reducer (`ShowReducer.reduce(state, event)` returns the new state and effects as data), a `ShowController` that feeds events and hands effects to a handler, and persistence of the state to one JSON file with restore after a crash. No player, UI or handler exists yet; later milestones build on this behaviour. The behaviour was written from an approved spec with a state table (13 states × 18 events), so a finding may say that the spec's own cell is wrong.

## Acceptance criteria (work plan, M1)
- Show model: loop, situational (armed or not), queue, current item, per-item end-of-deck policy, end guard.
- State machine with explicit transitions: operator override (go to item, next in queue, loop, situational, black, freeze), fallback rules, return to the previous deck at slide N.
- Persistence of the show state on every transition; restore after a crash without putting anything on stage by itself.
- Table-driven unit tests cover every transition and policy; 100% of state machine paths tested.
- No AppKit or IOKit imports in the core.

## Rules that apply (project guide)
- "Live-show code paths must never block, crash or show a modal on the output display. Prefer degrading (safe mode, black, loop) over failing."
- "PresenterCore changes need unit tests. State machine behaviour is specified as table-driven tests."
- "Every input action and state transition is logged … with timestamps."
- Working rules: "Do what was asked. No unrequested refactors, features or abstractions."
- Owner's global rule: "verified" means an executed check; pre-existing or theoretical issues count when the change makes them routine.
- Eleven product-behaviour defaults were already put to the owner as questions (GitHub issue); a finding that is only a different product preference on one of those is not a defect.

## Vote
One vote per id (R1–R7, F1–F7, S1–S4; 18 votes), exactly as your skill specifies: `KEEP`, `DOWNGRADE:<Blocking|Should fix|Minor>` or `DROP`, each with a one-line reason and an optional question for the reviewer. Your final message is the vote list only, as JSON: `{"approver": "<1|2>", "round": 1, "votes": [{"id": "R1", "vote": "...", "reason": "...", "ask": null}, ...]}`.
