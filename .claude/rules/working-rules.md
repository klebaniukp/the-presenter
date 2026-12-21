# Working rules

## Task notes

Plans, decisions, progress, reviews and run logs go to `work-tracker/<short-slug>/` in the project root, never into source or `docs/`. In this project `work-tracker/` is committed and pushed (owner, 2026-12-22).

- Before creating a folder, look for an existing one for the same task and read its files first.
- Files: `plan.md` (agreed approach, starts with `Status:`), `decisions.md` (append-only: date · decision · reason · asked the user?), `progress.md` (steps, check results, open issues).
- Keep `progress.md` current after each step and before the session ends.
- Subagent briefs carry the folder's absolute path; subagents write their reports to `agents/` there, with a draft early.
- No secrets in these files.

## Git

- Standing permission (owner, 2026-12-22): commit, push branches and open pull requests for this project. Never merge a pull request; the owner merges. Small pull requests, one logical piece each.
- Follow-ups and problems go to GitHub issues.
- Plain conventional commits: `type(scope): summary`, optional body. No `Co-Authored-By` or other attribution lines in commits or PR descriptions.

## Scope

- Do what was asked. No unrequested refactors, features or abstractions.
- If a step is ambiguous or looks wrong, say so instead of guessing.
