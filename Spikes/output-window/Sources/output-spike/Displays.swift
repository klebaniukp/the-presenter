import AppKit
import ColorSync
import OutputWindowKit

/// The active displays, and mirrored ones, which are not all "active". A sleeping display is left
/// out, so it does not count as a second display to put Terminal on.
func connectedDisplays() -> [Display]? {
    var count: UInt32 = 0
    guard CGGetOnlineDisplayList(0, nil, &count) == .success else { return nil }
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return nil }
    return ids.prefix(Int(count))
        .filter { CGDisplayIsActive($0) != 0 || CGDisplayIsInMirrorSet($0) != 0 }
        .map { id in
            let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue()
            return Display(
                id: id, uuid: uuid.map { CFUUIDCreateString(nil, $0) as String } ?? "",
                bounds: CGDisplayBounds(id), mirrored: CGDisplayIsInMirrorSet(id) != 0)
        }
}

/// Front to back. Reads only what needs no Screen Recording permission.
func windowList(_ options: CGWindowListOption) -> [Window] {
    let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
    return list.compactMap { info in
        guard let id = info[kCGWindowNumber as String] as? Int, let pid = info[kCGWindowOwnerPID as String] as? Int,
            let layer = info[kCGWindowLayer as String] as? Int, let alpha = info[kCGWindowAlpha as String] as? Double,
            let bounds = info[kCGWindowBounds as String] as? NSDictionary,
            let rect = CGRect(dictionaryRepresentation: bounds)
        else { return nil }
        return Window(id: id, pid: pid, layer: layer, bounds: rect, alpha: alpha)
    }
}

struct SystemDesktop: Desktop {
    /// An unreadable list counts as no display, which hides the window.
    func displays() -> [Display] { connectedDisplays() ?? [] }
    func windows() -> [Window] { windowList(.optionOnScreenOnly) }
    func frontmostPID() -> Int? { NSWorkspace.shared.frontmostApplication.map { Int($0.processIdentifier) } }
}

/// Passes both display signals, and waking up, to the session. Lives until the process ends.
@MainActor
final class DisplayWatch {
    private static var session: OutputSession?

    static func start(_ session: OutputSession) {
        self.session = session
        CGDisplayRegisterReconfigurationCallback(
            { _, flags, _ in
                // The call before a change carries no details.
                guard !flags.contains(.beginConfigurationFlag) else { return }
                let added = flags.contains(.addFlag)
                MainActor.assumeIsolated { DisplayWatch.session?.displaysChanged(.callback, added: added) }
            }, nil)
        observe(NotificationCenter.default, NSApplication.didChangeScreenParametersNotification, .notification)
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.screensDidWakeNotification, .wake)
    }

    private static func observe(_ center: NotificationCenter, _ name: Notification.Name, _ signal: DisplaySignal) {
        center.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { DisplayWatch.session?.displaysChanged(signal) }
        }
    }
}

@MainActor
func listDisplays() -> Int32 {
    // Without the application object, `screensHaveSeparateSpaces` answers false.
    _ = NSApplication.shared
    guard let displays = connectedDisplays() else {
        printError("could not read the display list")
        return 1
    }
    let screenNumber = NSDeviceDescriptionKey("NSScreenNumber")
    print("separate Spaces: \(NSScreen.screensHaveSeparateSpaces ? "on" : "off")")
    for (index, display) in displays.enumerated() {
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[screenNumber] as? NSNumber)?.uint32Value == display.id
        }
        let mode = CGDisplayCopyDisplayMode(display.id)
        let rate = mode?.refreshRate ?? 0
        let hertz = rate > 0 ? Int(rate.rounded()) : screen?.maximumFramesPerSecond ?? 0
        let bounds = display.bounds
        print([
            "D\(index + 1)", display.uuid, "\"\(screen?.localizedName ?? "unknown")\"",
            "bounds \(Int(bounds.minX)),\(Int(bounds.minY)) \(Int(bounds.width))x\(Int(bounds.height))",
            "pixels \(mode?.pixelWidth ?? 0)x\(mode?.pixelHeight ?? 0)",
            "\(hertz) Hz",
            "built-in \(CGDisplayIsBuiltin(display.id) != 0 ? "yes" : "no")",
            "main \(CGDisplayIsMain(display.id) != 0 ? "yes" : "no")",
            "mirrored \(display.mirrored ? "yes" : "no")",
        ].joined(separator: "  "))
    }
    return 0
}
