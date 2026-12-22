Status: planning (2026-12-22)

# Spikes S2 (Keynote engine) and S3 (PowerPoint engine)

Source: `docs/WORK_PLAN.md` → Phase 0 → S2, S3. Notes folder (this one): `work-tracker/S2-S3-engine-spikes`.
Branch: `spike/s2-s3-engines`, stacked on `fix/p0.0-review`.

## Two stages
1. **Static, no apps launched (now):** read the scripting dictionaries of the installed Keynote 14.5 and PowerPoint 16.114.1 (`sdef`), record which commands and properties exist for each checklist line, and write the spike tools in `Spikes/keynote-engine/` and `Spikes/powerpoint-engine/` with a `FINDINGS.md` each.
2. **Live (needs the owner at the Mac):** running the tools opens Keynote and PowerPoint, shows macOS Automation permission prompts and plays slideshows on the screen. Not started without the owner's go-ahead; tracked in a GitHub issue.

## Done when (from the work plan)
FINDINGS lists each capability as works / works with caveat / doesn't, with latencies; for PowerPoint also the list of dialogs and mitigations. Stage 1 can only fill "exists in the dictionary / does not"; the verdicts need stage 2.
