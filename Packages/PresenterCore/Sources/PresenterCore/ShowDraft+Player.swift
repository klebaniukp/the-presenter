extension ShowDraft {
    mutating func handle(_ event: PlayerEvent, from id: PlaybackID) {
        guard var playback = state.playback, playback.id == id else { return ignore(.stale) }
        switch (state.content, event) {
        case (.transitioning, .started(let position)):
            playback.position = position
            state.content = .showing(playback)
            effects += [.cancelTimer(.transition(id)), .hideCurtain]
        case (.transitioning(var transition), .positionChanged(let position)):
            transition.to.position = position
            state.content = .transitioning(transition)
        case (.transitioning, .ended): recover(playback, reason: "ended before it was shown")
        case (_, .failed(let reason)):
            if playback.hasEnded { return ignore(.stale) } // its last frame is already held by the curtain
            recover(playback, reason: reason)
        case (_, .positionChanged(let position)):
            if playback.hasEnded { return ignore(.stale) }
            if !position.isAtEnd { disarmEndGuard(); playback.endGuard = nil }
            playback.position = position
            state.content = .showing(playback)
        case (_, .ended):
            if playback.hasEnded { return ignore(.stale) }
            playback.hasEnded = true
            state.content = .showing(playback)
            effects.append(.showCurtain(.lastFrame(id)))
            playerEnded(playback)
        case (_, .started): ignore(.stale)
        }
    }
}
