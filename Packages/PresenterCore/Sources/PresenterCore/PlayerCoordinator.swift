@MainActor public protocol PlayerFactory: AnyObject {
    /// Returns at once: no file is opened or read. Path metadata may be read, to keep the path inside the library,
    /// and that can wait on a slow or sleeping volume. Throws why there is no player; the operator reads it.
    /// Reads of the item only what `playerInputs(for:)` holds; a player that needs more adds it there.
    func makePlayer(for item: Item, mode: PlaybackMode) throws(PlayerError) -> any Player
}

@MainActor public protocol StageOutput: AnyObject {
    /// Called before the player starts, behind the curtain.
    func attach(_ player: any Player, as id: PlaybackID)
    /// The player has stopped. Its last picture may stay until the curtain opens.
    func detach(_ id: PlaybackID)
    /// Curtain, cover, notices, persist and log. Must return at once.
    func handle(_ effect: ShowEffect, state: ShowState)
}

/// Carries the show controller's effects out on players and timers.
@MainActor public final class PlayerCoordinator: @MainActor ShowEffectHandler {
    public weak var controller: ShowController?
    private let factory: any PlayerFactory
    private weak var output: (any StageOutput)?
    private let sleep: @Sendable (Double) async throws -> Void
    private var current: (id: PlaybackID, player: any Player)?
    private var preloaded: (item: Item, player: any Player, task: Task<Void, Never>)?
    private var timers: [TimerID: Task<Void, Never>] = [:]

    public init(factory: any PlayerFactory, output: any StageOutput,
                sleep: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.factory = factory; self.output = output; self.sleep = sleep
    }

    public func handle(_ effect: ShowEffect, state: ShowState) {
        switch effect {
        case .start(let request): start(request, muted: state.outputCover != .none)
        case .send(let id, let command): send(command, to: id)
        case .stop(let id): stop(id)
        case .preload(let item): preload(item)
        case .cancelPreload(let id): if preloaded?.item.id == id { dropPreloaded() }
        case .startTimer(let id, let seconds): startTimer(id, seconds: seconds)
        case .cancelTimer(let id): timers.removeValue(forKey: id)?.cancel()
        case .setCover(let cover):
            // A covered stage is silent.
            current?.player.isMuted = cover != .none
            output?.handle(effect, state: state)
        case .showCurtain, .hideCurtain, .notify, .persist, .log: output?.handle(effect, state: state)
        }
    }

    private func start(_ request: PlaybackRequest, muted: Bool) {
        if let old = current { stop(old.id) }
        let player: any Player
        if let held = takePreloaded(for: request) {
            player = held
        } else {
            do throws(PlayerError) { player = try factory.makePlayer(for: request.item, mode: request.mode) } catch {
                controller?.send(.player(request.id, .failed(reason: error.reason)))
                return
            }
        }
        let id = request.id
        current = (id, player)
        player.isMuted = muted
        output?.attach(player, as: id)
        player.start(at: request.slide, loops: request.loops) { [weak self] event in
            // A stopped or replaced player may still have something to say.
            guard let self, current?.id == id else { return }
            controller?.send(.player(id, event))
        }
    }

    private func send(_ command: PlayerCommand, to id: PlaybackID) {
        guard let current, current.id == id else { return }
        switch command {
        case .next: current.player.next()
        case .previous: current.player.previous()
        case .goTo(let slide): current.player.goTo(slide: slide)
        }
    }

    private func stop(_ id: PlaybackID) {
        guard let old = current, old.id == id else { return }
        current = nil
        old.player.stop()
        output?.detach(id)
    }

    private func preload(_ item: Item) {
        dropPreloaded()
        let player: any Player
        do throws(PlayerError) { player = try factory.makePlayer(for: item, mode: .primary) } catch {
            controller?.send(.preloadFailed(item.id, reason: error.reason))
            return
        }
        let task = Task { [weak self] in
            do throws(PlayerError) { try await player.preload() } catch {
                // Dropped or already on stage: the failure is of no interest, or `start` reports it.
                guard let self, preloaded?.player === player else { return }
                dropPreloaded()
                controller?.send(.preloadFailed(item.id, reason: error.reason))
            }
        }
        preloaded = (item, player, task)
    }

    /// The core forgets its slot without `cancelPreload` when that item starts, in safe mode too.
    private func takePreloaded(for request: PlaybackRequest) -> (any Player)? {
        guard let held = preloaded, held.item.id == request.item.id else { return nil }
        let item = request.item
        guard request.mode == .primary, held.item.playerInputs(for: .primary) == item.playerInputs(for: .primary) else {
            dropPreloaded()
            return nil
        }
        preloaded = nil
        return held.player
    }

    private func dropPreloaded() {
        guard let held = preloaded else { return }
        preloaded = nil
        held.task.cancel()
        held.player.stop()
    }

    private func startTimer(_ id: TimerID, seconds: Double) {
        timers[id]?.cancel()
        timers[id] = Task { [weak self, sleep] in
            guard (try? await sleep(seconds)) != nil, let self, !Task.isCancelled else { return }
            timers[id] = nil
            controller?.send(.timerFired(id))
        }
    }
}
