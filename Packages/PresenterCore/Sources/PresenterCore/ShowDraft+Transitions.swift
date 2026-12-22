extension ShowDraft {
    mutating func nextToken() -> UInt64 {
        state.lastToken += 1
        return state.lastToken
    }

    /// The only way new content is started. Always arms a timeout, so a transition cannot stick.
    mutating func begin(_ source: ContentSource, _ item: Item, slide: Int = 1, mode: PlaybackMode = .primary) {
        let from = state.phase
        var anchorBefore = state.queueAnchor
        // Another start of an item that is still starting (safe mode, another slide): still unseen.
        if case .transitioning(let transition) = state.content, transition.to.source == source, transition.to.item.id == item.id {
            anchorBefore = transition.anchorBefore
        }
        effects.append(.showCurtain(.asSeen))
        releaseContent()
        var start = max(1, slide)
        if mode == .safeMode, let count = item.safeMode?.slideCount { start = max(1, min(start, count)) }
        let id = PlaybackID(nextToken())
        let playback = Playback(id: id, source: source, item: item, mode: mode, position: Position(slide: start),
                                loaded: item.playerInputs(for: mode))
        state.content = .transitioning(Transition(from: from, to: playback, anchorBefore: anchorBefore))
        if source == .item { state.interruption = nil } // resumed, or the show has moved on
        if source == .item, state.show.queue.contains(where: { $0.id == item.id }) { state.queueAnchor = item.id }
        if let held = state.preload, held.itemID == item.id {
            // Prepared from something the item no longer is: `start` must not use it.
            if held.inputs != item.playerInputs(for: .primary) { effects.append(.cancelPreload(held.itemID)) }
            state.preload = nil
        }
        effects.append(.start(PlaybackRequest(id: id, item: item, mode: mode, slide: start, loops: source != .item)))
        effects.append(.startTimer(.transition(id), seconds: state.show.settings.transitionTimeoutSeconds))
    }

    mutating func releaseContent() {
        switch state.content {
        case .empty: return
        case .transitioning(let transition):
            effects.append(.cancelTimer(.transition(transition.to.id)))
            effects.append(.stop(transition.to.id))
        case .showing(let playback):
            disarmEndGuard()
            if playback.source == .item {
                state.lastPresented = ResumePoint(item: playback.item, slide: playback.position.slide)
            }
            effects.append(.stop(playback.id))
        }
        state.content = .empty
    }

    mutating func goFallback() {
        if state.show.isSituationalArmed, let situational = state.show.situational {
            begin(.situational, situational)
        } else {
            goLoopOrEmpty()
        }
    }

    mutating func goLoopOrEmpty() {
        if let loop = state.show.loop {
            begin(.loop, loop)
        } else {
            releaseContent()
            effects.append(.notify(.noLoop))
        }
    }

    /// Each failure moves strictly down: primary, safe mode, situational, loop, empty (black).
    mutating func recover(_ failed: Playback, reason: String) {
        effects.append(.notify(.playbackFailed(failed.item.id, failed.mode, reason: reason)))
        if failed.mode == .primary, failed.item.safeMode != nil {
            begin(failed.source, failed.item, slide: failed.position.slide, mode: .safeMode)
            return
        }
        switch failed.source {
        case .item: goFallback()
        case .situational: goLoopOrEmpty()
        case .loop: releaseContent()
        }
    }

    mutating func handleTimer(_ timer: TimerID) {
        switch timer {
        case .transition(let id):
            guard case .transitioning(let transition) = state.content, transition.to.id == id else { return ignore(.stale) }
            recover(transition.to, reason: "timed out")
        case .endGuard(let token):
            guard case .showing(var playback) = state.content, playback.endGuard == token else { return ignore(.stale) }
            playback.endGuard = nil
            state.content = .showing(playback)
        }
    }

    /// Moves the deck on stage somewhere else. It is no longer at its end, even before the player reports the
    /// new position: a Next that arrives first must not end the deck.
    mutating func move(_ id: PlaybackID, _ command: PlayerCommand) {
        disarmEndGuard()
        if case .showing(var playback) = state.content {
            playback.position.isAtEnd = false
            state.content = .showing(playback)
        }
        effects.append(.send(id, command))
    }

    mutating func disarmEndGuard() {
        guard case .showing(var playback) = state.content, let token = playback.endGuard else { return }
        playback.endGuard = nil
        state.content = .showing(playback)
        effects.append(.cancelTimer(.endGuard(token)))
    }
}
