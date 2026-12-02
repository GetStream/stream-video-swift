//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Foundation

extension HLSPlayer {

    /// The timing of the attempts to load a stream.
    struct Configuration {

        /// How long a stream can stay in the unknown state before the player
        /// loads it again.
        var loadTimeout: TimeInterval = 6

        /// The first wait before a failed stream is loaded again. Each reload
        /// doubles it, up to ``maxReloadDelay``.
        var initialReloadDelay: TimeInterval = 1

        /// The longest wait before a failed stream is loaded again.
        var maxReloadDelay: TimeInterval = 8

        /// How many times the player loads the same stream again before it
        /// fails. The count restarts when the stream is ready to play.
        var maxReloads = 10

        /// Creates the item for a stream that loads again.
        var makeItem: @Sendable (URL) -> AVPlayerItem = { AVPlayerItem(url: $0) }
    }
}
