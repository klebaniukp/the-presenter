# Preparing a show computer

`presenter-fonts` says which show fonts a Mac has, and installs Microsoft's Aptos fonts for the current user.

## Make and copy the kit

On the development Mac, in the repository:

```
scripts/make-show-kit.sh
```

Copy the folder `build/show-kit` to the show computer. It holds `presenter-fonts`, `show-fonts.txt` (the fonts to look for; edit it to match your speakers) and `README.txt`. It holds no fonts. Do not copy font files or Office's font cache from one Mac to another.

The program:

- is built for Apple Silicon (`arm64`) only, for macOS 14 or newer. It has not been run on macOS 14 or 15 (not verified).
- needs only libraries that are part of macOS. It has not been run on a Mac without Xcode (not verified).
- is **not signed with a Developer ID and not notarised**. It has only the ad-hoc signature that the build adds, and `spctl` on the development Mac rejects it. A copy that arrives by AirDrop, download or mail is likely to be blocked (not verified); a copy by USB stick is likely to run (not verified). If macOS blocks it, [Apple's instructions](https://support.apple.com/en-us/102445) are: try to open it, then System Settings, Privacy & Security, **Open Anyway**. That this works for a command-line program is not verified.

PowerPoint (signed in) and Keynote should be installed as for the show.

## Check

In Terminal, go into the copied folder (type `cd `, drag the folder in, press Return):

```
./presenter-fonts check
```

It only reads. It prints one line per font, `present` with where it was found or `MISSING`, and a count. "PowerPoint only" means the font is inside PowerPoint, so Keynote and The Presenter's own players do not see it.

## Install Aptos

```
./presenter-fonts install
```

It needs a network connection and must not be run as root (no `sudo`). It:

1. stops if Aptos, Aptos Display and Aptos Narrow (each plain, bold, italic, bold italic) are already installed;
2. downloads Microsoft's package from `download.microsoft.com`, the direct link on [Microsoft's Aptos download page](https://www.microsoft.com/en-us/download/details.aspx?id=106087);
3. shows the licence files of the package, if it has any, and the licence text inside the fonts;
4. asks, and installs into `~/Library/Fonts` only if you type `yes`.

The licence is for you, the operator, to read and accept. Microsoft's download page calls these "Aptos fonts for local installation for use in applications that do not have access to the Office Font Service". It shows no licence text and no checksum (read on 2026-12-22). The tool's checks catch a wrong or changed package; they do not prove who made it.

If the download fails, get the package from that page **on the same Mac** and run `./presenter-fonts install --archive FILE`. A different file that is already there under the same name is kept; `--replace` overwrites it (add `--force` if step 1 says all fonts are installed).

Then quit and reopen PowerPoint, Keynote and The Presenter, or restart the Mac, and run `check` again. Each user account needs its own install.

## Check a speaker's deck

```
./presenter-fonts check --deck "/path/to/talk.pptx"
```

This checks the fonts in `show-fonts.txt` and those of the deck. `--deck` may be repeated; `--no-list` checks the deck alone; `--font "Name"` asks for one font. Only `.pptx` decks can be checked. A line `embedded` means the deck brings the font itself.

## A font is still missing

- Open the deck once in PowerPoint while the Mac is online, so that PowerPoint can fetch its cloud fonts (not verified). `check` does not look in Office's cloud-font cache, so it may still say `MISSING` afterwards (not verified). Look at the slides with Wi-Fi off.
- Or ask the speaker for a PDF.

The tool installs nothing but the Aptos package. It does not install fonts from a deck or from anywhere else.

## Before each show

Run `./presenter-fonts check --deck ...` with the decks of the day.

## Exit codes

| Code | `check` | `install` |
|---|---|---|
| 0 | every font is there | installed, or already there |
| 1 | at least one font is missing | a different file was kept, or a font could not be written; the output says which |
| 2 | wrong arguments, or the list or a deck cannot be read | wrong arguments, run as root, or the package could not be fetched, unpacked or accepted |
| 3 | | the licence was not accepted (or there was no terminal to ask in) |
| 130 | interrupted | interrupted |

## First real run

`check` has been run on the development Mac. `install` has never been run for real, so every point below is open (not verified). Tick and note the results.

- [ ] The download works (not verified). Also the refusal of a redirect elsewhere, the size limit during transfer, the handling of an error status, and the offline and time-out messages (not verified).
- [ ] The package passes the checks: layout, file names, family, manufacturer, number of faces (not verified). Record its size, SHA-256 and file list (not verified).
- [ ] Whether it has a licence file, and what the licence says. Is it acceptable for this use? (not verified)
- [ ] Its full font names match the 12 that `install` looks for; otherwise every run downloads again (not verified).
- [ ] The question appears, `yes` installs, and Ctrl-C at the question stops it (not verified).
- [ ] `check` then reports Aptos Display as `[user]` (not verified).
- [ ] After reopening PowerPoint, Aptos Display is in its font menu and a deck using it shows correctly **with Wi-Fi off**, also after a restart (not verified).
- [ ] Keynote sees the fonts (not verified).
- [ ] PowerPoint also carries its own copy of Aptos. Does text move in a deck that uses it? (not verified)
- [ ] Font Book shows no duplicates or damaged fonts (not verified).
- [ ] The copied program runs on a Mac without Xcode, on macOS 14 or 15, without being blocked (not verified).
