Status: built and reviewed; first real install run waits for the owner (2026-12-22)

# Show-computer setup: fonts present before the show

Source: owner, 2026-12-22 ("If I move this app to another computer set it up in the way where all of those fonts are preinstalled, and soft is ready to use"), GitHub issue 57.

Scope now, the parts that need no session at the Mac: a setup step for a new show computer that fetches Microsoft's Aptos package from Microsoft on that machine and installs it for the user, and a command that lists which fonts a show needs are present (system, PowerPoint app, and, once pull request 64 is settled, Office's cloud-font cache). Nothing from Microsoft is committed to this public repository or bundled in the app.

Waits for the owner at the Mac: the generated "font warm-up" deck opened in PowerPoint (issue 13), and the permission prompt test for reading Office's cache (pull request 64).
