# Approval panel brief: spikes S2/S3

Read only: this file, `review-spikes.md` (the findings, numbered 1–16) and `changed-files.txt`, all in this folder. Read no code, run nothing.

## Task
Throwaway spike tools (`Spikes/engine-kit`, `Spikes/keynote-engine`, `Spikes/powerpoint-engine`) that the owner will run by hand, once, against his own Keynote and PowerPoint, to decide whether the app can drive them by Apple Events. The tools have never run against the real apps. Their output is a results table (verdict and numbers per capability) that design decisions will be taken from.

## Acceptance criteria
- From the work plan: FINDINGS lists each capability as works / works with caveat / doesn't, with latencies; for PowerPoint also the list of dialogs and mitigations.
- From the spec: a command that timed out is never sent again; the tools never quit an app, save or close a document; only `probe --ask` may show the consent prompt; results map 1:1 to the FINDINGS table; "in the dictionary" never means "works"; a verdict of `works` is for what was observed.
- The owner pastes the `table` output into a public GitHub issue.

## Rules that apply
- CLAUDE.md: "Spikes are throwaway; put code in `Spikes/<name>/` and record results in `FINDINGS.md` (what worked, what didn't, numbers, decision)."
- Working rules: "Do what was asked. No unrequested refactors, features or abstractions."
- Global rule of the owner: "Verified" means an executed check; a number or verdict that can be wrong without anyone noticing is the failure mode to avoid.

## Vote
One vote per finding id 1–16, exactly as your skill specifies: `KEEP`, `DOWNGRADE:<Blocking|Should fix|Minor>` or `DROP`, each with a one-line reason and an optional question for the reviewer. Your final message is the vote list only, as JSON: `{"approver": "<1|2>", "round": 1, "votes": [{"id": "1", "vote": "...", "reason": "...", "ask": null}, ...]}`.
