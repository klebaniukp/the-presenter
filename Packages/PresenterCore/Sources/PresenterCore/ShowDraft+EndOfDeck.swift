extension ShowDraft {
    /// `playback` is the current content. `byPress` is false for a video that ran out: the end guard is about accidental presses.
    mutating func reachEnd(_ playback: Playback, byPress: Bool) {
        let policy = state.show.endPolicy(for: playback.item)
        if policy == .hold { return ignore(.heldAtEnd) }
        if byPress, playback.endGuard == nil, let seconds = state.show.settings.endGuardSeconds {
            var guarded = playback
            let token = nextToken()
            guarded.endGuard = token
            state.content = .showing(guarded)
            effects.append(.startTimer(.endGuard(token), seconds: seconds))
            return
        }
        leaveDeck(policy)
    }

    /// The player ended the deck itself, or as the result of a Next we could not recognise as the last one.
    mutating func playerEnded(_ playback: Playback) {
        guard playback.source == .item, state.cover == .none,
              state.show.endPolicy(for: playback.item) != .hold else { return }
        // What is running, not what the item was edited into since. A safe-mode player has no kind of its own.
        let isVideo = (playback.loaded?.kind ?? playback.item.kind) == .video
        if playback.endGuard != nil, !isVideo { return } // only a press or the operator confirms the guard
        reachEnd(playback, byPress: !isVideo)
    }

    mutating func confirmEnd() {
        guard case .showing(let playback) = state.content, playback.endGuard != nil else { return ignore(.noEndGuard) }
        leaveDeck(state.show.endPolicy(for: playback.item))
    }

    private mutating func leaveDeck(_ policy: EndOfDeckPolicy) {
        disarmEndGuard()
        switch policy {
        case .nextInQueue:
            if let next = state.show.item(after: state.queueAnchor) { begin(.item, next) } else { goFallback() }
        case .fallback: goFallback()
        case .hold: break
        case .black: state.cover = .black
        }
    }
}
