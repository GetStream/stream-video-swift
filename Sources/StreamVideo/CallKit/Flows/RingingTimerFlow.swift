//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
import Foundation
import StreamCore

/// Owns the one ringing timer of a ``CallKitService``.
///
/// Starting a timer replaces the previous one, whatever call it was for. When
/// the timer fires, the flow ends the call through the service's
/// ``CallKitService/callEnded(_:ringingTimedOut:leaveReason:)`` hook.
///
/// The flow has no lock. ``start(for:)`` and ``cancel()`` can race when
/// callers use them from different threads, as they did in the service.
/// `service` is a weak reference that no code reassigns after `init`.
final class RingingTimerFlow {

    private weak var service: CallKitService?
    private var cancellable: AnyCancellable?

    init(service: CallKitService) {
        self.service = service
    }

    /// Starts the timer using the auto-cancel timeout of the call.
    ///
    /// The timer sink retains `callState` until the timer fires or is
    /// cancelled.
    func start(for callState: GetCallResponse) {
        let timeout = TimeInterval(callState.call.settings.ring.autoCancelTimeoutMs / 1000)
        cancellable = DefaultTimer
            .publish(every: timeout)
            .sink { [weak self] _ in
                log.debug(
                    "Detected ringing timeout, hanging up...",
                    subsystems: .callKit
                )
                self?.service?.callEnded(callState.call.cid, ringingTimedOut: true)
                self?.cancellable = nil
            }
    }

    /// Stops the timer, if one is running.
    func cancel() {
        cancellable?.cancel()
        cancellable = nil
    }
}
