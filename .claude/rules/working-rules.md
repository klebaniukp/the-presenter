# Working rules

## Task notes

Plans, decisions, progress, reviews and run logs go to `work-tracker/<short-slug>/` in the project root, never into source or `docs/`. In this project `work-tracker/` is committed and pushed (owner, 2026-12-22).

- Before creating a folder, look for an existing one for the same task and read its files first.
- Files: `plan.md` (agreed approach, starts with `Status:`), `decisions.md` (append-only: date · decision · reason · asked the user?), `progress.md` (steps, check results, open issues).
- Keep `progress.md` current after each step and before the session ends.
- Subagent briefs carry the folder's absolute path; subagents write their reports to `agents/` there, with a draft early.
- No secrets in these files.

## Git

- Standing permission (owner, 2026-12-22): commit, push branches and open pull requests for this project. While the project is in its early build phase, Claude also merges its pull requests after its checks and review, and deletes the branch (owner, 2026-12-24); the owner will say when that ends. Small pull requests, one logical piece each.
- Follow-ups and problems go to GitHub issues.
- Plain conventional commits: `type(scope): summary`, optional body. No `Co-Authored-By` or other attribution lines in commits or PR descriptions.

## Test coverage

- Keep test coverage as high as possible (owner, 2026-12-23).
- Run `scripts/coverage.sh` before every pull request; it must exit 0 (owner, 2026-12-24). A change must not lower a package's coverage: add the tests in the same pull request.
- Raise a floor in `scripts/coverage-floors.txt` when coverage rises. Lowering one needs the reason in the pull request. Never exclude a file from the measurement to lift the number; a line that cannot be tested is listed as accepted in the task notes.

## Scope

- Do what was asked. No unrequested refactors, features or abstractions.
- If a step is ambiguous or looks wrong, say so instead of guessing.
