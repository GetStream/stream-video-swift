//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import CallKit
import Foundation
@testable import StreamVideo

/// Records every call in order, including the transactions a test service
/// forwards to ``request(_:)``. Read the records from ``invocations``; call ``finish()``
/// first to drain a finite list.
final class MockCallBackendSystemAdapter: CallBackendSystemAdapting, @unchecked Sendable {

    enum Invocation {
        case reportIncomingCall(uuid: UUID, callerName: String, callerId: String, hasVideo: Bool)
        case reportAnsweredElsewhere(callUUID: UUID)
        case reportDeclinedElsewhere(callUUID: UUID)
        case reportFailed(callUUID: UUID)
        case requestEnd(callUUID: UUID)
        case requestSetMuted(isMuted: Bool, callUUID: UUID)
    }

    let invocations: AsyncStream<Invocation>
    private let invocationContinuation: AsyncStream<Invocation>.Continuation

    /// The error passed to the completion of `reportIncomingCall`.
    var reportIncomingCallError: Error?
    var requestEndError: Error?
    var requestSetMutedError: Error?

    /// Runs inside `requestEnd` before it returns or throws.
    var onRequestEnd: (@Sendable () async -> Void)?

    /// Runs inside `requestSetMuted` before it returns or throws.
    var onRequestSetMuted: (@Sendable (Bool) async -> Void)?

    init() {
        (invocations, invocationContinuation) = AsyncStream<Invocation>.makeStream()
    }

    /// Ends ``invocations`` after the records that are already buffered.
    func finish() {
        invocationContinuation.finish()
    }

    func reportIncomingCall(
        uuid: UUID,
        callerName: String,
        callerId: String,
        hasVideo: Bool,
        completion: @Sendable @escaping (Error?) -> Void
    ) {
        invocationContinuation.yield(
            .reportIncomingCall(
                uuid: uuid,
                callerName: callerName,
                callerId: callerId,
                hasVideo: hasVideo
            )
        )
        completion(reportIncomingCallError)
    }

    func reportAnsweredElsewhere(callUUID: UUID) {
        invocationContinuation.yield(.reportAnsweredElsewhere(callUUID: callUUID))
    }

    func reportDeclinedElsewhere(callUUID: UUID) {
        invocationContinuation.yield(.reportDeclinedElsewhere(callUUID: callUUID))
    }

    func reportFailed(callUUID: @autoclosure () -> UUID) {
        invocationContinuation.yield(.reportFailed(callUUID: callUUID()))
    }

    /// Records a transaction that a service forwards from its
    /// `requestTransaction` hook.
    func request(_ action: CXAction) async throws {
        switch action {
        case let action as CXEndCallAction:
            invocationContinuation.yield(.requestEnd(callUUID: action.callUUID))
            await onRequestEnd?()
            if let requestEndError { throw requestEndError }
        case let action as CXSetMutedCallAction:
            invocationContinuation.yield(
                .requestSetMuted(isMuted: action.isMuted, callUUID: action.callUUID)
            )
            await onRequestSetMuted?(action.isMuted)
            if let requestSetMutedError { throw requestSetMutedError }
        default:
            break
        }
    }
}
