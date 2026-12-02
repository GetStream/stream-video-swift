//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation

extension HLSPlayer.Namespace {

    /// The commands and the events that change the player.
    enum StoreAction: Sendable, Equatable, StoreActionBoxProtocol {

        /// Plays the stream. A stopped player continues near the live edge.
        case play

        /// Plays the stream, unless the user paused it.
        case resume

        /// Pauses the stream, and keeps it paused.
        case pause

        /// Restarts near the live edge and plays.
        case playFromLiveEdge

        /// Seeks to the live edge when the player is behind it, unless the
        /// player stays where it is.
        case seekToLiveEdgeIfBehind

        /// Stops the stream and empties the player.
        case invalidate

        /// The app paused or played the player.
        case setPausedByUser(Bool)

        /// Sets whether the player stays at the live edge.
        case setResumesFromLive(Bool)

        /// The player loaded the same stream again.
        case didReload

        /// The stream is ready to play.
        case didBecomeReady

        /// The player stops the attempts to load the stream.
        case fail(with: String?)
    }
}
