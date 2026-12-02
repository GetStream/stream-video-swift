//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation

extension HLSPlayer.Namespace {

    /// What the player remembers between actions.
    struct StoreState: Equatable {

        /// Whether the user paused the player.
        var isPausedByUser = false

        /// Whether the player stays at the live edge.
        var resumesFromLive = true

        /// How many times the player loaded the same stream again since the
        /// stream was last ready to play.
        var reloadCount = 0

        /// Why the player failed to load the stream. It is `nil` until the
        /// stream is ready again.
        var failure: Failure?
    }
}

extension HLSPlayer.Namespace.StoreState {

    /// The failure that ended the attempts to load the stream.
    struct Failure: Equatable {

        /// The code of a failure that AVFoundation did not report, or `nil`.
        var code: String?
    }
}
