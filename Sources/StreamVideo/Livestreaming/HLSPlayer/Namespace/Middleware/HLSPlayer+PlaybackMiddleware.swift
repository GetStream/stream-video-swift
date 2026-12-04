//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Foundation

extension HLSPlayer.Namespace {

    /// Plays, pauses, and seeks the `AVPlayer` for the commands of the player.
    ///
    /// `AVPlayer` is main-actor isolated in the SDK, so the middleware
    /// calls it on the main actor.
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
                seek(to: backend.liveEdgeTargetIfBehind())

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
                seek(to: backend.liveEdgeTarget())
            }
            backend.play()
        }

        /// Seeks to `target`, and tells the state when the seek starts and
        /// ends. Does nothing without a target.
        @MainActor
        private func seek(to target: CMTime?) {
            guard let target else { return }
            dispatcher?.dispatch(.beginSeeking)
            let disposableBag = disposableBag
            // The seek can end on any thread.
            backend.seek(to: target) { [weak self] in
                guard let self else { return }
                Task(disposableBag: disposableBag) { @MainActor [weak self] in
                    self?.didEndSeeking()
                }
            }
        }

        @MainActor
        private func didEndSeeking() {
            let timeControl = TimeControl(
                status: backend.timeControlStatus,
                reason: backend.reasonForWaitingToPlay,
                hasItem: backend.currentItem != nil
            )
            dispatcher?.dispatch(.endSeeking(timeControl))
        }
    }
}
