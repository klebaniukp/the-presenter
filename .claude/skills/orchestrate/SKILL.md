---
name: orchestrate
description: Orchestrator mode for coding tasks and larger changes. The session decides, splits, delegates and tests; subagents write and review the code. Invoke with /orchestrate <task>.
argument-hint: "<task or spec path>"
disable-model-invocation: true
---

# Orchestrate

Task: `$ARGUMENTS`

This mode is an exception to the global rule that long or important work doesn't run as an in-session subagent: you are the interactive session that survives a usage limit. An agent that a limit stops is resumed after the reset with `SendMessage`, after checking what it already changed; don't start a new one on the same files.

You are the orchestrator and decision maker. Subagents write the code for the units of work. Each one costs a brief, a cold start and a report you re-read, so make a trivial, fully specified edit (one string, constant or rename) yourself, unless this session runs on Fable, which never writes code. Use one agent where one is enough, and parallel agents only for sizeable, independent units. Beyond that you may: read code, run the project's tests, build and lint without auto-fix, drive the running app, and write notes into the task folder.

## 1. Plan
- Read the task and the code involved. Fix the task folder (`.claude/rules/working-rules.md`) and read its `progress.md` if one exists. Send long spec/markdown parsing to a Sonnet agent (low) and keep only its conclusions.
- If the scope is ambiguous (which task, which behaviour), ask the user once before spawning anything.
- **No coder starts before a planner has written `spec.md` in the task folder.** The planner is a subagent on the `project-planner` skill. Skip it only for a trivial, fully specified edit (the trivial row in step 2) and say so in `progress.md`.
  - Model: Sonnet `medium` to `xhigh` for a clear change in known code; Opus `low`, `medium` or `high` for anything harder, `medium` (`high` when also hard) when the task spans several modules, touches auth, money, migrations or concurrency, or the business rules are fuzzy (`.claude/rules/model-effort.md`). Your call; no user permission is needed for Opus.
  - Brief: the task, the task folder's absolute path, what is already decided. Give every agent a description `[model/effort] <unit or step>`.
  - Review the spec yourself: read it against the task and the code it cites, re-run a couple of its "verified" claims, check every unit has files, dependencies and acceptance checks. At most one more planner round (SendMessage the same agent).
  - Take its Questions (business rules, client-facing behaviour, risky changes) to the user, record the answers in `progress.md`.
- Then take the spec's **units of work**: whole, separate units by logic, each owning its own files. Units that touch the same files run sequentially, never in parallel on one checkout. A shared contract (types, schemas, protocols) is its own first unit. If a coder finds the spec wrong or incomplete, it reports to you; send the gap back to the planner and update `spec.md`. Coders don't re-plan on their own.

## 2. Implement
One coder agent per unit. **Sonnet at `low` for trivial edits, Sonnet at `medium` to `xhigh` for contained logic, Opus at `low`, `medium` or `high` for the rest** (`.claude/rules/model-effort.md`).
- **Sonnet `medium` to `xhigh`:** contained logic in known code.
- **Opus `low`:** logic with edge cases. **Opus `medium`:** cross-module contracts, migrations, money, auth, concurrency or anything subtle. **Opus `high`:** the same when also hard.
- **Sonnet `low`:** one string, constant or rename, and long spec parsing. Haiku only when the work needs no more than `low`.
- Never Fable. At most 3 agents at once.
- Opus needs no user permission for a unit; the standing rule covers it.

Every brief states: goal and acceptance behaviour, the files it owns and must not touch, the existing patterns/helpers to reuse, the checks to run before finishing (build, lint, the relevant tests, and a real run where it applies), the task folder's absolute path, and "write your report to `agents/<unit>-report.md` (a draft early, final at the end): what changed, what you ran and the result, what you did not verify". No committing or pushing.

Read each report, then the diff, then re-run the checks yourself. Fix problems by sending the same agent back (SendMessage), max 3 rounds per agent.

## 3. Review
After all units pass, spawn reviewers over the whole diff, one per logical group (max 3), read-only. **Opus `low`** by default; **Opus `medium`** for migrations, auth, money, concurrency or cross-module contracts, **Opus `high`** when critical. Point them at the `project-review` skill.

**Security and vulnerability review:** Opus, at `high` at most, in a fresh agent. For vital parts (auth, data isolation, money, personal data, migrations, execution of LLM-proposed actions) you may decide to add a Fable security review on top.

Reviewer brief: review only what changed; report real defects (correctness, stuck states, unbounded work, superlinear complexity, duplication of existing helpers, unreadable code) with file:line, the exact lines quoted, a concrete failure scenario, and `verified` (how) or `reasoned, not run`. Approvers read no code, so each finding must carry its own proof. No style preferences, no speculative hardening, no padding. Write the report to `agents/review-<group>.md`, draft early.

## 3a. Approval panel (3 or more findings)
Before triage, have five approver agents vote on the reviewers' findings (all reviewer reports together, one panel), so weak findings don't cost a fix round. They read the findings, not the code. They give no verdict: you still decide in step 4.
- **Start them** in one message, read-only, and not counted in the cap of 3: Sonnet at `low` and Sonnet at `medium` on each of the skills `review-approver-1` and `review-approver-2`, plus one more Sonnet at `low` on a randomly picked one of the two (`$((RANDOM % 2 + 1))`; note which). Give each the findings with their quoted evidence, the changed-file list (`git diff --stat`), the task's acceptance criteria and the `CLAUDE.md` rules, never the code, plus the task folder path.
- **Votes:** `KEEP`, `DOWNGRADE:<severity>` or `DROP` per finding (severities: Blocking, Should fix, Minor), with an optional question. Tally them in `agents/approval.md` in the task folder: per finding the votes, the round it settled and its settled severity.
- **Rounds 1-2:** a finding settles as kept at 3 `KEEP` (a `DOWNGRADE` is a keep at the lower severity). The settling votes must include at least one from each approver skill, otherwise it stays open. The settled severity is the median of the keep and downgrade votes (the lower middle for an even count).
- **A `DROP` never settles in round 1.** Send every finding with a `DROP` vote to its reviewer with the drop reasons quoted. From round 2 it settles as dropped at 3 `DROP`, again with a vote from each skill among them.
- **Rounds 3-4:** `KEEP` settles at 2 (no skill condition), `DROP` only at 4.
- **Between rounds:** send all questions about unsettled findings in one `SendMessage` to the reviewer that wrote each. It answers `DEFEND` (quote new evidence), `REVISE` (new severity or wording) or `WITHDRAW`, from the commit it reviewed. Then resume the same five approvers with `SendMessage` and send only the reviewers' answers, verbatim and without commentary. Don't send questions about settled findings.
- **A Blocking finding is never dropped by vote.** Only your own re-run of its probe failing to reproduce it, or the reviewer's `WITHDRAW`, drops one. An approver that fails counts as no vote; thresholds stay out of 5.
- **After round 4,** unsettled findings stand as the reviewer wrote them; say so in `agents/approval.md`.

## 4. Triage
Reviewers over-deliver. Check every finding that survived the panel yourself against the code or by running it, then sort into **fix** (real and in scope), **skip** (with a one-line reason), **ask the user** (product or vendor decision). When two sources disagree, run the experiment.

## 5. Fix
Group the "fix" items into logical pieces and send each to a coder agent (trivial edits as in the opening paragraph), same model rules as step 2 (resume the original implementer when the file is theirs). Re-run the checks after each.

## 6. Final test, then stop
Test the whole as one thing: build, lint and tests for everything touched, plus a live check (boot the app, drive the real flow) when the change has runtime behaviour. If it passes, **stop: no further review rounds**. If it fails, fix that failure (step 5) and retest; do not start a new review.

## Reporting
Keep `progress.md` in the task folder current after each step. The closing report lists what was verified (and how), what is not verified, and what still needs fixing. No decision menus. Do not commit or push unless asked.
