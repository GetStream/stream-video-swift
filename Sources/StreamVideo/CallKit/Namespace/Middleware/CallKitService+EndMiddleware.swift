//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import CallKit
import Foundation

extension CallKitService.Namespace {

    /// Ends ringing and active calls: it requests the end action, performs
    /// it, and ends calls that were answered or declined elsewhere.
    final class EndMiddleware: Middleware<CallKitService.Namespace>, @unchecked Sendable {

        @Injected(\.callCache) private var callCache

        private weak var service: CallKitService?

        init(service: CallKitService) {
            self.service = service
            super.init()
        }

        override func apply(
            state: State,
            action: Action,
            file: StaticString,
            function: StaticString,
            line: UInt
        ) {
            switch action {
            case let .callEnded(cId, ringingTimedOut, leaveReason):
                endCall(cId, ringingTimedOut: ringingTimedOut, leaveReason: leaveReason)
            case let .performEndCall(action):
                performEndCall(action)
            case .didTriggerParticipantAutoLeave:
                endActiveCall()
            case let .callAccepted(response):
                callAccepted(response)
            case let .callRejected(response):
                callRejected(response)
            default:
                break
            }
        }

        // MARK: - Private Helpers

        private func endCall(
            _ cId: String,
            ringingTimedOut: Bool,
            leaveReason: String?
        ) {
            guard
                let service,
                let callEndedEntry = service.callEntry(for: cId)
            else {
                return
            }

            // The store runs one action at a time, so competing end requests
            // cannot overwrite the original end cause.
            let wasAlreadyMarkedEnded = callEndedEntry.leaveReason != nil
                || callEndedEntry.isEndedElsewhere
                || callEndedEntry.ringingTimedOut

            if !wasAlreadyMarkedEnded {
                if ringingTimedOut {
                    callEndedEntry.ringingTimedOut = true
                } else {
                    callEndedEntry.isEndedElsewhere = true
                }

                if let leaveReason {
                    callEndedEntry.leaveReason = leaveReason
                }
                switch leaveReason {
                case StreamRejectionReasonProvider.HandledCallReason.callEventReceived.rawValue:
                    callEndedEntry.leaveInitiator = .remoteEvent
                case StreamRejectionReasonProvider.HandledCallReason.autoLeave.rawValue:
                    callEndedEntry.leaveInitiator = .app
                default:
                    break
                }
            }

            log.debug(
                """
                CallEnded
                callId:\(callEndedEntry.call.callId)
                callType:\(callEndedEntry.call.callType)
                callerId:\(callEndedEntry.createdBy?.id)
                ringingTimedOut:\(callEndedEntry.ringingTimedOut)
                isEndedElsewhere:\(callEndedEntry.isEndedElsewhere)
                leaveReason:\(callEndedEntry.leaveReason ?? "nil")
                """,
                subsystems: .callKit
            )
            guard !wasAlreadyMarkedEnded else {
                return
            }

            // Only the first transition to ended should enqueue a CallKit end
            // action. Later callers reuse the stored end state and exit above.
            Task(disposableBag: service.disposableBag) { [weak service] in
                do {
                    // End the call.
                    try await service?.requestTransaction(
                        CXEndCallAction(
                            call: callEndedEntry.callUUID
                        )
                    )
                } catch {
                    log.error(error, subsystems: .callKit)
                }
            }
        }

        private func performEndCall(_ action: CXEndCallAction) {
            guard let service else {
                action.fail()
                return
            }
            guard let stackEntry = service.callEntry(for: action.callUUID) else {
                action.fail()
                return
            }
            // Answer marks `hasBeenAnswered` later on the main actor.
            // Keep the previous active-UUID check for an end that arrives
            // in that window. End & Accept can move `active` first, so an
            // answered call still leaves when its UUID is no longer active.
            let currentCallWasEnded = stackEntry.hasBeenAnswered
                || action.callUUID == service.active
            // Resolve before fulfill. CallKit drops `pendingTransactions`
            // after the action completes, and the store handles this action
            // after the delegate returns.
            if currentCallWasEnded, stackEntry.leaveReason == nil {
                let leaveReason = service.endCallLeaveReason(
                    for: action,
                    in: service.callProvider
                )
                if leaveReason != "CXEndCallAction" {
                    stackEntry.leaveReason = leaveReason
                }
            }
            let actionCallUUID = action.callUUID

            Task(disposableBag: service.disposableBag) { [weak service] in
                guard let service else {
                    return
                }
                log.debug(
                    """
                    Ending VoIP call with
                    callId:\(stackEntry.call.callId)
                    callType:\(stackEntry.call.callType)
                    callerId:\(stackEntry.createdBy?.id)
                    """,
                    subsystems: .callKit
                )
                if currentCallWasEnded {
                    // Clear any transitional UI state when the current CallKit
                    // call is ended before or during the join flow.
                    service.eventPipelineSubject.send(.reject)
                    stackEntry.call.didPerform(.performEndCall)
                    stackEntry.call.leave(
                        initiator: stackEntry.leaveInitiator,
                        reason: stackEntry.leaveReason ?? "CXEndCallAction"
                    )
                } else {
                    do {
                        let rejectionReason = if let leaveReason = stackEntry.leaveReason {
                            leaveReason
                        } else {
                            await service.streamVideo?
                                .rejectionReasonProvider
                                .reason(
                                    for: stackEntry.call.cId,
                                    ringTimeout: stackEntry.ringingTimedOut
                                )
                        }
                        log.debug(
                            """
                            Rejecting with reason: \(rejectionReason ?? "nil")
                            call:\(stackEntry.call.callId)
                            callType: \(stackEntry.call.callType)
                            """,
                            subsystems: .callKit
                        )
                        // Keep CallViewModel in sync when an incoming CallKit
                        // call is rejected before it becomes the active call.
                        service.eventPipelineSubject.send(.reject)
                        stackEntry.call.didPerform(.performRejectCall)
                        try await stackEntry.call.reject(reason: rejectionReason)
                    } catch {
                        log.error(error, subsystems: .callKit)
                    }
                }
                service.set(nil, for: actionCallUUID)
            }

            // Always return to idle once CallKit has finished processing the
            // action so future system actions start from a clean state.
            service.eventPipelineSubject.send(.idle)
            action.fulfill()
        }

        private func callAccepted(_ response: CallAcceptedEvent) {
            // The same user accepted the call on another device.
            guard
                let service,
                let newCallEntry = service.callEntry(for: response.callCid),
                // Ensure that the new call isn't the currently active one.
                newCallEntry.callUUID != service.active,
                response.user.id == service.streamVideo?.user.id
            else {
                return
            }
            log.debug(
                """
                Call accepted
                callId:\(newCallEntry.call.callId)
                callType:\(newCallEntry.call.callType)
                callerId:\(newCallEntry.createdBy?.id)
                ringingTimedOut:\(newCallEntry.ringingTimedOut)
                isEndedElsewhere:\(newCallEntry.isEndedElsewhere)
                """,
                subsystems: .callKit
            )

            service.callProvider.reportCall(
                with: newCallEntry.callUUID,
                endedAt: nil,
                reason: .answeredElsewhere
            )
            service.ringingTimerCancellable?.cancel()
            service.ringingTimerCancellable = nil
            service.set(nil, for: newCallEntry.callUUID)
            callCache.remove(for: newCallEntry.call.cId)
        }

        private func callRejected(_ response: CallRejectedEvent) {
            guard
                let service,
                let newCallEntry = service.callEntry(for: response.callCid),
                // Ensure that the new call isn't the currently active one.
                newCallEntry.callUUID != service.active
            else {
                return
            }

            let isCurrentUserRejection = response.user.id == service.streamVideo?.user.id
            let isCallCreatorRejection = response.user.id == newCallEntry.createdBy?.id

            guard
                (isCurrentUserRejection || isCallCreatorRejection)
            else {
                return
            }
            log.debug(
                """
                Call rejected
                callId:\(newCallEntry.call.callId)
                callType:\(newCallEntry.call.callType)
                callerId:\(newCallEntry.createdBy?.id)
                ringingTimedOut:\(newCallEntry.ringingTimedOut)
                isEndedElsewhere:\(newCallEntry.isEndedElsewhere)
                isCurrentUserRejection:\(isCurrentUserRejection)
                isCallCreatorRejection:\(isCallCreatorRejection)
                """,
                subsystems: .callKit
            )

            service.callProvider.reportCall(
                with: newCallEntry.callUUID,
                endedAt: nil,
                reason: .declinedElsewhere
            )
            service.ringingTimerCancellable?.cancel()
            service.ringingTimerCancellable = nil
            service.set(nil, for: newCallEntry.callUUID)
            callCache.remove(for: newCallEntry.call.cId)
        }

        private func endActiveCall() {
            guard
                let service,
                let active = service.active,
                let activeCallEntry = service.callEntry(for: active)
            else {
                return
            }

            service.callEnded(
                activeCallEntry.call.cId,
                ringingTimedOut: false,
                leaveReason: StreamRejectionReasonProvider
                    .HandledCallReason
                    .autoLeave
                    .rawValue
            )
        }
    }
}
