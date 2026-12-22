# Security review: `presenter-fonts install` (commit f0187b9)

Reviewer: Opus, fresh context, 2026-12-22. Verdict: **Ready after fixes** (one Should fix, one Minor; nothing blocking).
Paths are under `Packages/PresenterLibrary/Sources/ShowSetup/`.

## Blocking

None.

## Should fix

### 1. A name in the archive can put a font outside the font folder, and overwrite there with `--replace`

`AptosPackage.swift:59-62`:

```swift
let parts = entry.name.split(separator: "/")
guard !entry.name.hasSuffix("/"), let name = parts.last.map(String.init),
      !parts.contains(where: { $0.hasPrefix(".") || $0.lowercased() == "__macosx" }) else { continue }
```

This splits by `Character`. A "/" followed by a combining mark (U+0301) is one `Character` that is not "/", so the part
after it is not split off. `LibraryPaths.isInside` and `ZipReader.checkedName` warn of exactly this and work on bytes;
this new code does not. The "name" then still holds a "/" byte and goes to `fstatat`, `renameatx_np` and `renameat`
(`InstallCommand.swift:303, 338-339`). `O_NOFOLLOW` and `AT_SYMLINK_NOFOLLOW` guard the last component only, so the
comment at `InstallCommand.swift:299` ("none is followed") and the report's "destination name is the entry's last path
component" are wrong for such a name.

Input and result (`verified`: probe tests in a scratch copy, temporary home, fake downloader):

| Entry | In the font folder | Result |
|---|---|---|
| `Sub/<U+0301>x.ttf`, `--replace` | `Sub`, a link to a folder outside | exit 0, `replaced`; the file outside, 3 bytes before, is overwritten with the font (737,026 bytes) |
| `Sub/<U+0301>x.ttf` | `Sub`, a folder | exit 0, `installed`, written to `Fonts/Sub/` |
| `p/.<U+0301>x.ttf` | - | exit 0; a hidden font `.<U+0301>x.ttf` is installed, although hidden files are to be ignored |

Limits: it takes a hostile package (`--archive`, or Microsoft's host serving one) and a subfolder or a folder link
with a known name already in the user's font folder. `..` and absolute names stay refused, the content must still pass
the font checks, and without `--replace` nothing is overwritten. Hence not Blocking.

Smallest fix: split and compare bytes.

```swift
let parts = entry.name.utf8.split(separator: UInt8(ascii: "/")).map { String(Substring($0)) }
guard !entry.name.hasSuffix("/"), let name = parts.last,
      !parts.contains(where: { $0.utf8.first == UInt8(ascii: ".") || $0.lowercased() == "__macosx" }) else { continue }
```

`verified` in the copy: with it, both `Sub/` cases install into the font folder itself, the outside file is untouched,
and the hidden name is ignored (the package then holds no font: exit 2). Add the three rows as tests.

## Minor

### 2. "Nothing was installed" is printed after fonts were installed

`InstallCommand.swift:245-247`, inside the loop that installs:

```swift
guard case .data(let data) = readFile(font.file, limit: AptosPackage.fontBytes) else {
    throw .temporaryFolder
}
```

The message of `.temporaryFolder` is "cannot write a temporary folder. Nothing was installed." If an unpacked font
cannot be read after the first one was placed (disk error, temporary folder cleaned), the message is false and the exit
code is 2, where the spec has 1 for a partial install. `verified`: a probe removed the unpacked files after the first
`installed` line; `Aptos.ttf` was in the folder, exit 2, that message. No partial file results, and a new run completes
the install. Smallest fix: report that font as `.notWritten` and continue.

## Probed or read, and sound

- **Download** (`verified`, the real `WebDownloader` against a loopback server; in the copy only, `DownloadRules.allows`
  also accepted that server's address): a redirect to the same host is followed; one to another host, also as a second
  hop, is refused and the other host is never asked; a redirect to `file:` and a redirect loop fail; 404 and 401 are
  refused; 40 MB declared is refused before a file exists; an endless chunked answer was stopped at 30,000,000 bytes on
  disk after the server had sent 32 MB; a gzip answer of 400 MB unpacked was stopped below the cap (the count is of
  unpacked bytes); a cut-off answer fails.
- **Plain HTTP** (`reasoned` from the code): the same function decides on the request, each redirect and the answering
  address, and wants https, the exact host, no user, password or port.
- **Captive portal, proxy** (`reasoned, not run`): without a trusted certificate for the host, TLS fails. A small HTML
  page with status 200 gets through the downloader (`verified`) and is then refused by the 500 KB minimum or by
  `ZipReader`. A proxy whose root certificate the Mac trusts can replace the package; the spec's "origin rests on HTTPS"
  covers that and the code claims no more.
- **Time limits** (`reasoned, not run`): 30 s without data, 300 s in all, set on the session's configuration.
- **What verification claims**: the comment in `AptosPackage.swift` says that a name table can be forged; no output
  claims authenticity. A font that carries the PostScript name of an installed font is judged by its own file
  (`verified`: family "Evil" as "Helvetica" is refused).
- **Consent**: the only way to `install(...)` is past `isLicenseAccepted` or the exact answer `yes`; `--force` and
  `--replace` do not touch it; no terminal gives nil, exit 3 (read; the existing tests cover `no` and nil).
- **Root**: real or effective id 0 is refused before the arguments are read. The home folder does not follow `HOME`
  (`verified` with a small program), so `sudo -u other` with a kept `HOME` uses the other account's folder.
- **Links and races at the destination**, for a name without "/": all calls are relative to the open folder,
  `RENAME_EXCL` without `--replace`, and `rename` replaces a link itself. The staging file has a random name and `O_EXCL`.
- **Partial fonts**: a final name appears only by the rename after `fsync`; an interruption waits for that.
- **Deletes**: only the run's own temporary folder, its staging file, and the entry `ZipReader` just created.
- **Output**: no home path in any message. Archive names and licence text lose control characters, C1 included, and
  bidirectional overrides (`verified` with ESC, BEL and U+009B in name id 13).
- **Hostile fonts**: 400 random mutations of the table directory and `name` table, some cut short, through the whole
  command and then `FontCatalogue`: no crash, nothing left in the temporary folder. `namesInEveryLanguage` checks every
  offset. A bug inside CoreText itself is out of reach here.
- **Tests**: the unchanged package in the copy: `swift test` exit 0, 352 tests in 6 suites. (Three earlier runs failed
  `theDefaultListNamesTheSixteenShowFonts` only because I had not copied `scripts/show-fonts.txt`.)

## Not checked

- The real download, the real package, TLS failure, a real proxy or captive portal, and the 30 s and 300 s limits.
- The built program itself: its prompt, Ctrl-C and SIGTERM (only the existing tests of `Interruption` ran).
- SIGHUP, SIGKILL and a power cut can leave the temporary folder or a hidden `.partial`: disclosed in the coder's report,
  not counted as a finding.
- macOS 14 and 15.
