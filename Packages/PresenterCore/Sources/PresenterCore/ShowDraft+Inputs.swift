extension ShowDraft {
    mutating func handle(_ action: InputAction) {
        if action == .black { return toggleBlack() }
        if state.content == .empty { return ignore(.nothingToShow) }
        switch state.cover {
        case .frozen: return ignore(.frozen)
        case .black: state.cover = .none // reveal only: the speaker sees where they are before moving
            return
        case .none: break
        }
        guard case .showing(let playback) = state.content else { return ignore(.transitioning) }
        guard playback.source == .item else { return ignore(.notPresenting) }
        if action == .next {
            if playback.hasEnded || playback.position.isAtEnd { reachEnd(playback, byPress: true) } else {
                effects.append(.send(playback.id, .next))
            }
        } else if playback.hasEnded {
            begin(.item, playback.item, slide: playback.position.slide, mode: playback.mode)
        } else {
            disarmEndGuard()
            effects.append(.send(playback.id, .previous))
        }
    }

    private mutating func toggleBlack() {
        if state.content == .empty { return ignore(.nothingToShow) }
        disarmEndGuard()
        state.cover = state.cover == .black ? .none : .black
    }

    mutating func toggleFreeze() {
        if state.outputCover == .black { return ignore(.nothingToShow) }
        disarmEndGuard()
        state.cover = state.cover == .frozen ? .none : .frozen
    }
}
