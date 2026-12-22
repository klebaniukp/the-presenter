extension ShowState {
    /// The item most likely to be needed next: the next queued item, else (while a deck is on) the fallback.
    var preloadCandidate: Item? {
        guard case .showing(let playback) = content else { return nil }
        if let next = show.item(after: queueAnchor) { return next }
        guard playback.source == .item else { return nil }
        if show.isSituationalArmed, let situational = show.situational { return situational }
        return show.loop
    }
}

extension ShowDraft {
    mutating func updatePreload() {
        guard case .showing = state.content else { return } // never compete with a start in progress
        let wanted = state.preloadCandidate
        let slot = wanted.map {
            PreloadSlot(itemID: $0.id, libraryPath: $0.libraryPath, inputs: $0.playerInputs(for: .primary))
        }
        guard slot != state.preload else { return }
        if let old = state.preload { effects.append(.cancelPreload(old.itemID)) }
        if let wanted { effects.append(.preload(wanted)) }
        state.preload = slot
    }

    /// The slot stays, so a failing preload is not retried in a loop. The real start still tries, then degrades.
    mutating func preloadFailed(_ id: ItemID, reason: String) {
        guard state.preload?.itemID == id else { return ignore(.stale) }
        effects.append(.notify(.preloadFailed(id, reason: reason)))
    }
}
