# Progress

## 2026-12-23

- Measured by the orchestrator at origin/main (own sources only, line coverage): Core 646/647, Players 1318/1326, Session 852/863, Library 5363/5648. Display, Input, Engines have no executable lines.
- Planner (Sonnet, medium) wrote `spec.md`. Orchestrator's check of the spec: read it against the task; re-checked four of its "verified" claims by grep (the one `AssetWriter(` call site, `Step.willCommit`, the downloader's own session configuration, `private final class XMLReading`).
- Open question for the owner: should `scripts/coverage.sh` be required before every PR (one line in `.claude/rules/working-rules.md`)? Until answered, the orchestrator runs it before each PR without changing the rules file.
