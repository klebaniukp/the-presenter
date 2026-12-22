import Foundation

public struct ShowSettings: Codable, Equatable, Sendable {
    public var defaultEndPolicy: EndOfDeckPolicy
    public var endGuardSeconds: Double? // nil: guard off
    public var transitionTimeoutSeconds: Double
    static let endGuardLimits = 0.1...60.0
    static let transitionTimeoutLimits = 1.0...300.0
    public init(defaultEndPolicy: EndOfDeckPolicy = .nextInQueue, endGuardSeconds: Double? = 3,
                transitionTimeoutSeconds: Double = 10) {
        self.defaultEndPolicy = defaultEndPolicy; self.endGuardSeconds = endGuardSeconds
        self.transitionTimeoutSeconds = transitionTimeoutSeconds
    }
}

/// Item ids are unique across loop, situational and queue: commands and edits find an item by its id alone.
/// Ingest must ensure it; `normalized()` only drops repeats inside the queue.
public struct Show: Codable, Equatable, Sendable {
    public var loop: Item? // nil only until the operator has chosen one
    public var situational: Item?
    public var isSituationalArmed: Bool
    public var queue: [Item]
    public var settings: ShowSettings
    public init(loop: Item? = nil, situational: Item? = nil, isSituationalArmed: Bool = false,
                queue: [Item] = [], settings: ShowSettings = .init()) {
        self.loop = loop; self.situational = situational; self.isSituationalArmed = isSituationalArmed
        self.queue = queue; self.settings = settings
    }

    /// The first queue item after `anchor`; the first item when `anchor` is nil or not in the queue.
    public func item(after anchor: ItemID?) -> Item? {
        guard let anchor, let index = queue.firstIndex(where: { $0.id == anchor }) else { return queue.first }
        return index + 1 < queue.count ? queue[index + 1] : nil
    }

    public func endPolicy(for item: Item) -> EndOfDeckPolicy { item.endPolicy ?? settings.defaultEndPolicy }

    /// Drops repeated queue ids (first wins), replaces unusable durations and brings the others within the limits.
    public func normalized() -> Show {
        var copy = self
        var seen = Set<ItemID>()
        copy.queue = queue.filter { seen.insert($0.id).inserted }
        if let seconds = settings.endGuardSeconds {
            copy.settings.endGuardSeconds = seconds.isFinite && seconds > 0
                ? seconds.limited(to: ShowSettings.endGuardLimits) : nil
        }
        let timeout = settings.transitionTimeoutSeconds
        copy.settings.transitionTimeoutSeconds = timeout.isFinite && timeout > 0
            ? timeout.limited(to: ShowSettings.transitionTimeoutLimits) : ShowSettings().transitionTimeoutSeconds
        return copy
    }
}

private extension Double {
    func limited(to range: ClosedRange<Double>) -> Double { min(max(self, range.lowerBound), range.upperBound) }
}
