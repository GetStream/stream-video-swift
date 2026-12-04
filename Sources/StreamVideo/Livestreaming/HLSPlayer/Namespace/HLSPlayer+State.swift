//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation

extension HLSPlayer.Namespace {

    /// What the player remembers between actions.
    struct StoreState: Equatable {

        /// Whether the user paused the player.
        var isPausedByUser = false

        /// How many times the player loaded the same stream again since the
        /// stream was last ready to play.
        var reloadCount = 0

        /// The failure that ended the attempts to load the stream. It is
        /// `nil` until the stream is ready again, and the player tells it
        /// once.
        var failure: HLSPlaybackError?

        /// The last failure that loading again may fix. The failure after the
        /// last attempt reports it.
        var lastFailure: HLSPlaybackError?

        /// The error that stopped the playback. It clears when the stream
        /// plays again.
        var playbackError: HLSPlaybackError?

        /// What the player is doing. It is `nil` until the player reports its
        /// first state.
        var playbackState: HLSPlaybackState?

        /// Whether the stream played.
        var hasPlayed = false

        /// Whether the stream played to its end.
        var didEnd = false

        /// How many live-edge seeks run. The state is seeking until the last
        /// one ends.
        var seekCount = 0

        /// Whether a live-edge seek runs.
        var isSeeking: Bool { seekCount > 0 }
    }
}
