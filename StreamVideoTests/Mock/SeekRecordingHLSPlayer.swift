//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Foundation
@testable import StreamVideo

/// Records the seeks, and keeps the real `play()` and `pause()` of
/// `HLSPlayer`. It reports the current time and the time control status it
/// is given.
final class SeekRecordingHLSPlayer: HLSPlayer, @unchecked Sendable {
    private(set) nonisolated(unsafe) var seekTimes: [CMTime] = []
    nonisolated(unsafe) var stubbedCurrentTime: CMTime = .zero
    private nonisolated(unsafe) var stubbedStatus: AVPlayer.TimeControlStatus = .paused

    override nonisolated func seek(to time: CMTime) { seekTimes.append(time) }

    override nonisolated func currentTime() -> CMTime { stubbedCurrentTime }

    override nonisolated var timeControlStatus: AVPlayer.TimeControlStatus { stubbedStatus }

    /// Changes `timeControlStatus` the way the system does, so observers fire.
    nonisolated func simulate(_ status: AVPlayer.TimeControlStatus) {
        willChangeValue(forKey: "timeControlStatus")
        stubbedStatus = status
        didChangeValue(forKey: "timeControlStatus")
    }
}
