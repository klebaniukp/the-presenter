# Approval panel: M7 (2026-12-22)

Five Sonnet approvers read the three review reports and `panel-brief.md`, never the code. Seats: A1 low, A1 medium, A2 low, A2 medium, extra A1 low (random pick: skill 1). All voted in round 1. S4 is the same defect as L2 and was voted under L2.

| Finding | A1 low | A1 med | A2 low | A2 med | A1 extra | Settled | Severity |
|---|---|---|---|---|---|---|---|
| L1 recheck throws away a good safe-mode copy | KEEP | KEEP | KEEP | KEEP | KEEP | kept, round 1 | Should fix |
| L2 (= S4) ended stalls turn later checks red | KEEP | KEEP | KEEP | KEEP | KEEP | kept, round 1 | Should fix |
| K1 undecodable sound is green | KEEP | KEEP | KEEP | KEEP | KEEP | kept, round 1 | Should fix |
| K2 fonts under their local-script name missing | KEEP | KEEP | KEEP | KEEP | KEEP | kept, round 1 | Should fix |
| K3 wrong text for mkv, webm, 3gp | Minor | Minor | KEEP | Minor | Minor | kept, round 1 | Minor (median) |
| K4 cut MPEG-2 is green | KEEP | KEEP | KEEP | KEEP | KEEP | kept, round 1 | Minor |
| K5 missing sound or picture part is green | KEEP | KEEP | KEEP | KEEP | KEEP | kept, round 1 | Minor |
| K6 embedded-and-linked media | KEEP | KEEP | KEEP | KEEP | KEEP | kept, round 1 | Minor |
| K7 broken video on a hidden slide is red | KEEP | KEEP | KEEP | KEEP | KEEP | kept, round 1 | Minor |
| K8 two weak tests | KEEP | KEEP | KEEP | KEEP | KEEP | kept, round 1 | Minor |
| S1 speaker notes without a size limit | KEEP | KEEP | KEEP | KEEP | KEEP | kept, round 1 | Should fix |
| S2 tiny movie uses gigabytes | Minor | Minor | KEEP | KEEP | Minor | kept, round 1 | Minor (median) |
| S3 no overall time limit for PDF and image decks | KEEP | KEEP | KEEP | KEEP | KEEP | kept, round 1 | Should fix |
| S5 one deck passes the abandoned-thread limit | KEEP | KEEP | KEEP | KEEP | KEEP | kept, round 1 | Minor |
| S6 busy core after a timed-out PDF check | DROP | KEEP | KEEP | KEEP | KEEP | kept, round 1 (four keeps from both skills; the one drop does not settle) | Minor |

No finding was dropped. Nothing was Blocking.

## Triage (orchestrator)

Read against the code by me: L2 (`Blocking.swift`: "It never goes down"; `Library.swift` `startNextJob` compares that count), S1 (`AssetWriter.swift`: notes appended to the manifest without a limit), K1 (`VideoCheck.swift`: no `isDecodable` load), L1 (`publish` finishes the record with an outcome that has no folder). The others rest on the reviewers' probes, which I did not re-run.

| Finding | Decision | Where |
|---|---|---|
| L1, L2/S4 | fix | group A (library actor, `Blocking.swift`) |
| S1, S3, S6, K8 | fix | group B (asset writer, check player's priority, tests) |
| K1, K2, K3, K5, K7, S5 | fix | group C (video check, font names, PPTX check and inspector) |
| K4 | fix as a spec line ("not detected": cut MPEG program streams) | group C |
| S2 | skip in code: most of the memory is inside AVFoundation, and a limit on the `moov` box needs sizes measured on real long recordings first, or it turns good videos red | added to issue 61 (helper process) |
| K6 | skip: neither shape is confirmed in a deck written by PowerPoint | checked with real decks in spike S6; noted in issue 62's neighbourhood (issue comment) |
