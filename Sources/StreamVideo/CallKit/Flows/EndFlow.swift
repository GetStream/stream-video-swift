//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import CallKit
import Combine
import Foundation
import StreamCore

/// Ends calls: requests the end, performs the end action, retires calls that
/// ended on another device and resets the calls when the provider resets.
///
/// The flow doesn't hold the service. It reads the client through a closure.
/// The ``CallKitTransactionRequester`` requests transactions and keeps the
/// service alive while the end action runs.
///
/// `@unchecked Sendable` has limits. The compiler can't check them:
/// - The flow reads ``CallKitCallRegistry/activeCallUUID``, which is
///   unsynchronized on purpose.
/// - The flow cancels the ringing timer through ``RingingTimerFlow``, which
///   has no lock.
final class EndFlow: @unchecked Sendable {

    @Injected(\.callCache) private var callCache

    private let registry: CallKitCallRegistry
    private let adapter: CallBackendSystemAdapting
    private let requester: CallKitTransactionRequester
    private let eventPipelineSubject: CurrentValueSubject<CallKitService.Event, Never>
    private let streamVideo: @Sendable () -> StreamVideo?
    private let disposableBag: DisposableBag
    private let timerFlow: RingingTimerFlow

    /// Creates the flow.
    ///
    /// - Parameter streamVideo: Returns the current client, read on every use.
    init(
        registry: CallKitCallRegistry,
        adapter: CallBackendSystemAdapting,
        requester: CallKitTransactionRequester,
        eventPipelineSubject: CurrentValueSubject<CallKitService.Event, Never>,
        streamVideo: @escaping @Sendable () -> StreamVideo?,
        disposableBag: DisposableBag,
        timerFlow: RingingTimerFlow
    ) {
        self.registry = registry
        self.adapter = adapter
        self.requester = requester
        self.eventPipelineSubject = eventPipelineSubject
        self.streamVideo = streamVideo
        self.disposableBag = disposableBag
        self.timerFlow = timerFlow
    }

    /// Marks the call of the cid as ended and requests the end from the
    /// system.
    ///
    /// Only the first call for a registration requests the end. Later calls
    /// find the stored cause and return. The registry marks the entry while it
    /// holds its lock, so competing requests can't overwrite the first cause.
    func callEnded(
        _ cId: String,
        ringingTimedOut: Bool,
        leaveReason: String? = nil
    ) {
        let result = registry.markEnded(
            cid: cId,
            ringingTimedOut: ringingTimedOut,
            leaveReason: leaveReason
        )

        guard let result else {
            return
        }

        let (callEndedEntry, shouldRequestTransaction) = result
        logCallEnded(callEndedEntry)

        guard shouldRequestTransaction else {
            return
        }
        requestEnd(of: callEndedEntry)
    }

    /// Performs the system's end action.
    ///
    /// The active call leaves. A ringing call is rejected with the stored
    /// cause or, when there is none, with the reason of the rejection reason
    /// provider. The `.idle` event goes out and the action is fulfilled right
    /// away, so future system actions start from a clean state. The `.reject`
    /// event keeps the call view model in sync.
    func perform(_ action: CXEndCallAction) {
        timerFlow.cancel()
        let currentCallWasEnded = action.callUUID == registry.activeCallUUID

        guard let registration = registry.registration(for: action.callUUID) else {
            action.fail()
            return
        }
        let actionCallUUID = action.callUUID

        Task(disposableBag: disposableBag) { [weak self, requester] in
            guard let self else {
                return
            }
            await requester.whileServiceIsAlive {
                await self.end(
                    registration,
                    callUUID: actionCallUUID,
                    currentCallWasEnded: currentCallWasEnded
                )
            }
        }

        eventPipelineSubject.send(.idle)
        action.fulfill()
    }

    /// Handles acceptance by the same user on another device.
    func acceptedElsewhere(_ response: CallAcceptedEvent) {
        guard
            let registration = registry.registration(forCid: response.callCid),
            registration.callUUID != registry.activeCallUUID,
            response.user.id == streamVideo()?.user.id
        else {
            return
        }
        logCallAccepted(registration)

        adapter.reportAnsweredElsewhere(callUUID: registration.callUUID)
        retire(registration)
    }

    /// Handles a rejection from the same user or the call creator elsewhere.
    func rejectedElsewhere(_ response: CallRejectedEvent) {
        guard
            let registration = registry.registration(forCid: response.callCid),
            registration.callUUID != registry.activeCallUUID
        else {
            return
        }

        let isCurrentUserRejection = response.user.id == streamVideo()?.user.id
        let isCallCreatorRejection = response.user.id
            == registry.createdBy(of: registration)?.id

        guard isCurrentUserRejection || isCallCreatorRejection else {
            return
        }
        logCallRejected(
            registration,
            isCurrentUserRejection: isCurrentUserRejection,
            isCallCreatorRejection: isCallCreatorRejection
        )

        adapter.reportDeclinedElsewhere(callUUID: registration.callUUID)
        retire(registration)
    }

    /// Leaves every registered call after the provider reset.
    ///
    /// The registry lock is held while the calls are visited. A hook that
    /// calls back into the registry from here deadlocks.
    func reset() {
        log.debug("CXProvider didReset.", subsystems: .callKit)
        registry.forEachWhileLocked { registration in
            registration.call.didPerform(.didReset)
            registration.call.leave(
                initiator: .callkit,
                reason: Call.LeaveReason.callkitProviderReset.rawValue
            )
        }
    }

    // MARK: - Private helpers

    /// Asks the system to end the call. A failure is only logged.
    private func requestEnd(of registration: CallKitCallRegistry.Registration) {
        Task(disposableBag: disposableBag) { [requester] in
            do {
                try await requester.request(
                    CXEndCallAction(call: registration.callUUID)
                )
            } catch {
                log.error(error, subsystems: .callKit)
            }
        }
    }

    /// Ends the call of the end action and removes its registration.
    private func end(
        _ registration: CallKitCallRegistry.Registration,
        callUUID: UUID,
        currentCallWasEnded: Bool
    ) async {
        log.debug(
            """
            Ending VoIP call with
            callId:\(registration.call.callId)
            callType:\(registration.call.callType)
            callerId:\(registry.createdBy(of: registration)?.id)
            """,
            subsystems: .callKit
        )
        if currentCallWasEnded {
            leaveCurrentCall(registration)
        } else {
            await reject(registration)
        }
        registry.remove(callUUID)
    }

    private func leaveCurrentCall(
        _ registration: CallKitCallRegistry.Registration
    ) {
        eventPipelineSubject.send(.reject)
        registration.call.didPerform(.performEndCall)
        registration.call.leave(
            initiator: registry.leaveInitiator(of: registration),
            reason: registry.leaveReason(of: registration) ?? "CXEndCallAction"
        )
    }

    private func reject(
        _ registration: CallKitCallRegistry.Registration
    ) async {
        do {
            let reason = await rejectionReason(for: registration)
            log.debug(
                """
                Rejecting with reason: \(reason ?? "nil")
                call:\(registration.call.callId)
                callType: \(registration.call.callType)
                """,
                subsystems: .callKit
            )
            eventPipelineSubject.send(.reject)
            registration.call.didPerform(.performRejectCall)
            try await registration.call.reject(reason: reason)
        } catch {
            log.error(error, subsystems: .callKit)
        }
    }

    /// The stored cause, or the reason of the rejection reason provider.
    private func rejectionReason(
        for registration: CallKitCallRegistry.Registration
    ) async -> String? {
        if let leaveReason = registry.leaveReason(of: registration) {
            return leaveReason
        }
        return await streamVideo()?
            .rejectionReasonProvider
            .reason(
                for: registration.call.cId,
                ringTimeout: registry.ringingTimedOut(of: registration)
            )
    }

    /// Stops the timer and forgets the call that ended on another device.
    private func retire(_ registration: CallKitCallRegistry.Registration) {
        timerFlow.cancel()
        registry.remove(registration.callUUID)
        callCache.remove(for: registration.call.cId)
    }

    private func logCallEnded(
        _ registration: CallKitCallRegistry.Registration
    ) {
        log.debug(
            """
            CallEnded
            callId:\(registration.call.callId)
            callType:\(registration.call.callType)
            callerId:\(registry.createdBy(of: registration)?.id)
            ringingTimedOut:\(registry.ringingTimedOut(of: registration))
            isEndedElsewhere:\(registry.isEndedElsewhere(of: registration))
            leaveReason:\(registry.leaveReason(of: registration) ?? "nil")
            """,
            subsystems: .callKit
        )
    }

    private func logCallAccepted(
        _ registration: CallKitCallRegistry.Registration
    ) {
        log.debug(
            """
            Call accepted
            callId:\(registration.call.callId)
            callType:\(registration.call.callType)
            callerId:\(registry.createdBy(of: registration)?.id)
            ringingTimedOut:\(registry.ringingTimedOut(of: registration))
            isEndedElsewhere:\(registry.isEndedElsewhere(of: registration))
            """,
            subsystems: .callKit
        )
    }

    private func logCallRejected(
        _ registration: CallKitCallRegistry.Registration,
        isCurrentUserRejection: Bool,
        isCallCreatorRejection: Bool
    ) {
        log.debug(
            """
            Call rejected
            callId:\(registration.call.callId)
            callType:\(registration.call.callType)
            callerId:\(registry.createdBy(of: registration)?.id)
            ringingTimedOut:\(registry.ringingTimedOut(of: registration))
            isEndedElsewhere:\(registry.isEndedElsewhere(of: registration))
            isCurrentUserRejection:\(isCurrentUserRejection)
            isCallCreatorRejection:\(isCallCreatorRejection)
            """,
            subsystems: .callKit
        )
    }
}
