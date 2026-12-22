extension ShowDraft {
    mutating func handle(_ command: OperatorCommand) {
        switch command {
        case .goLoop:
            guard let loop = state.show.loop else { return refuse(.noLoop) }
            go(.loop, loop)
        case .goSituational:
            guard let situational = state.show.situational else { return refuse(.noSituational) }
            go(.situational, situational)
        case .goNextInQueue:
            // A double click must not skip a speaker.
            if case .transitioning(let transition) = state.content, transition.to.source == .item { return ignore(.transitioning) }
            guard let next = state.show.item(after: state.queueAnchor) else { return refuse(.queueFinished) }
            go(.item, next)
        case .goItem(let id):
            guard let (source, item) = resolve(id) else { return refuse(.unknownItem(id)) }
            go(source, item)
        case .returnTo(let id, let slide):
            guard let (source, item) = resolve(id) else { return refuse(.unknownItem(id)) }
            go(source, item, slide: max(1, slide))
        case .freeze: toggleFreeze()
        case .confirmEnd: confirmEnd()
        case .dismissResume:
            if state.interruption == nil { return ignore(.unavailable) }
            state.interruption = nil
        }
    }

    private mutating func refuse(_ notice: OperatorNotice) {
        effects.append(.notify(notice))
        ignore(.unavailable)
    }

    private func resolve(_ id: ItemID) -> (ContentSource, Item)? {
        if let item = state.show.queue.first(where: { $0.id == id }) { return (.item, item) }
        if let loop = state.show.loop, loop.id == id { return (.loop, loop) }
        if let situational = state.show.situational, situational.id == id { return (.situational, situational) }
        if let playback = state.playback, playback.item.id == id { return (playback.source, playback.item) }
        if let resume = state.interruption?.point, resume.item.id == id { return (.item, resume.item) }
        if let resume = state.lastPresented, resume.item.id == id { return (.item, resume.item) }
        return nil
    }

    /// `slide == nil` means "be on this item": it never restarts an item that is already on.
    private mutating func go(_ source: ContentSource, _ item: Item, slide: Int? = nil) {
        let wasCovered = state.cover != .none
        defer { state.cover = .none }
        let same = state.playback.flatMap { $0.source == source && $0.item.id == item.id ? $0 : nil }
        guard let current = same, !current.hasEnded else {
            cancelUnseenStart()
            // Back into a deck that ended in safe mode: like Previous, do not try the failed player again.
            let mode = slide == nil ? nil : same?.mode
            return begin(source, item, slide: slide ?? 1, mode: mode ?? .primary)
        }
        if let slide {
            switch state.content {
            case .showing:
                return move(current.id, .goTo(slide: slide))
            case .transitioning where current.position.slide != slide:
                return begin(source, item, slide: slide, mode: current.mode)
            default: break
            }
        }
        if !wasCovered { ignore(.alreadyThere) }
    }

    /// The operator replaces a queue item nobody has seen: it does not count as presented. A failed start does.
    private mutating func cancelUnseenStart() {
        guard case .transitioning(let transition) = state.content, transition.to.source == .item else { return }
        state.queueAnchor = transition.anchorBefore
    }
}
