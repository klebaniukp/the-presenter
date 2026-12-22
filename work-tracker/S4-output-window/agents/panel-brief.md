# Approval panel brief: S4 exit-code review

Read only: this file, `review-exits.md` (findings 1–3) and `changed-files.txt`, all in this folder. Read no code, run nothing.

## Task
A throwaway spike tool, `output-spike`, that puts a borderless window over a whole display at very high window levels, to test whether a "curtain" can cover Keynote's and PowerPoint's slideshows. The owner will run it by hand on his own Mac with two displays. No window-showing command has ever been run. The review asked one question: can the tool trap the owner behind a window he cannot dismiss, or leave his Mac in a bad state?

## Acceptance criteria (spec)
- "Getting out: mandatory, built before anything else is shown": hot key, double-click, a time limit of 5–300 s that no option turns off, Control-C and closing Terminal, and a forced exit when the main thread is stuck. If the hot key cannot be registered, no window is shown.
- The tool refuses when the target is the only display, is mirrored, or holds Terminal. It never covers Terminal.
- Tests run against fakes and never create a window; a broken exit must fail a test.
- `FINDINGS.md` tells the owner to run the debug build from Terminal.

## Rules that apply
- Project guide: "Live-show code paths must never block, crash or show a modal on the output display." Spikes are throwaway.
- Working rules: "Do what was asked. No unrequested refactors, features or abstractions."
- Owner's global rule: "verified" means an executed check.

## Vote
One vote per finding id 1–3, exactly as your skill specifies: `KEEP`, `DOWNGRADE:<Blocking|Should fix|Minor>` or `DROP`, each with a one-line reason and an optional question for the reviewer. Your final message is the vote list only, as JSON: `{"approver": "<1|2>", "round": 1, "votes": [{"id": "1", "vote": "...", "reason": "...", "ask": null}, ...]}`.
