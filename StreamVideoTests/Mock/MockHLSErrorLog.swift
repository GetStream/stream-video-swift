//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Foundation
import ObjectiveC

/// An error log that returns the events it is given.
///
/// AVFoundation offers no initializer for it, so ``make(events:)`` allocates
/// the instance through the Objective-C runtime.
final class MockHLSErrorLog: AVPlayerItemErrorLog, @unchecked Sendable {
    nonisolated(unsafe) var stubbedEvents: [AVPlayerItemErrorLogEvent] = []

    override nonisolated var events: [AVPlayerItemErrorLogEvent] { stubbedEvents }

    static func make(events: [AVPlayerItemErrorLogEvent]) -> MockHLSErrorLog {
        let log = unsafeDowncast(
            class_createInstance(MockHLSErrorLog.self, 0)! as AnyObject,
            to: MockHLSErrorLog.self
        )
        log.stubbedEvents = events
        return log
    }
}
