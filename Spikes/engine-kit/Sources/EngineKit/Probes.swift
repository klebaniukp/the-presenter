import AppKit

public struct DisplayInfo: Equatable, Sendable {
    public let id: UInt32
    public let bounds: CGRect

    public init(id: UInt32, bounds: CGRect) {
        self.id = id
        self.bounds = bounds
    }
}

public struct WindowInfo: Equatable, Sendable {
    public let id, pid, layer: Int
    /// Global coordinates with the origin at the top left of the main display.
    public let bounds: CGRect
    /// Nil when the window is outside every display.
    public let displayID: UInt32?

    public init(id: Int, pid: Int, layer: Int, bounds: CGRect, displayID: UInt32?) {
        self.id = id
        self.pid = pid
        self.layer = layer
        self.bounds = bounds
        self.displayID = displayID
    }
}

public enum WindowProbe {
    /// On-screen windows of a process on every layer, front to back.
    /// Reads no window titles, so it needs no Screen Recording permission.
    public static func windows(ofProcess pid: Int) -> [WindowInfo] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let displays = displays()
        return list.compactMap { window($0, displays: displays) }.filter { $0.pid == pid }
    }

    public static func displays() -> [DisplayInfo] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map { DisplayInfo(id: $0, bounds: CGDisplayBounds($0)) }
    }

    /// The display with the largest overlap; the first one on a tie; nil without any overlap.
    public static func display(for bounds: CGRect, in displays: [DisplayInfo]) -> UInt32? {
        var best: (id: UInt32, area: CGFloat)?
        for display in displays {
            let overlap = display.bounds.intersection(bounds)
            let area = overlap.isNull ? 0 : overlap.width * overlap.height
            if area > (best?.area ?? 0) { best = (display.id, area) }
        }
        return best?.id
    }

    static func window(_ info: [String: Any], displays: [DisplayInfo]) -> WindowInfo? {
        guard let id = info[kCGWindowNumber as String] as? Int,
              let pid = info[kCGWindowOwnerPID as String] as? Int,
              let layer = info[kCGWindowLayer as String] as? Int,
              let dictionary = info[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: dictionary)
        else { return nil }
        return WindowInfo(id: id, pid: pid, layer: layer, bounds: bounds, displayID: display(for: bounds, in: displays))
    }
}

public struct FrontmostApp: Equatable, Sendable {
    public let pid: Int
    public let name: String

    public init(pid: Int, name: String) {
        self.pid = pid
        self.name = name
    }
}

public struct FocusChange: Equatable, Sendable {
    public let before, after: FrontmostApp?
    public var changed: Bool { before?.pid != after?.pid }

    public init(before: FrontmostApp?, after: FrontmostApp?) {
        self.before = before
        self.after = after
    }
}

public struct FocusProbe: Sendable {
    private let read: @Sendable () -> FrontmostApp?

    public init(read: @escaping @Sendable () -> FrontmostApp? = { FocusProbe.frontmost() }) {
        self.read = read
    }

    /// The frontmost app before and after `body`. An app may come forward later than its reply,
    /// so include the wait for the effect in `body`.
    public func around<T>(_ body: () throws -> T) rethrows -> (value: T, focus: FocusChange) {
        let before = read()
        let value = try body()
        return (value, FocusChange(before: before, after: read()))
    }

    /// AppKit refreshes its app list only while the main run loop runs (NSRunningApplication.h). On the main
    /// thread this runs the loop for up to 20 ms. On another thread the caller must keep the main run loop running, not blocked.
    public static func frontmost() -> FrontmostApp? {
        if Thread.isMainThread { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        return NSWorkspace.shared.frontmostApplication.map {
            FrontmostApp(pid: Int($0.processIdentifier), name: $0.localizedName ?? "")
        }
    }
}
