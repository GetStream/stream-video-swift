//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import CallKit
import Combine
import Foundation
import StreamCore

/// Answers incoming CallKit calls and handles the answer timeout.
///
/// The answer action stays pending while the call is accepted and joined. The
/// join stage fulfils it through the ``JoinSource/ActionCompletion`` hook, and
/// every failure path fails it. The action is completed exactly once.
///
/// The flow holds the service for the join options, which come from
/// ``CallKitService/callSettings`` and ``CallKitService/callJoinInterceptor``.
///
/// `@unchecked Sendable` has limits. The compiler can't check them:
/// - `service` is a weak reference that no code reassigns after `init`.
/// - The flow writes ``CallKitCallRegistry/activeCallUUID``, which is
///   unsynchronized on purpose.
/// - The flow cancels the ringing timer through ``RingingTimerFlow``, which
///   has no lock.
/// - Only the main actor touches the completion guard of an answer attempt.
final class AnswerFlow: @unchecked Sendable {

    /// Completes one answer action once. Each answer attempt owns one guard.
    @MainActor
    private final class CompletionGuard {
        private var hasCompleted = false

        /// Runs `completion` unless an earlier call already did.
        ///
        /// - Returns: `true` when `completion` ran.
        @discardableResult
        func completeOnce(_ completion: () -> Void) -> Bool {
            guard !hasCompleted else {
                return false
            }
            hasCompleted = true
            completion()
            return true
        }
    }

    /// One answer attempt.
    private struct Attempt {
        var action: CXAnswerCallAction
        var registration: CallKitCallRegistry.Registration
        var completionGuard: CompletionGuard
    }

    private weak var service: CallKitService?
    private let registry: CallKitCallRegistry
    private let adapter: CallBackendSystemAdapting
    private let eventPipelineSubject: CurrentValueSubject<CallKitService.Event, Never>
    private let disposableBag: DisposableBag
    private let timerFlow: RingingTimerFlow

    init(
        service: CallKitService,
        registry: CallKitCallRegistry,
        adapter: CallBackendSystemAdapting,
        eventPipelineSubject: CurrentValueSubject<CallKitService.Event, Never>,
        disposableBag: DisposableBag,
        timerFlow: RingingTimerFlow
    ) {
        self.service = service
        self.registry = registry
        self.adapter = adapter
        self.eventPipelineSubject = eventPipelineSubject
        self.disposableBag = disposableBag
        self.timerFlow = timerFlow
    }

    /// Handles the user answering an incoming CallKit call.
    ///
    /// See ``CallKitService/provider(_:perform:)-3wmyj`` for the lifecycle of
    /// the answer action.
    func perform(_ action: CXAnswerCallAction) {
        guard
            action.callUUID != registry.activeCallUUID,
            let registration = registry.registration(for: action.callUUID)
        else {
            return action.fail()
        }

        timerFlow.cancel()
        registry.activeCallUUID = action.callUUID
        registry.markAnswered(registration)
        registration.call.didPerform(.performAnswerCall)

        Task(disposableBag: disposableBag) { @MainActor [weak self, weak service] in
            let completionGuard = CompletionGuard()
            guard let self, let service else {
                return
            }
            await answer(
                .init(
                    action: action,
                    registration: registration,
                    completionGuard: completionGuard
                ),
                service: service
            )
        }
    }

    /// Handles the system giving up on a pending action.
    ///
    /// For the pending answer action of a tracked call the flow aborts the
    /// in-flight join by leaving with reason `callkit.join.timeout`, removes
    /// the registration and resets the CallKit bridge to idle. Timeouts of
    /// other actions are only logged.
    func timedOut(performing action: CXAction) {
        guard
            let answerAction = action as? CXAnswerCallAction,
            let registration = registry.registration(for: answerAction.callUUID)
        else {
            log.warning(
                "CallKit timed out performing action:\(action).",
                subsystems: .callKit
            )
            return
        }

        log.warning(
            """
            CallKit timed out performing the answer action while joining
            callId:\(registration.call.callId)
            callType:\(registration.call.callType)
            callerId:\(registry.createdBy(of: registration)?.id)
            """,
            subsystems: .callKit
        )

        registration.call.leave(
            initiator: .callkit,
            reason: Call.LeaveReason.callkitJoinTimeout.rawValue
        )
        registry.remove(answerAction.callUUID)
        eventPipelineSubject.send(.idle)
    }

    // MARK: - Private helpers

    /// Accepts and joins the call. A failure ends the attempt.
    @MainActor
    private func answer(_ attempt: Attempt, service: CallKitService) async {
        let call = attempt.registration.call
        log
            .debug(
                "Answering VoIP incoming call with callId:\(call.callId) callType:\(call.callType) callerId:\(registry.createdBy(of: attempt.registration)?.id)."
            )

        var isJoining = false
        do {
            guard try await accept(attempt) else {
                return
            }
            isJoining = true
            try await join(attempt, service: service)
        } catch {
            didFail(attempt, error: error, isJoining: isJoining)
        }
    }

    /// Accepts the call.
    ///
    /// The `.accept` event goes out before the async work starts, so the UI
    /// can keep the call in a transitional state while the app wakes up. The
    /// end action removes the registration and leaves the call, so a call
    /// that ended while the accept ran is not joined.
    ///
    /// - Returns: `false` when the registration is gone and the action failed.
    @MainActor
    private func accept(_ attempt: Attempt) async throws -> Bool {
        eventPipelineSubject.send(.accept)
        try await attempt.registration.call.accept()

        guard registry.registration(for: attempt.action.callUUID) != nil else {
            attempt.completionGuard.completeOnce { attempt.action.fail() }
            return false
        }
        return true
    }

    /// Joins the call.
    ///
    /// The `.joining` event publishes the concrete call as soon as the join
    /// starts, so the UI can present the joining screen even when CallKit
    /// launched the app in the background.
    ///
    /// The join stage invokes the hook in the join source once the call has
    /// joined, after any join interceptor. The hook fulfils the answer action,
    /// so CallKit hands the audio session to the app and the system UI starts
    /// counting only once the user is connected. Until then the action stays
    /// pending and the system UI shows the call as connecting.
    ///
    /// The `.joined` event lets the regular call state take over and the
    /// temporary CallKit bridge stand down.
    @MainActor
    private func join(
        _ attempt: Attempt,
        service: CallKitService
    ) async throws {
        let call = attempt.registration.call
        let action = attempt.action
        let completionGuard = attempt.completionGuard

        eventPipelineSubject.send(.joining(call))
        call.state.joinSource = .callKit(.init {
            completionGuard.completeOnce { action.fulfill() }
        })

        try await call.join(
            callSettings: service.callSettings,
            policy: .peerConnectionReadinessAware,
            joinInterceptor: service.callJoinInterceptor
        )
        eventPipelineSubject.send(.joined)
    }

    /// Fails the attempt.
    ///
    /// On the common path the join failed before the join source hook
    /// fulfilled the action, so failing the action tears down the system UI.
    /// When the hook already fulfilled the action, the system call is live,
    /// and reporting the failure is the only thing that tears it down.
    ///
    /// Interceptor vetoes and join timeouts already leave the call with their
    /// own reasons inside the join flow. A second leave would race the first
    /// and could drop the original reason, so the flow leaves only for
    /// failures the join flow didn't handle. Accept errors, including
    /// timeouts, always leave.
    ///
    /// The `.idle` event resets the bridge, because the CallKit-driven join
    /// aborted before the call became active.
    @MainActor
    private func didFail(
        _ attempt: Attempt,
        error: Error,
        isJoining: Bool
    ) {
        let action = attempt.action
        let didFailAction = attempt.completionGuard.completeOnce { action.fail() }
        if !didFailAction {
            adapter.reportFailed(callUUID: action.callUUID)
        }

        let isHandledByJoin = error is CallJoinInterceptionError
            || error is TimeOutError
        if !isJoining || !isHandledByJoin {
            attempt.registration.call.leave(
                initiator: .callkit,
                reason: Call.LeaveReason.callkitAnswerFailed.rawValue
            )
        }
        registry.remove(action.callUUID)
        log.error(error, subsystems: .callKit)
        eventPipelineSubject.send(.idle)
    }
}
