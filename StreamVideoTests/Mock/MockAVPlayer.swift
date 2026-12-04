//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Foundation

/// An `AVPlayer` that reports the rate, item, and time control status that
/// a test gives it.
final class MockAVPlayer: AVPlayer, @unchecked Sendable {

    /// What `rate` reports. A player without an item stays at 0.
    nonisolated(unsafe) var stubbedRate: Float = 0

    /// What `timeControlStatus` reports. Change it with ``simulate``.
    private nonisolated(unsafe) var stubbedStatus: AVPlayer.TimeControlStatus = .paused
    private nonisolated(unsafe) var stubbedReason: AVPlayer.WaitingReason?

    /// The item `currentItem` reports, until the player clears its item.
    nonisolated(unsafe) var stubbedItem: AVPlayerItem?

    override nonisolated var rate: Float {
        get { stubbedRate }
        set {
            // Notifies KVO observers, which a stubbed property would skip.
            willChangeValue(forKey: "rate")
            stubbedRate = newValue
            didChangeValue(forKey: "rate")
        }
    }

    override nonisolated var timeControlStatus: AVPlayer.TimeControlStatus { stubbedStatus }

    override nonisolated var reasonForWaitingToPlay: AVPlayer.WaitingReason? {
        stubbedReason
    }

    override nonisolated var currentItem: AVPlayerItem? {
        stubbedItem ?? super.currentItem
    }

    override nonisolated func play() {}

    override nonisolated func pause() {}

    override nonisolated func replaceCurrentItem(with item: AVPlayerItem?) {
        // Notifies KVO observers, which a stubbed property would skip.
        willChangeValue(forKey: "currentItem")
        stubbedItem = item
        didChangeValue(forKey: "currentItem")
    }

    /// Changes `timeControlStatus` the way the system does, so observers fire.
    nonisolated func simulate(
        _ status: AVPlayer.TimeControlStatus,
        reason: AVPlayer.WaitingReason? = nil
    ) {
        willChangeValue(forKey: "timeControlStatus")
        stubbedStatus = status
        stubbedReason = reason
        didChangeValue(forKey: "timeControlStatus")
    }
}
