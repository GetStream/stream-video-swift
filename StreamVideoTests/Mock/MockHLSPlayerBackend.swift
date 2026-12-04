//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Combine
import Foundation
@testable import StreamVideo

/// A double of the `AVPlayer` that drives ``HLSPlayer``. It records what the
/// player does, and it lets a test change what the player reads.
final class MockHLSPlayerBackend: NSObject, HLSPlayerBackend, @unchecked Sendable {

    private(set) nonisolated(unsafe) var playCount = 0
    private(set) nonisolated(unsafe) var pauseCount = 0
    private(set) nonisolated(unsafe) var seekTimes: [CMTime] = []
    private(set) nonisolated(unsafe) var replacedItems: [AVPlayerItem?] = []

    /// The URLs of the items the player was given, in order. The asset of an
    /// item belongs to the main actor.
    @MainActor var reloadedURLs: [URL] {
        replacedItems.compactMap { ($0?.asset as? AVURLAsset)?.url }
    }

    /// What `currentTime()` reports.
    nonisolated(unsafe) var stubbedCurrentTime: CMTime = .zero

    /// The item of the player. A change notifies the observers.
    @objc dynamic nonisolated(unsafe) var currentItem: AVPlayerItem?

    /// What `rate` reports. A change notifies the observers.
    @objc dynamic nonisolated(unsafe) var rate: Float = 0

    /// What the time control status reports. A change notifies the observers.
    @objc dynamic nonisolated(unsafe) var timeControlStatus: AVPlayer.TimeControlStatus = .paused

    /// What the player reports as the reason to wait.
    nonisolated(unsafe) var reasonForWaitingToPlay: AVPlayer.WaitingReason?

    /// Whether a seek waits for ``finishOldestSeek()`` to complete.
    nonisolated(unsafe) var holdsSeeks = false
    private nonisolated(unsafe) var heldSeeks: [@Sendable () -> Void] = []

    /// Called when the player replaces its item.
    nonisolated(unsafe) var onReplaceCurrentItem: (@Sendable (AVPlayerItem?) -> Void)?

    /// Emits what the app does with the rate.
    let userPauses = PassthroughSubject<Bool, Never>()

    @MainActor
    var itemStatusPublisher: AnyPublisher<AVPlayerItem.Status?, Never> {
        publisher(for: \.currentItem?.status).eraseToAnyPublisher()
    }

    @MainActor
    var timeControlStatusPublisher: AnyPublisher<AVPlayer.TimeControlStatus, Never> {
        publisher(for: \.timeControlStatus).eraseToAnyPublisher()
    }

    @MainActor
    var userPausePublisher: AnyPublisher<Bool, Never> {
        userPauses.eraseToAnyPublisher()
    }

    nonisolated func currentTime() -> CMTime { stubbedCurrentTime }

    nonisolated func play() {
        playCount += 1
        rate = 1
    }

    nonisolated func pause() {
        pauseCount += 1
        rate = 0
    }

    nonisolated func seek(to time: CMTime, completion: @escaping @Sendable () -> Void) {
        seekTimes.append(time)
        if holdsSeeks {
            heldSeeks.append(completion)
        } else {
            completion()
        }
    }

    /// Completes the oldest held seek.
    nonisolated func finishOldestSeek() {
        guard !heldSeeks.isEmpty else { return }
        heldSeeks.removeFirst()()
    }

    nonisolated func replaceCurrentItem(with item: AVPlayerItem?) {
        replacedItems.append(item)
        currentItem = item
        onReplaceCurrentItem?(item)
    }

    /// Changes `timeControlStatus` the way the system does.
    nonisolated func simulate(
        _ status: AVPlayer.TimeControlStatus,
        reason: AVPlayer.WaitingReason? = nil
    ) {
        reasonForWaitingToPlay = reason
        timeControlStatus = status
    }
}
