/// What is above our window on the target display.
public enum Stacking: Equatable, Sendable {
    case top
    case below(engine: [Window], others: [Window])
    case notListed
}

/// Order only: it says nothing about the frame or the alpha of our own window.
/// A window above ours counts if it is visible and covers at least 1% of the display.
public func stacking(ours: Int, enginePID: Int?, on display: Display, windows: [Window]) -> Stacking {
    guard let index = windows.firstIndex(where: { $0.id == ours }) else { return .notListed }
    let above = windows[..<index].filter { $0.alpha > 0 && coverage($0.bounds, of: display.bounds) >= 0.01 }
    guard !above.isEmpty else { return .top }
    return .below(engine: above.filter { $0.pid == enginePID }, others: above.filter { $0.pid != enginePID })
}

/// The frontmost engine window that covers at least 95% of the display now and did not in the baseline,
/// which is taken before the show starts. So a maximised editor does not count as a show.
public func showWindow(enginePID: Int, on display: Display, baseline: [Window], now: [Window]) -> Window? {
    func covers(_ window: Window) -> Bool {
        window.pid == enginePID && window.alpha > 0 && coverage(window.bounds, of: display.bounds) >= 0.95
    }
    let before = Set(baseline.filter(covers).map(\.id))
    return now.first { covers($0) && !before.contains($0.id) }
}

/// How one level did over all its samples.
public enum LevelResult: Equatable, Sendable {
    case clean
    /// Only other apps' windows were above; the number of samples affected.
    case othersAbove(Int)
    case failed
}

/// An engine window above ours, or ours not listed, fails the level; so do no samples at all.
/// A sample where our own frame or alpha is wrong has to be passed in as `notListed`.
public func levelResult(_ samples: [Stacking]) -> LevelResult {
    guard !samples.isEmpty else { return .failed }
    var affected = 0
    for sample in samples {
        switch sample {
        case .top: break
        case .notListed: return .failed
        case .below(let engine, let others):
            guard engine.isEmpty else { return .failed }
            if !others.isEmpty { affected += 1 }
        }
    }
    return affected == 0 ? .clean : .othersAbove(affected)
}

/// The lowest clean level; without one, the lowest level with only others above. Nil: all failed.
public func ladderResult(_ steps: [(level: Int, result: LevelResult)]) -> (level: Int, result: LevelResult)? {
    let ascending = steps.sorted { $0.level < $1.level }
    return ascending.first { $0.result == .clean } ?? ascending.first { $0.result != .failed }
}

/// The ways out of a test window, each proven on its own (row 0).
public enum Exit: String, Codable, CaseIterable, Sendable {
    case key, mouse, time
    case controlC = "control-c"
    case hangup, stuck
}

/// An exit is proven only if it is the one that fired and the window is gone.
public func safetyResult(expected: Exit, fired: Exit?, windowListed: Bool) -> Bool {
    fired == expected && !windowListed
}

/// The window levels to try, lowest first. `named` are status, pop-up, screen saver and shielding;
/// the highest of them is taken as shielding. Nothing below the engine's layer is tried, and then
/// every value is limited to shielding + 1.
public func ladder(engineLayer: Int, named: [Int]) -> [Int] {
    let candidates = (named + [engineLayer, engineLayer + 1]).filter { $0 >= engineLayer }
    return Set(candidates.map { limitedLevel($0, named: named) }).sorted()
}

/// `level`, but not above shielding + 1, which is just below the cursor.
public func limitedLevel(_ level: Int, named: [Int]) -> Int {
    min(level, named.max().map { $0 + 1 } ?? .max)
}
