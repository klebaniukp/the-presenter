extension ShowDraft {
    /// Editing never changes what the audience sees.
    mutating func replaceShow(with newShow: Show) {
        let old = state.show
        let new = newShow.normalized()
        state.show = new
        let kept = Set(new.queue.map(\.id))
        if let anchor = state.queueAnchor, !kept.contains(anchor) {
            // The anchor was removed: step back to the nearest earlier item that is still queued.
            let before = old.queue.prefix { $0.id != anchor }
            state.queueAnchor = before.last { kept.contains($0.id) }?.id
        }
        let items = new.queue + [new.loop, new.situational].compactMap { $0 }
        switch state.content {
        case .empty: break
        case .showing(let playback):
            state.content = .showing(playback.refreshed(from: items))
        case .transitioning(let transition):
            state.content = .transitioning(Transition(from: transition.from, to: transition.to.refreshed(from: items)))
        }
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
