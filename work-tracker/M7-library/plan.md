Status: implemented and reviewed (2026-12-22). Waits for the engines: safe-mode export of PPTX and Keynote, Keynote warnings, the acceptance timing with a real deck.

# M7 Library, ingest and preflight

Source: `docs/WORK_PLAN.md` → Phase 1 → M7. Builds on M1 (`Item`, `SafeModeAssets`, `PreflightResult`) and M4 (the safe-mode manifest, which M7 owns from now on; the own players used for thumbnails).

Why now: the remaining Phase 0 work and M2, M3, M5, M6 wait for the owner's live sessions and hardware. Most of M7 needs neither: import and checksums, library storage, thumbnails and safe-mode assets for PDF, images and video, preflight of PPTX files by reading the file itself, video codec checks, the badge. Started so that work continues (owner's instruction, 2026-12-22).

Waits for the engines (M5, M6, spikes S2, S3, S6): safe-mode export of PPTX and Keynote decks through the apps, Keynote's own open warnings, the 50 MB PPTX acceptance timing. Drag-and-drop and the file panel are M8 (operator UI); M7 gives them an import function to call.
