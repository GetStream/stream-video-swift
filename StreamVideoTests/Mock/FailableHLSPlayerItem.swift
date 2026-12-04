//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Foundation

/// An item that reports the status, the error, and the error log it is given.
/// It tells its observers, like the system does.
final class FailableHLSPlayerItem: AVPlayerItem, @unchecked Sendable {
    private nonisolated(unsafe) var stubbedStatus: AVPlayerItem.Status = .unknown
    private nonisolated(unsafe) var stubbedError: Error?
    /// The events of the error log. An empty list has no log.
    nonisolated(unsafe) var errorLogEvents: [AVPlayerItemErrorLogEvent] = []

    override nonisolated var status: AVPlayerItem.Status { stubbedStatus }

    override nonisolated var error: Error? { stubbedError }

    override nonisolated func errorLog() -> AVPlayerItemErrorLog? {
        errorLogEvents.isEmpty ? nil : MockHLSErrorLog.make(events: errorLogEvents)
    }

    nonisolated func simulate(status: AVPlayerItem.Status) {
        willChangeValue(forKey: "status")
        stubbedStatus = status
        didChangeValue(forKey: "status")
    }

    nonisolated func fail(with error: Error) {
        willChangeValue(forKey: "error")
        willChangeValue(forKey: "status")
        stubbedError = error
        stubbedStatus = .failed
        didChangeValue(forKey: "status")
        didChangeValue(forKey: "error")
    }

    /// Logs an error and posts the notification of a new log entry.
    nonisolated func log(domain: String, code: Int) {
        errorLogEvents.append(MockHLSErrorLogEvent.make(domain: domain, code: code))
        NotificationCenter.default.post(name: .AVPlayerItemNewErrorLogEntry, object: self)
    }
}
