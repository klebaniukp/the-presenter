# Approval panel: PDF media scan (2026-12-22)

Five approvers (Sonnet): skill 1 at low, medium and one extra low (random pick: 1); skill 2 at low and medium. They read `review-scan.md`, not the code.

| Finding | Round 1 votes | Settled | Severity |
|---|---|---|---|
| S1 long web link gives amber | 4 KEEP, 1 DOWNGRADE:Minor (both skills) | round 1, kept | Should fix (median) |
| M1 media links with `#`, `?` missed | 5 KEEP | round 1, kept | Minor |
| M2 action loop ignores cancel and time limit | 5 KEEP | round 1, kept | Minor |
| M3 320 s inside one CoreGraphics call | 4 DROP, 1 KEEP (record only) | reviewer REVISED to "record only, no code fix" | note in the spec's risk list |
| M4 16-action limit gives amber | 5 DROP | reviewer WITHDREW (no real exporter seen with more than 16 actions) | dropped |

No second voting round was needed: the two findings with DROP votes were settled by the reviewer's own answers.

Triage (orchestrator): S1, M1, M2 fix (coder resumed); M3 one line in the spec's risks, no code; M4 nothing, limit stays 16.
