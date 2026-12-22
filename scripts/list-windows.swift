// Prints one "width x height" line per on-screen, normal-level window of a process.
// Reads only owner, layer and bounds, so it needs no Screen Recording permission.
import CoreGraphics

guard CommandLine.arguments.count == 2, let pid = Int(CommandLine.arguments[1]) else {
    fatalError("usage: list-windows.swift <pid>")
}
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    as? [[String: Any]] ?? []
for window in windows
where window[kCGWindowOwnerPID as String] as? Int == pid && window[kCGWindowLayer as String] as? Int == 0 {
    let bounds = window[kCGWindowBounds as String] as? [String: Double] ?? [:]
    print("\(Int(bounds["Width"] ?? 0)) x \(Int(bounds["Height"] ?? 0))")
}
