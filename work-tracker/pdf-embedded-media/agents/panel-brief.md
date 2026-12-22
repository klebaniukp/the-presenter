# Approval panel brief: PDF media scan (2026-12-22)

You vote on a reviewer's findings. You read the findings, never the code. You give no verdict on the change.

- Findings with quoted evidence: `work-tracker/pdf-embedded-media/agents/review-scan.md` (S1, M1, M2, M3, M4).
- Changed files: `PDFActiveContent.swift` (new, 228 lines), `AssetWriter.swift` (+12), `PageCheck.swift` (+9), `LibraryLimits.swift` (+4), tests (+375).
- Acceptance: at import a PDF is scanned for video, sound, other media, scripts and program launches; `pdf.media` amber with page numbers, `pdf.scripts` note, `pdf.partly-checked` amber when a limit is reached; a plain web link, an attachment and document-level JavaScript are not reported; the scan is bounded for hostile files and never crashes or hangs; false alarms stay low.
- Project rules that matter: live-show paths never block or crash; prefer degrading; no speculative hardening; do what was asked.

Vote per finding: `KEEP`, `DOWNGRADE:<Blocking|Should fix|Minor>` or `DROP`, one line of reason, optional question for the reviewer.
Write nothing to the repository. Answer in your final message only, one line per finding.
