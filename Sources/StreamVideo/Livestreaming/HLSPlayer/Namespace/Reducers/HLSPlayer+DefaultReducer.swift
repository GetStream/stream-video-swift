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
            case .play, .playFromLiveEdge:
                updatedState.isPausedByUser = false

            case .pause, .invalidate:
                updatedState.isPausedByUser = true

            case .resume, .seekToLiveEdgeIfBehind:
                break

            case let .setPausedByUser(value):
                updatedState.isPausedByUser = value

            case let .setResumesFromLive(value):
                updatedState.resumesFromLive = value

            case .didReload:
                updatedState.reloadCount += 1

            case .didBecomeReady:
                updatedState.reloadCount = 0
                updatedState.failure = nil

            case let .fail(code):
                // The player tells the failure once, until the stream is
                // ready.
                if updatedState.failure == nil {
                    updatedState.failure = .init(code: code)
                }
            }

            return updatedState
        }
    }
}
