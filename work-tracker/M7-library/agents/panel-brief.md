# Approval panel brief: M7 library, ingest and preflight (2026-12-22)

You vote on review findings. You read the findings, never the code.

## Findings to vote on (15), in three reports in this folder
- `review-library.md`: L1 (recheck throws away a good safe-mode copy), L2 (three ended stalls turn every later check red until restart).
- `review-checks.md`: K1 to K8, in the report's order (1 undecodable sound is green; 2 fonts under their Japanese, Chinese or Korean name reported missing; 3 wrong text for mkv, webm, 3gp videos; 4 cut MPEG-2 is green; 5 missing sound or picture part is green; 6 embedded-and-linked media reported as not in the file; 7 broken video on a hidden slide makes the deck red; 8 two tests assert less than their names say).
- `review-security.md`: S1 (speaker notes without a size limit: 5.8 GB of memory), S2 (a tiny movie uses gigabytes in the video check), S3 (no overall time limit for PDF and image decks), S4 (the same defect as L2: vote on it once, under L2, and write "see L2" for S4), S5 (one PowerPoint deck can pass the limit of three abandoned threads), S6 (a 3 KB PDF keeps one core busy after its check timed out).

Use these ids in your votes.

## What was built
A new Swift package, `PresenterLibrary` (about 40 source and test files; all of it is new in this milestone): import of speakers' files into a library folder with checksums, checks at import that give a green, amber or red badge with human-readable issues, thumbnails and safe-mode copies for PDF, images and video, reading PPTX files directly (own ZIP reader, bounded XML reading). PowerPoint and Keynote are not launched in this milestone.

## Acceptance criteria and rules that apply
- Files come from strangers' USB sticks: hostile or broken input must never crash, hang, exhaust memory or disk, or reach outside the library.
- Live-show code paths must never block, crash or show a modal. Prefer degrading over failing.
- The badge must be trustworthy: a green badge on a deck that fails on stage is the worst error; false amber or red makes operators ignore the badge.
- Every deck gets a pre-rendered safe-mode copy at import.
- Nothing blocks the UI; imports and checks run off the main thread with progress and cancellation.
- Scope: do what was asked; no speculative hardening. Known, accepted limits are recorded in the spec (entries C1 to C14) and in GitHub issues: a helper process for decoders that crash or use too much memory is already planned as a separate issue (61, before M10); real decks have not been tested yet.

## Your output
Per finding id: `KEEP`, `DOWNGRADE:<Blocking|Should fix|Minor>` or `DROP`, one line of reason, and optionally one question for the reviewer.
