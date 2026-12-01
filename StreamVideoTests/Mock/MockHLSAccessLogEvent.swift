//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Foundation
import ObjectiveC

/// An access log event that reports the bitrates and the watched time it is
/// given.
///
/// AVFoundation offers no initializer for it, so ``make`` allocates the
/// instance through the Objective-C runtime.
final class MockHLSAccessLogEvent: AVPlayerItemAccessLogEvent, @unchecked Sendable {
    nonisolated(unsafe) var bitrate: Double = 0
    nonisolated(unsafe) var averageBitrate: Double = -1
    nonisolated(unsafe) var watched: TimeInterval = 0
    nonisolated(unsafe) var dropped = 0

    override nonisolated var indicatedBitrate: Double { bitrate }

    override nonisolated var averageVideoBitrate: Double { averageBitrate }

    /// The other properties the collector reads. The real ones need state
    /// that the runtime allocation does not set up.
    override nonisolated var durationWatched: TimeInterval { watched }

    override nonisolated var numberOfDroppedVideoFrames: Int { dropped }

    static func make(
        bitrate: Double,
        averageVideoBitrate: Double = -1,
        watched: TimeInterval = 0,
        dropped: Int = 0
    ) -> MockHLSAccessLogEvent {
        let event = unsafeDowncast(
            class_createInstance(MockHLSAccessLogEvent.self, 0)! as AnyObject,
            to: MockHLSAccessLogEvent.self
        )
        event.bitrate = bitrate
        event.averageBitrate = averageVideoBitrate
        event.watched = watched
        event.dropped = dropped
        return event
    }
}
