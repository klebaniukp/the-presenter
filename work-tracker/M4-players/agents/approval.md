# Approval panel: M4 reviews

Findings: `review-core.md` (K1–K4, its findings 1–4), `review-paged.md` (P1), `review-video-paths.md` (V1–V4). Approvers, round 1: A1-low, A1-medium, A2-low, A2-medium, A2-low (extra; the random pick was skill 2). They read the findings, not the code.

| Id | A1-low | A1-med | A2-low | A2-med | A2-extra | Settled | Severity |
|---|---|---|---|---|---|---|---|
| K1 | DROP | KEEP | KEEP | KEEP | KEEP | round 1, kept | Minor |
| K2 | KEEP | KEEP | KEEP | KEEP | KEEP | round 1, kept | Minor |
| K3 | KEEP | KEEP | KEEP | KEEP | KEEP | round 1, kept | Minor |
| K4 | KEEP | KEEP | KEEP | KEEP | KEEP | round 1, kept | Minor |
| P1 | KEEP | KEEP | KEEP | KEEP | KEEP | round 1, kept | Should fix |
| V1 | KEEP | KEEP | KEEP | KEEP | KEEP | round 1, kept | Blocking |
| V2 | KEEP | KEEP | KEEP | KEEP | KEEP | round 1, kept | Should fix |
| V3 | KEEP | KEEP | KEEP | KEEP | KEEP | round 1, kept | Minor |
| V4 | KEEP | KEEP | KEEP | KEEP | KEEP | round 1, kept | Minor |

K1 settled as kept with four keeps from both skills; its one drop reason ("only a slower start; the fix reaches into the M1 reducer; noting it in the spec is enough") is taken into the triage. No second round.

Approvers' questions, passed to the coders as requirements:
- V1: with the first-frame buffer optional, a restarted loop or a preloaded player must not report ready from a previous picture or uncover a black or stale frame; the new late-first-frame test covers the loop case; say what `currentFrame()` returns while no frame exists.
- V2: forbidding references must still accept ordinary files, including fragmented ones.
- V4: a cap must not silently drop a speaker's videos without a trace; say whether ordinary decks could reach it.
- K1: confirm that the only effect is load time (no stale player or wrong content).

## Triage (orchestrator, 2026-12-22)

- Fix in code: V1, V2, V3, V4, P1, K2, K3, K4.
- K1: no code change. The effect is a slower start behind the curtain with the right picture (reviewer's probe); a fix would change the M1 reducer. Recorded in the spec as a known limit (C13).
- I did not re-run the reviewers' probes; each fix comes with a test that fails without it.
