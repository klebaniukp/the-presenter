# Approval panel brief: M4 players, three reviews

Read only these files, never the code:
- `work-tracker/M4-players/agents/review-core.md`: four Minor findings; vote on them as K1 to K4, in the report's order.
- `work-tracker/M4-players/agents/review-paged.md`: one Should fix; vote on it as P1.
- `work-tracker/M4-players/agents/review-video-paths.md`: V1 (Blocking), V2 (Should fix), V3, V4 (Minor).
- `work-tracker/M4-players/agents/changed-files.txt`: the changed-file list.

What the change is: milestone M4 of a stage-playback app for live events: the `Player` protocol and a coordinator in the platform-neutral core, and Presenter's own players for PDF, images, video and safe mode (pre-rendered slide images with video overlays).

Acceptance criteria that matter here:
1. PDF, video and image items play; Next and Previous are instant for pre-rendered pages (under 50 ms).
2. Live-show code paths must never block the main thread, crash or show a modal; a failure degrades (safe mode, black, loop) instead of stopping the show.
3. Files come from speakers' USB sticks through ingest into a library; a broken or hostile file must not crash the show, hang it, or make the app read outside its library.
4. Every part ships with tests; scope is M4, with no unrequested features. The output window (M2), ingest checks (M7) and the engines (M5, M6) are later milestones.

Vote per finding id (K1, K2, K3, K4, P1, V1, V2, V3, V4): KEEP, DOWNGRADE:<Blocking|Should fix|Minor> or DROP, with a one-sentence reason and an optional question for the reviewer. Answer as JSON: {"approver": "<1|2>", "round": 1, "votes": [{"id": "...", "vote": "...", "reason": "...", "ask": null}]}.
