extension ShowDraft {
    /// Editing never changes what the audience sees.
    mutating func replaceShow(with newShow: Show, resumable: [Item]) {
        let old = state.show
        let new = newShow.normalized()
        state.show = new
        let kept = Set(new.queue.map(\.id))
        /// A removed anchor steps back to the nearest earlier item that is still queued.
        func surviving(_ anchor: ItemID?) -> ItemID? {
            guard let anchor, !kept.contains(anchor) else { return anchor }
            return old.queue.prefix { $0.id != anchor }.last { kept.contains($0.id) }?.id
        }
        state.queueAnchor = surviving(state.queueAnchor)
        let items = new.queue + [new.loop, new.situational].compactMap { $0 } + resumable
        switch state.content {
        case .empty: break
        case .showing(let playback):
            state.content = .showing(playback.refreshed(from: items))
        case .transitioning(var transition):
            transition.to = transition.to.refreshed(from: items)
            transition.anchorBefore = surviving(transition.anchorBefore)
            state.content = .transitioning(transition)
        }
        // The deck on stage may have been removed and put back: the queue goes on after it, not with it.
        if let playback = state.playback, playback.source == .item, kept.contains(playback.item.id) {
            state.queueAnchor = playback.item.id
        }
        // Nobody has seen a starting player, so it starts again from the new version, behind the same curtain.
        if case .transitioning(let transition) = state.content, transition.to.mode == .primary, transition.to.isOutdated {
            begin(transition.to.source, transition.to.item, slide: transition.to.position.slide)
        }
    }

    /// So that a deck that has left the show is not started from what its copy said when it left.
    mutating func refreshResumePoints(from items: [Item]) {
        func newer(_ item: Item?) -> Item? { items.first { $0.id == item?.id } }
        if let item = newer(state.interruption?.point.item) { state.interruption?.point.item = item }
        if let item = newer(state.lastPresented?.item) { state.lastPresented?.item = item }
    }
}

private extension Playback {
    /// Picks up edits such as a new policy or new safe-mode assets. A removed item keeps its copy.
    func refreshed(from items: [Item]) -> Playback {
        var copy = self
        copy.item = items.first { $0.id == item.id } ?? item
        return copy
    }
}
