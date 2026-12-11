//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import CallKit
import Foundation
import StreamCore

/// Reports calls to CallKit.
///
/// The adapter reads the provider and the holding configuration through the
/// closures it receives, on every call. A report that finds no provider does
/// nothing. An incoming report builds its update before it reads the provider,
/// because the service builds the provider lazily.
final class CallKitSystemAdapter: CallBackendSystemAdapting, Sendable {

    private let provider: @Sendable () -> CXProvider?
    private let supportsHolding: @Sendable () -> Bool

    /// Creates an adapter.
    ///
    /// - Parameters:
    ///   - provider: Returns the current provider, or `nil` when there is
    ///     none.
    ///   - supportsHolding: Returns whether the service supports holding.
    init(
        provider: @escaping @Sendable () -> CXProvider?,
        supportsHolding: @escaping @Sendable () -> Bool
    ) {
        self.provider = provider
        self.supportsHolding = supportsHolding
    }

    func reportIncomingCall(
        uuid: UUID,
        callerName: String,
        callerId: String,
        hasVideo: Bool,
        completion: @Sendable @escaping (Error?) -> Void
    ) {
        let update = makeUpdate(
            callerName: callerName,
            callerId: callerId,
            hasVideo: hasVideo
        )
        provider()?.reportNewIncomingCall(
            with: uuid,
            update: update,
            completion: completion
        )
    }

    func reportAnsweredElsewhere(callUUID: UUID) {
        provider()?.reportCall(
            with: callUUID,
            endedAt: nil,
            reason: .answeredElsewhere
        )
    }

    func reportDeclinedElsewhere(callUUID: UUID) {
        provider()?.reportCall(
            with: callUUID,
            endedAt: nil,
            reason: .declinedElsewhere
        )
    }

    func reportFailed(callUUID: @autoclosure () -> UUID) {
        provider()?.reportCall(
            with: callUUID(),
            endedAt: nil,
            reason: .failed
        )
    }

    private func makeUpdate(
        callerName: String,
        callerId: String,
        hasVideo: Bool
    ) -> CXCallUpdate {
        let update = CXCallUpdate()
        update.localizedCallerName = callerName
        update.remoteHandle = CXHandle(type: .generic, value: callerId)
        update.hasVideo = hasVideo
        update.supportsDTMF = false

        if supportsHolding() {
            log.warning(
                "CallKit hold isn't supported.",
                subsystems: .callKit
            )
        } else {
            update.supportsGrouping = false
            update.supportsHolding = false
            update.supportsUngrouping = false
        }
        return update
    }
}
