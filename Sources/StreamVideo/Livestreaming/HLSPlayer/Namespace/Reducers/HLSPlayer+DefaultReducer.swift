//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation

extension HLSPlayer.Namespace {

    /// Applies the actions to the state of the player.
    final class DefaultReducer: Reducer<HLSPlayer.Namespace>, @unchecked Sendable {

        override func reduce(
            state: State,
            action: Action,
            file: StaticString,
            function: StaticString,
            line: UInt
        ) async throws -> State {
            var updatedState = state

            switch action {
            case .play:
                updatedState.isPausedByUser = false

            case .pause:
                updatedState.isPausedByUser = true

            case let .setPausedByUser(value):
                updatedState.isPausedByUser = value

            case .didReload:
                updatedState.reloadCount += 1

            case .didBecomeReady:
                updatedState.reloadCount = 0
                updatedState.failure = nil
                updatedState.lastFailure = nil

            case let .didRecordFailure(error):
                updatedState.lastFailure = error

            case let .fail(error):
                // The error shows even when the player failed before and the
                // stream played in between. The player tells the failure
                // once, until the stream is ready.
                updatedState.playbackError = error
                updatedState.playbackState = nil
                if updatedState.failure == nil {
                    updatedState.failure = error
                }

            case let .didChangeTimeControl(timeControl):
                apply(timeControl, to: &updatedState)

            case .didEnd:
                updatedState.didEnd = true
                updatedState.playbackState = .ended

            case .beginSeeking:
                updatedState.seekCount += 1
                updatedState.playbackState = .seeking

            case let .endSeeking(timeControl):
                guard updatedState.isSeeking else { break }
                updatedState.seekCount -= 1
                guard !updatedState.isSeeking else { break }
                if updatedState.didEnd {
                    updatedState.playbackState = .ended
                } else {
                    apply(timeControl, to: &updatedState)
                }

            case .resume, .seekToLiveEdgeIfBehind, .invalidate:
                break
            }

            return updatedState
        }

        // MARK: - Private Helpers

        /// Publishes what the player does. A player that waits to play is
        /// loading until it played, and buffering after. A player that is
        /// paused before its first play, and that the user did not pause, is
        /// loading too. The state keeps its value while the player has no
        /// item to play, and while the stream has ended or a seek runs. After
        /// a failure it stays `nil`, until the stream plays again.
        private func apply(_ timeControl: TimeControl, to state: inout State) {
            switch timeControl.status {
            case .playing:
                state.hasPlayed = true
                state.didEnd = false
                // Playing means the stream recovered from the error.
                state.playbackError = nil
                state.playbackState = .playing
            case .paused:
                guard
                    timeControl.hasItem,
                    !state.didEnd,
                    !state.isSeeking,
                    state.playbackError == nil
                else { return }
                state.playbackState = state.hasPlayed || state.isPausedByUser
                    ? .paused
                    : .loading
            case .waitingToPlayAtSpecifiedRate:
                // Like the stats collector, an empty player is not a wait.
                guard
                    timeControl.reason != .noItemToPlay,
                    !state.isSeeking,
                    state.playbackError == nil
                else { return }
                state.didEnd = false
                state.playbackState = state.hasPlayed ? .buffering : .loading
            @unknown default:
                break
            }
        }
    }
}
