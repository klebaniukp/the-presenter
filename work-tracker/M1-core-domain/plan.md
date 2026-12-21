Status: planned, not started (2026-12-22)

# M1 Core domain (`PresenterCore`, platform-neutral)

Source: `docs/WORK_PLAN.md` → Phase 1 → M1; design in `docs/discovery/01` §9.
Notes folder (this one): /Users/piotrklebaniuk/Development/personal/ventures/the-presenter/work-tracker/M1-core-domain
Depends on: P0.0 (the `PresenterCore` package must exist).

## Why before the remaining spikes
The work plan puts the Phase 0 spikes first. M1 is pure Swift with no AppKit/IOKit and no dependence on any spike outcome, and it can be fully tested without hardware or a screen. Spike S1 waits for a clicker; S2, S3 and S4 need Automation permission prompts and a second display, so they need the owner at the Mac.

## Acceptance (from the work plan)
Table-driven unit tests cover every transition and policy; 100% of state machine paths tested; no AppKit/IOKit imports.

## Approach
Small stacked pull requests: models → state machine → end-of-deck policies and end guard → preload policy → persistence. The planner's `spec.md` fixes the units.
