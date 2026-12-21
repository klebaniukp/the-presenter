# Presenter — Discovery addendum: universal clicker input (USB + Bluetooth)

*27 Nov 2026 · extends §4 of 01-architecture-and-format-handling.md*

## Answer
Yes. macOS's HID layer (IOKit HID / the newer Swift CoreHID framework) treats a clicker as a HID device whatever the transport: USB dongle (2.4 GHz), Bluetooth Classic, or Bluetooth LE. The same code enumerates, matches, seizes and reads all of them. Transport is just a device property ("USB", "Bluetooth", BLE), useful for display and diagnostics, not a separate code path.

## Clicker families to support
| Family | Examples | How it appears on the Mac | Capture |
|---|---|---|---|
| 2.4 GHz USB dongle | Logitech R400/R500 (dongle mode), Kensington, Norwii, DSAN Perfect Cue, generic | HID keyboard (+ sometimes mouse / consumer-control) over USB | Seize via HID |
| Bluetooth (Classic / LE) as keyboard | Satechi R1/R2, Microsoft Presenter+, Logitech R500 BT mode, dual-mode generics | HID keyboard over Bluetooth | Seize via HID (same code) |
| Media-key / "multimedia mode" remotes | Satechi R2 in M mode, camera-shutter style remotes | HID consumer-control page (volume, play/pause, next track) | Seize via HID; map consumer usages |
| Vendor-software clickers | Logitech Spotlight with Logi Options+ | Vendor app may seize the device itself and re-inject virtual key events | Fallback: global event tap, or ask user to disable vendor app for the device |
| Phone as clicker | iPhone/Android | Not HID — Presenter's LAN web remote | Built-in |

## Design: one "Input Device Manager"
1. **Enumerate** all HID devices; listen for hot-plug and Bluetooth connect/disconnect.
2. **Learn mode**: "Press any button on the clicker" → record the device that fired (vendor ID, product ID, serial, transport). Works identically for USB and BT. A dual-mode clicker shows up as two different devices (dongle vs BT) — learn both, or learn per event.
3. **Seize** each learned device exclusively → its presses never reach Finder, PowerPoint, Keynote or anything else. Laptop keyboard untouched.
4. **Normalise to actions**: keyboard usages (arrows, PgUp/PgDn, B, period, F5, Esc, Tab) and consumer usages (volume, next/prev track, play/pause) → Next / Previous / Black / custom. Per-device profiles, with built-in presets for common models and auto-detection by vendor/product ID.
5. **Fallback chain** per device: seize → global event tap (if seize fails, e.g. vendor software) → warn operator.
6. **Status in presenter view**: connected/disconnected, transport icon, last press, battery where the device reports it.

## Bluetooth-specific risks and mitigations
- **Sleep / reconnect lag**: BT clickers power down when idle; the first press after waking can be slow or lost. Mitigation: show "clicker asleep/disconnected" in the presenter view; operator tip to press once before the speaker walks on.
- **Random disconnects**: there are reports of Bluetooth LE HID instability after OS upgrades (e.g. macOS 27). Mitigation: reconnect detection + immediate re-seize; never upgrade macOS during an event season without testing.
- **Pairing friction on stage**: BT pairing is per-Mac and can trigger macOS's Keyboard Setup Assistant. Prefer pre-paired house clickers; for speakers' own BT clickers, pair in the green room.
- **Radio interference**: busy venues (many BT devices, Wi-Fi) are harder on BT than on dedicated 2.4 GHz dongles. Recommend a dongle clicker as the house standard, BT as supported but secondary.
- **Two Macs grabbing one clicker**: a BT clicker paired to several hosts may connect to the wrong one. Profile shows which host it's connected to.
- **Multi-mode remotes**: the same remote sends different codes in "P" vs "M" mode — profiles cover both, so a speaker flipping the switch doesn't break the show.

## Spike additions
- Seize test over Bluetooth Classic and BLE (Satechi R1, Microsoft Presenter+, a dual-mode generic).
- Consumer-page (media key) capture with seize.
- Wake-from-sleep latency per clicker.
- Behaviour with Logi Options+ / Karabiner installed.
- CoreHID (Swift, macOS 15+) vs IOKit HID Manager — pick one API surface.

## Sources
- HID transport property (USB / Bluetooth): https://developer.apple.com/library/mac/technotes/tn2187/_index.html · https://docs.rs/crate/iohidmanager/0.10.2/source/src/hid/keys.rs
- CoreHID transport check: https://developer.apple.com/documentation/corehid/communicatingwithhiddevices.md
- Exclusive access to Bluetooth keyboard HID remotes: https://developer.apple.com/forums/thread/795686
- BLE HID disconnects on macOS 27: https://developer.apple.com/forums/thread/845857
- Multi-mode BT remotes: https://www.bhphotovideo.com/c/product/1662650-REG/satechi_st_btmr2m_r2_bluetooth_multimedia_remote.html
