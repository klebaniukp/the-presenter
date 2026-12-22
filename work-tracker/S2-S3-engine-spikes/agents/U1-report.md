# U1 EngineKit: report

Status: done (2026-12-22). Nothing committed. Neither Keynote nor PowerPoint was launched or sent an event.

## Changed

- `Spikes/engine-kit/Package.swift`: tools 6.0, macOS 14, products `EngineKit` and `EngineKitTesting`.
- `Sources/EngineKit/`: `AppleEvent` (values), `AEFailure`, `DescriptorCoding`, `AppleEventSender`, `Measuring` (`measure`, `waitUntil`, `Stats`), `Probes` (windows, displays, focus), `ResultsTable`, `RunLog`.
- `Sources/EngineKitTesting/FakeSender.swift`: the fake app for tests.
- `Tests/EngineKitTests/`: 32 tests, 74 cases.
- `.gitignore`: one line, `Spikes/*/runs/`.

## Checks

| Check | Result |
|---|---|
| `swift build --package-path Spikes/engine-kit` (clean) | exit 0, no warnings |
| `swift test --package-path Spikes/engine-kit`, three times | exit 0 each, "Test run with 32 tests in 0 suites passed", under 0.1 s each |
| `scripts/test.sh` | exit 0, "All 6 packages passed" |
| Mutation: resend once after a timeout | `timedOutCommandIsSentExactlyOnce` and `replySlowerThanTheTimeoutIsATimeoutSentOnce` fail; restored, same checksum, green |
| Mutation: `queue.sync` instead of `queue.async` + wait | `realSendToAMissingAppIsNotRunningAndOffTheMainThread` fails; restored, same checksum, green |
| `pgrep -x Keynote`, `pgrep -x "Microsoft PowerPoint"` | no process, before and after |

Cases per parameterised test: error codes 5, enumeration spellings 2, bad codes 6, value round trips 15, timeout limits 3, statistics 4, `waitUntil` gives up 2, display matching 5, focus 2, path removal 8. The other 22 tests have one case each.

## Decisions where the spec was open

1. **`EngineKitTesting` is an extra product**, so U2 and U3 do not each write a fake sender.
2. **`AEValue.unsupported(String)` is an extra case.** The spec's `ObjectSpecifier` has no "by unique id" or "by name" form, and an app may reply with one. The command worked, so this must not be reported as a failure.
3. **Target.** The public sender resolves the process id from the bundle identifier for every send and throws `notRunning` if there is none, without sending. The spec's real-event test therefore uses an internal initialiser that addresses the bundle identifier directly; the system returned -600.
4. **`Stats.n` counts successes only**; failures are separate. p95 is nearest rank. No samples gives zeros and the summary "no successful samples".
5. **`waitUntil` timeout counts from its own call**, while the returned lag counts from `since`. A slow reply does not use up the waiting time.
6. **A timeout of zero or less becomes 1/60 s**, because -1 and -2 mean "default" and "wait forever" to the system.
7. **Path removal in log texts is deliberately greedy** (spaces are legal in paths): with two paths in one text, the words between them are lost. A relative path such as `Decks/K1.key` in free text is not recognised; pass files as `file: URL`, which keeps the name only.

## Not verified

- Any reply from a real app: error numbers inside a reply, reply types, and that the system honours the timeout. Tests build replies by hand. There is no second timer: if `sendEvent` ignored its timeout, the tool would hang until Control-C.
- That `mayPromptForConsent: true` shows the prompt; only the option bits are tested.
- `FocusProbe.frontmost()` during a real focus change (the comparison logic is tested with a fake reader).
- macOS 14 and 15 behaviour.

## For U2 and U3

- Add `import struct EngineKit.AppleEvent` after `import EngineKit`. CoreServices, which Foundation brings in, has a type of the same name and the compiler reports it as ambiguous otherwise.
- Codes are written as in the sdef: `"KnSd"` or `"0x00cc0018"`. An 8-character command code is split into `eventClass` and `eventID`.
- Sending: `let sender = AppleEventSender(bundleIdentifier: …)`, then `sender.measure(event, timeout: DefaultTimeout.command)`. It returns `sentAt`, `result` and `sample`. Take `any EventSending` as a parameter so tests can pass `FakeSender { event in .reply(…) / .timeOut / .fail(…) }`; `fake.sent` lists what was sent.
- Never call `measure` again for a command that timed out. Read the position.
- Reads: `AppleEvent.get(.property("…", of: .index(cls: "docu", 1, of: .application)), name: "…")`. Prefer reading a number (slide number of current slide) over the object itself, which may come back as `.unsupported("obj ")`.
- Effect lag: `waitUntil(since: measured.sentAt) { … }`; nil means "no change within 2 s". Each read in the closure is itself an Apple Event, so the lag is only as fine as the read time.
- Consent: `probe` sends one harmless read; `needsConsent` or `notPermitted` means exit 3. `probe --ask` uses a second sender with `mayPromptForConsent: true` and a long timeout, since the user has to answer.
- **Run loop.** `NSWorkspace.shared.runningApplications` stays out of date in a command-line tool whose main run loop does not run (checked with a scratch background app; `NSRunningApplication.runningApplications(withBundleIdentifier:)` was current). `FocusProbe` on the main thread runs the loop briefly itself. Called from another thread while the main thread is blocked, it may report the old app, which would look like "focus not stolen". Run the subcommands on the main thread, or keep the main run loop running.
- `FocusProbe().around { … }`: include the wait for the effect in the closure, because an app can come forward after its reply.
- Windows: `WindowProbe.windows(ofProcess:)` returns every layer, on-screen only; `displayID` is a `CGDirectDisplayID`, not a UUID.
- Log: `RunLog(directory:name:)`, `append(LogRecord(sample:row:verdict:effectLag:file:details:))`; `RunLog.read(directory:)` returns the records and the number of unreadable lines. `markdownTable([ResultRow])` prints the table. The row ids and capability names are not in EngineKit, since the spec does not list them there.
