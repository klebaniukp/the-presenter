# P0.0 security review

Branch `chore/p0.0-app-target` at `c14dd35`, reviewed 2026-12-22.

**Verdict: nothing blocking. Two Should fix, two Minor.** No keys, tokens, certificates, team IDs or e-mail addresses that identify a private mailbox were found. This report is likely to be committed publicly, so personal values in quoted lines are replaced by `<...>`.

## 1. Should fix: `.gitignore` does not cover the signing keys this project will use

`.gitignore:15-20`:
```
# Secrets and signing
*.p12
*.cer
*.mobileprovision
*.provisionprofile
.env
```
- **Harm:** the work plan (`docs/WORK_PLAN.md:150`) calls for "Developer ID signing, notarization". One way to authenticate notarization is an App Store Connect API key, a private key file named `AuthKey_<id>.p8`. If that file is placed in the repository folder, `git add -A` stages it, and the next push publishes it.
- **Verified:** `git check-ignore` reports `AuthKey_X.p8`, `a.pem`, `a.key` and `.env.local` as not ignored; `a.p12`, `a.cer` and `.env` are ignored. The use of a `.p8` for notarization is from knowledge, not checked against Apple's documentation. No such file is in the repository today.
- **Fix:** add `*.p8`, `*.pem`, `*.key`, `.env.*`.

## 2. Should fix: private details about the owner are in public files

- `CLAUDE.md:64`: "Licence: most likely a `<licence type>` (owner, not verified)."
- `work-tracker/P0.0-repo-scaffold/decisions.md:7`: "(differs from the `<other project>` set-up, where it is excluded from git)"
- `work-tracker/P0.0-repo-scaffold/decisions.md:9`: says the parent repository is a private vault and that its remote was misconfigured.
- **Harm:** anyone can read, under the owner's GitHub account, a guess about which software licence they hold, in a project for running live events, and the name of a separate project. Neither is needed to build the app.
- **Verified:** all three lines are in `origin/main` as well as this branch (`git grep` on each), and GitHub reports the repository as `PUBLIC`. Whether the licence permits this use, and whether the other project's name is confidential, was not checked.
- **Fix:** remove the wording. A new commit clears the current files only; the text stays in history unless history is rewritten, which is the owner's decision.

## 3. Minor: `check-app.sh` can kill a process it did not start

`scripts/check-app.sh:44`, `:49`:
```
cleanup() { if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || true; fi; }
    pid="$(pgrep -n -f "$binary" || true)"
```
`pgrep -f` matches the whole command line, so any process that has the binary's path as an argument matches. `-n` picks the newest match.
- **Harm:** if the launched app is not running when the lookup happens (for example it crashed at start), the script picks an older match, such as a copy of this build the owner already had open or a debugger opened on it, and kills it on exit. With an older copy open, the check can also report "OK" for that copy. If the new app is running, it is normally the newest match and the right one is killed.
- **Verified in part:** a stand-in script with these two lines, run against a Python process that only had such a path as an argument, matched and killed that process. The failed-launch sequence with the real app is reasoned, not run. The match is limited to paths under this repository's `build/check`.
- **Fix:** record the matching PIDs before `open` and accept only a new one, or refuse to start if one exists.

## 4. Minor: home-directory paths reveal the macOS user name

`work-tracker/M1-core-domain/plan.md:6` and `work-tracker/P0.0-repo-scaffold/plan.md:6`:
```
Notes folder (this one): /Users/<user>/<path>/work-tracker/...
```
- **Harm:** small. It publishes the owner's full name as the login name, plus the folder layout. The GitHub account name already shows the surname.
- **Verified:** `git grep '/Users/'` finds only these two tracked lines, also on `origin/main`.
- **Fix:** use repository-relative paths.

## Checked, no finding

- **Release signing (verified):** `scripts/check-app.sh --no-launch` passed. `codesign -d` shows `flags=0x10002(adhoc,runtime)` and one entitlement, `com.apple.security.automation.apple-events`. There is no `get-task-allow` and no disabled library validation.
- **Debug/Release split (read, not archived):** the scheme's Archive action uses Release. Debug has no `CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO`, so it is for development only. The U3 report says Xcode turns Hardened Runtime off for ad-hoc Debug builds; I did not rebuild Debug.
- **Scripts (read):** variables are quoted, the only argument is matched against a fixed list, and explicit output paths are under `build/`. `list-windows.swift` accepts only an integer.
- **Packages (verified by grep):** no remote dependencies, `unsafeFlags` or plugins in the six manifests.
- **Secrets (verified by pattern search):** tracked files and the history of all local and remote-tracking branches, for private-key headers, GitHub, AWS and Anthropic token formats, signing identities and e-mail addresses. The only address-like match is the `git@github.com` remote. All commits use the GitHub no-reply address.
- **Release binary (verified):** `strings` finds no `/Users/` path.
