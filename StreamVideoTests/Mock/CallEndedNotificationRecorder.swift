//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
import Foundation
import StreamCore
@testable import StreamVideo

/// Records the calls that posted `CallNotification.callEnded`.
///
/// Leaving a call reads the injected client and then posts the notification
/// from async work. A test that leaves a call waits for the notification of
/// that exact call before it removes the client. Create the recorder before
/// the action that leaves the call.
final class CallEndedNotificationRecorder: @unchecked Sendable {

    private let queue = UnfairQueue()
    private var endedCalls: [ObjectIdentifier] = []
    private var cancellable: AnyCancellable?

    init() {
        cancellable = NotificationCenter
            .default
            .publisher(for: Notification.Name(CallNotification.callEnded))
            .sink { [weak self] notification in
                guard let self, let call = notification.object as? Call else { return }
                queue.sync { self.endedCalls.append(ObjectIdentifier(call)) }
            }
    }

    func hasEnded(_ call: Call) -> Bool {
        queue.sync { endedCalls.contains(ObjectIdentifier(call)) }
    }
}
