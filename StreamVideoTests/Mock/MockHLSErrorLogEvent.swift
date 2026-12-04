//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Foundation
import ObjectiveC

/// An error log event that reports the domain and code it is given.
///
/// AVFoundation offers no initializer for it, so ``make`` allocates the
/// instance through the Objective-C runtime.
final class MockHLSErrorLogEvent: AVPlayerItemErrorLogEvent, @unchecked Sendable {
    nonisolated(unsafe) var domain = ""
    nonisolated(unsafe) var code = 0

    override nonisolated var errorDomain: String { domain }

    override nonisolated var errorStatusCode: Int { code }

    static func make(domain: String, code: Int) -> MockHLSErrorLogEvent {
        let event = unsafeDowncast(
            class_createInstance(MockHLSErrorLogEvent.self, 0)! as AnyObject,
            to: MockHLSErrorLogEvent.self
        )
        event.domain = domain
        event.code = code
        return event
    }
}
