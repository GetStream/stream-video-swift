//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Foundation

extension HLSPlayer.Namespace {

    /// What the `AVPlayer` reports about its time control.
    final class TimeControl: Equatable, Sendable {

        /// Whether the player plays, waits, or is paused.
        let status: AVPlayer.TimeControlStatus

        /// Why the player waits to play.
        let reason: AVPlayer.WaitingReason?

        /// Whether the player has an item to play.
        let hasItem: Bool

        init(
            status: AVPlayer.TimeControlStatus,
            reason: AVPlayer.WaitingReason?,
            hasItem: Bool
        ) {
            self.status = status
            self.reason = reason
            self.hasItem = hasItem
        }

        static func == (lhs: TimeControl, rhs: TimeControl) -> Bool {
            lhs.status == rhs.status
                && lhs.reason == rhs.reason
                && lhs.hasItem == rhs.hasItem
        }
    }
}
