//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Foundation

extension HLSPlayer {

    /// The timing of the attempts to load a stream.
    final class Configuration: Sendable {

        /// How long a stream can stay in the unknown state before the player
        /// loads it again.
        let loadTimeout: TimeInterval

        /// The first wait before a failed stream is loaded again. Each reload
        /// doubles it, up to ``maxReloadDelay``.
        let initialReloadDelay: TimeInterval

        /// The longest wait before a failed stream is loaded again.
        let maxReloadDelay: TimeInterval

        /// How long the fetch of the playlist of a load that hangs can take.
        let playlistTimeout: TimeInterval

        /// How many times the player loads the same stream again before it
        /// fails. The count restarts when the stream is ready to play.
        let maxReloads: Int

        /// Creates the item for a stream that loads again.
        let makeItem: @Sendable (URL) -> AVPlayerItem

        init(
            loadTimeout: TimeInterval = 6,
            initialReloadDelay: TimeInterval = 1,
            maxReloadDelay: TimeInterval = 8,
            playlistTimeout: TimeInterval = 5,
            maxReloads: Int = 10,
            makeItem: @escaping @Sendable (URL) -> AVPlayerItem = { AVPlayerItem(url: $0) }
        ) {
            self.loadTimeout = loadTimeout
            self.initialReloadDelay = initialReloadDelay
            self.maxReloadDelay = maxReloadDelay
            self.playlistTimeout = playlistTimeout
            self.maxReloads = maxReloads
            self.makeItem = makeItem
        }
    }
}
