# Approval panel brief: S4 capture review

Read only: this file, `review-capture.md` (findings 1–6) and `changed-files-capture.txt`, all in this folder. Read no code, run nothing.

## Task
A throwaway spike tool, `output-spike`. Its `capture` command shows a live ScreenCaptureKit capture of Keynote's or PowerPoint's slideshow window in a small window of ours and measures latency: "plan B" if our curtain window cannot sit above an engine's slideshow. The owner will run it by hand, once, on his own Mac; `capture` has never been run. Its results table decides between "curtain works", "compositor needed" and "plan B needs a second display".

## Acceptance criteria (spec)
- Rows: 13 the copy keeps moving with the show; 14 latency (estimated, median at most 50 ms unless the owner says otherwise), decided by the tool alone; 15 native resolution; 16 permission.
- A verdict of `works` is only for what was observed; a run where nothing was measured reads "not measured", never a pass.
- Only `--ask` may request Screen Recording permission. Frames are saved only under the git-ignored `runs/` folder; the owner deletes them after the session.
- The owner pastes the table into `FINDINGS.md` in a public repository.

## Rules that apply
- Project guide: spikes are throwaway; record what worked, what didn't, numbers, decision.
- Working rules: "Do what was asked. No unrequested refactors, features or abstractions."
- Owner's global rule: "verified" means an executed check; a number or verdict that can be wrong without anyone noticing is the failure mode to avoid.

## Vote
One vote per finding id 1–6, exactly as your skill specifies: `KEEP`, `DOWNGRADE:<Blocking|Should fix|Minor>` or `DROP`, each with a one-line reason and an optional question for the reviewer. Your final message is the vote list only, as JSON: `{"approver": "<1|2>", "round": 1, "votes": [{"id": "1", "vote": "...", "reason": "...", "ask": null}, ...]}`.
