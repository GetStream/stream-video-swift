//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Foundation

extension HLSPlayer.Namespace {

    /// What the `AVPlayer` reports about its time control.
    struct TimeControl: Equatable, Sendable {

        /// Whether the player plays, waits, or is paused.
        var status: AVPlayer.TimeControlStatus

        /// Why the player waits to play.
        var reason: AVPlayer.WaitingReason?

        /// Whether the player has an item to play.
        var hasItem: Bool
    }
}
