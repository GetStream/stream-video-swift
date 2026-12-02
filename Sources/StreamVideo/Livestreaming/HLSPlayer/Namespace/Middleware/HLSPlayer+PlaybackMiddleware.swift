//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation

extension HLSPlayer.Namespace {

    /// Plays, pauses, and seeks the `AVPlayer` for the commands of the player.
    ///
    /// Apple does not document the threads that `AVPlayer` accepts, and
    /// reports show crashes and rendering faults off the main thread. So the
    /// middleware calls the player on the main actor.
    final class PlaybackMiddleware: Middleware<HLSPlayer.Namespace>, @unchecked Sendable {

        private let backend: HLSPlayerBackend
        private let disposableBag = DisposableBag()

        init(backend: HLSPlayerBackend) {
            self.backend = backend
            super.init()
        }

        override func apply(
            state: State,
            action: Action,
            file: StaticString,
            function: StaticString,
            line: UInt
        ) {
            Task(disposableBag: disposableBag) { @MainActor [weak self] in
                self?.handle(action, state: state)
            }
        }

        // MARK: - Private Helpers

        @MainActor
        private func handle(_ action: Action, state: State) {
            switch action {
            case .play:
                play()

            case .resume:
                guard !state.isPausedByUser else { return }
                play()

            case .seekToLiveEdgeIfBehind:
                guard !state.isPausedByUser else { return }
                backend.seekToLiveEdgeIfBehind()

            case .pause:
                backend.pause()

            case .invalidate:
                backend.pause()
                backend.replaceCurrentItem(with: nil)

            default:
                break
            }
        }

        @MainActor
        private func play() {
            // A player that already plays does not seek, because a seek
            // during playback would stall it.
            if backend.rate == 0 {
                backend.seekToLiveEdge()
            }
            backend.play()
        }
    }
}
