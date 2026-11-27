//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Foundation
@testable import StreamVideo

/// Records the commands sent to a player instead of loading a stream.
final class MockHLSPlayer: HLSPlayer, @unchecked Sendable {
    private(set) nonisolated(unsafe) var playCount = 0
    private(set) nonisolated(unsafe) var pauseCount = 0
    private(set) nonisolated(unsafe) var replacedItems: [AVPlayerItem?] = []
    /// The URLs of the items the player was given, in order. The asset of an
    /// item belongs to the main actor.
    @MainActor var reloadedURLs: [URL] {
        replacedItems.compactMap { ($0?.asset as? AVURLAsset)?.url }
    }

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

    /// How often `currentItem` was read.
    private(set) nonisolated(unsafe) var currentItemReadCount = 0

    override nonisolated var currentItem: AVPlayerItem? {
        currentItemReadCount += 1
        return stubbedItem ?? super.currentItem
    }

    override nonisolated func play() { playCount += 1 }

    override nonisolated func pause() { pauseCount += 1 }

    override nonisolated func replaceCurrentItem(with item: AVPlayerItem?) {
        replacedItems.append(item)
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
