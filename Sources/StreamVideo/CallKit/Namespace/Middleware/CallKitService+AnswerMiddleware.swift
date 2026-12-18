//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import CallKit
import Foundation

extension CallKitService.Namespace {

    /// Answers a call: it accepts and joins the call, and completes the
    /// answer action once.
    final class AnswerMiddleware: Middleware<CallKitService.Namespace>, @unchecked Sendable {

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
            case let .performAnswerCall(action):
                performAnswerCall(action)
            default:
                break
            }
        }

        // MARK: - Private Helpers

        private func performAnswerCall(_ action: CXAnswerCallAction) {
            guard
                let service,
                action.callUUID != service.active,
                let callToJoinEntry = service.callEntry(for: action.callUUID)
            else {
                return action.fail()
            }

            service.active = action.callUUID

            // Guards the answer action so it is completed exactly once across
            // the success path (the joinSource hook fulfilling it once the
            // call has joined) and the failure paths (accept/join errors
            // failing it). Returns `true` when the provided completion was
            // executed and `false` when the action had already been completed
            // by another path.
            let hasCompletedAction = Atomic(wrappedValue: false)
            @discardableResult @Sendable func completeActionOnce(
                _ completion: @escaping () -> Void
            ) -> Bool {
                var shouldComplete = false
                hasCompletedAction.mutate { hasCompleted in
                    shouldComplete = !hasCompleted
                    return true
                }
                guard shouldComplete else {
                    return false
                }
                completion()
                return true
            }

            Task(disposableBag: service.disposableBag) { @MainActor [weak service] in
                guard let service else {
                    return
                }
                // The incoming call flow checks the answer and arms the
                // ringing timer on the main actor, so mark the answer here.
                service.ringingTimerCancellable?.cancel()
                service.ringingTimerCancellable = nil
                callToJoinEntry.hasBeenAnswered = true
                callToJoinEntry.call.didPerform(.performAnswerCall)
                log
                    .debug(
                        "Answering VoIP incoming call with callId:\(callToJoinEntry.call.callId) callType:\(callToJoinEntry.call.callType) callerId:\(callToJoinEntry.createdBy?.id)."
                    )

                var isJoining = false
                do {
                    // Mark the CallKit accept before the async join work
                    // starts so the UI can keep the call in a transitional
                    // state while the app is waking up.
                    service.eventPipelineSubject.send(.accept)
                    try await callToJoinEntry.call.accept()

                    // The end action removes the entry and leaves the call.
                    // Do not join a call that ended while accept was running.
                    guard service.callEntry(for: action.callUUID) != nil else {
                        completeActionOnce { action.fail() }
                        return
                    }

                    // Publish the concrete call as soon as the join flow
                    // starts so CallViewModel can present the joining screen
                    // even when the app was launched from CallKit in the
                    // background.
                    service.eventPipelineSubject.send(.joining(callToJoinEntry.call))
                    // Pass a CallKit completion hook through the join flow.
                    // The Call state machine's joining stage invokes it once
                    // the call has joined successfully (after any join
                    // interceptor).
                    callToJoinEntry.call.state.joinSource = .callKit(.init {
                        // Fulfil the answer action so CallKit hands audio
                        // session activation to the app and the system UI
                        // starts counting the call duration only once the
                        // user is connected.
                        completeActionOnce { action.fulfill() }
                    })

                    // The answer action stays pending while the join is
                    // running: the joinSource hook above fulfils it on
                    // success, while the catch below fails it when the join
                    // aborts. Until then the system UI keeps showing the
                    // call as connecting.
                    isJoining = true
                    try await callToJoinEntry.call.join(
                        callSettings: service.callSettings,
                        policy: .peerConnectionReadinessAware,
                        joinInterceptor: service.callJoinInterceptor
                    )
                    // Once the call is joined, the regular call state can take
                    // over and the temporary CallKit bridge can stand down.
                    service.eventPipelineSubject.send(.joined)
                } catch {
                    // On the common path the join fails before the joinSource
                    // hook fulfilled the action, so failing the action is
                    // enough to tear down the system UI and reporting the
                    // call ended would be redundant.
                    let didFail = completeActionOnce { action.fail() }
                    if !didFail {
                        // The action was already fulfilled: the joining stage
                        // invoked the hook before `Call.join`'s delivery
                        // timeout threw, so the system call is live.
                        // Reporting the failure is the only thing that tears
                        // the CallKit UI down in that race.
                        service.callProvider.reportCall(
                            with: action.callUUID,
                            endedAt: nil,
                            reason: .failed
                        )
                    }
                    // Interceptor vetoes and join timeouts already leave the
                    // call (with their specific reasons) inside the join flow.
                    // Issuing another leave here would race that one and could
                    // drop the original leave reason, so only leave for
                    // failures the join flow has not already handled. Accept
                    // errors, including timeouts, always leave.
                    if !isJoining || !(error is CallJoinInterceptionError || error is TimeOutError) {
                        callToJoinEntry.call.leave(
                            initiator: .callkit,
                            reason: Call.LeaveReason.callkitAnswerFailed.rawValue
                        )
                    }
                    service.set(nil, for: action.callUUID)
                    log.error(error, subsystems: .callKit)
                    // Reset the bridge if the CallKit-driven join flow aborts
                    // before the call becomes active.
                    service.eventPipelineSubject.send(.idle)
                }
            }
        }
    }
}
