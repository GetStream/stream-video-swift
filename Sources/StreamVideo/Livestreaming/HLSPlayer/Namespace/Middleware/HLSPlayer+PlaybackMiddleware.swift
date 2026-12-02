//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation

extension HLSPlayer.Namespace {

    /// Plays, pauses, and seeks the `AVPlayer` for the commands of the player.
    final class PlaybackMiddleware: Middleware<HLSPlayer.Namespace>, @unchecked Sendable {

        private let backend: HLSPlayerBackend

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
            switch action {
            case .play:
                play(resumesFromLive: state.resumesFromLive)

            case .resume:
                guard !state.isPausedByUser else { return }
                play(resumesFromLive: state.resumesFromLive)

            case .seekToLiveEdgeIfBehind:
                guard state.resumesFromLive, !state.isPausedByUser else { return }
                backend.seekToLiveEdgeIfBehind()

            case .pause:
                backend.pause()

            case .playFromLiveEdge:
                backend.seekToLiveEdge()
                backend.play()

            case .invalidate:
                backend.pause()
                backend.replaceCurrentItem(with: nil)

            default:
                break
            }
        }

        // MARK: - Private Helpers

        private func play(resumesFromLive: Bool) {
            // A player that already plays does not seek, because a seek
            // during playback would stall it.
            if resumesFromLive, backend.rate == 0 {
                backend.seekToLiveEdge()
            }
            backend.play()
        }
    }
}
