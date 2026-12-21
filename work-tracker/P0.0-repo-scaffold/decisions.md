# Decisions (append-only: date · decision · reason · asked the user?)

- 2026-12-22 · Product name is "The Presenter"; modules and targets keep the short form `Presenter` · owner's answer · asked, user chose
- 2026-12-22 · Deployment target macOS 14 (Sonoma); supported 14, 15, 26 · owner wants the release before 26 and the one before that unless it limits us. Known limit: CoreHID is macOS 15+ (verified in the Xcode 27 SDK swiftinterface), so clicker input uses IOKit HID Manager. PowerPoint 16.114.1 and Keynote 14.5 both require 14.0+, so 14 is also the floor the engines allow · asked (the limit is flagged to the user)
- 2026-12-22 · Clicker test matrix (spike S1) waits; no house clicker yet · owner will choose and buy one · asked, user chose
- 2026-12-22 · Keynote share about 1 deck in 15 · owner's answer. Note: `docs/discovery/04` says below about 10% a Windows stage with a Mac converter "is fine"; the owner still chose to build the Mac-native path · asked, user chose
- 2026-12-22 · `work-tracker/` is committed and pushed in this project (differs from the klaroi set-up, where it is excluded from git) · owner: "you can push it to git" · asked, user chose
- 2026-12-22 · Branch + small pull request per logical piece; Claude opens pull requests and never merges; follow-ups go to GitHub issues · owner's instruction · asked, user chose
- 2026-12-22 · `the-presenter/` is its own git repository, not part of the parent `ventures` repository · the parent repository's `origin` pointed at the public the-presenter remote; a push from there would have published the private vault. The parent's configuration was left untouched · NOT asked, flagged to the user
- 2026-12-22 · Commits in this repository use the GitHub no-reply address (local `user.email` only) · the repository is public and the global git identity is a personal address · NOT asked, flagged to the user
- 2026-12-22 · First commit (documents, rules, tracker; no code) goes directly to `main` · GitHub cannot open a pull request against an empty repository · NOT asked, flagged to the user
- 2026-12-22 · No commit attribution lines · `.claude/rules/working-rules.md` · project rule
