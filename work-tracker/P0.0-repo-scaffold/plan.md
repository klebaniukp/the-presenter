Status: implemented and reviewed 2026-12-22; four stacked pull requests open, waiting for the owner to merge

# P0.0 Repo scaffold

Source: `docs/WORK_PLAN.md` → Phase 0 → P0.0.
Notes folder (this one): `work-tracker/P0.0-repo-scaffold`
Repository: git@github.com:klebaniukp/the-presenter.git (public). Default branch `main`.

## Acceptance (from the work plan)
1. Git repo, `.gitignore` for Xcode/Swift, `docs/`, `CLAUDE.md`.
2. Xcode project (or XcodeGen `project.yml`) with the app target and the empty local Swift packages listed in `CLAUDE.md`.
3. Hardened Runtime on, App Sandbox off, `NSAppleEventsUsageDescription` set, Apple Events entitlement.
4. No CI for now; `swift test` runs for `PresenterCore`.
5. Done when: the app launches showing an empty window; `swift test` passes on an empty test.

## Approach
- Step 1 (orchestrator, no code): import the kickoff documents, project rules and this tracker as the first commit on `main`. An empty GitHub repository cannot take a pull request, so this one commit goes straight to `main`; it contains documents only.
- Step 2 (pull request): packages. Branch `chore/p0.0-packages`.
- Step 3 (pull request): app target and project file. Branch `chore/p0.0-app-target`, stacked on step 2.
- The planner's `spec.md` fixes the details and the units.

## Environment (verified 2026-12-22 by the orchestrator)
- macOS 26.7 (25G229), arm64. Xcode 27.0 (27A266a), Swift 6.4, SDK 27.0.
- Not installed: xcodegen, swiftlint, swiftformat. Homebrew 7.0.21 and gh are installed; gh is logged in with the `repo` scope.
- PowerPoint 16.114.1 and Keynote 14.5 in /Applications; both declare LSMinimumSystemVersion 14.0.
