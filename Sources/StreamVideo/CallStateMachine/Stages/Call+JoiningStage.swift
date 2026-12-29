//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation

extension Call.StateMachine.Stage {

    /// Creates a joining stage for a call with the given input.
    ///
    /// - Parameters:
    ///   - call: The call to be joined
    ///   - input: The input containing join parameters
    /// - Returns: A new `JoiningStage` instance
    static func joining(
        _ call: Call,
        input: Context.Input
    ) -> Call.StateMachine.Stage {
        JoiningStage(
            .init(
                call: call,
                input: input
            )
        )
    }
}

extension Call.StateMachine.Stage {

    /// Represents the joining stage in the call state machine.
    final class JoiningStage: Call.StateMachine.Stage, @unchecked Sendable {
        @Injected(\.streamVideo) private var streamVideo
        @Injected(\.callCache) private var callCache

        private let disposableBag = DisposableBag()
        private var iterations = 0

        /// Creates a new joining stage with the provided context.
        ///
        /// - Parameter context: The call context containing necessary state
        init(
            _ context: Context
        ) {
            super.init(id: .joining, context: context)
        }

        /// Handles state transitions to the joining stage.
        ///
        /// Valid transitions:
        /// - From: IdleStage, AcceptedStage, JoiningStage
        /// - To: JoinedStage, ErrorStage
        ///
        /// - Parameter previousStage: The stage transitioning from
        /// - Returns: Self if transition is valid, nil otherwise
        override func transition(
            from previousStage: Call.StateMachine.Stage
        ) -> Self? {
            switch previousStage.id {
            case .idle, .accepted, .joining:
                execute()
                return self
            default:
                return nil
            }
        }

        /// Cancels in-flight join work when the state machine leaves `.joining`.
        override func willTransitionAway() {
            disposableBag.removeAll()
        }

        // MARK: - Private Helpers

        /// Executes the call joining process asynchronously.
        private func execute() {
            Task(disposableBag: disposableBag) { [weak self] in
                guard let self else { return }

                try? Task.checkCancellation()

                guard
                    let call = context.call,
                    case var .join(input) = context.input
                else {
                    transitionErrorOrLog(ClientError("Invalid input to join call."))
                    return
                }

                if input.currentNumberOfRetries == 0 {
                    input.callingStateBeforeJoin = await call.state.callingState
                }

                log.debug("Will attempt joining call id:\(call.callId) type:\(call.callType) with input: \(input).")

                do {
                    let response = try await executeJoin(call: call, input: input)
                    transitionOrError(.joined(context, response: response))
                } catch is CancellationError {
                    // A replacement stage already owns the call lifecycle.
                    return
                } catch let error as CallJoinInterceptionError {
                    // Interception failures are terminal for this join attempt,
                    // so they are surfaced to the original caller without
                    // entering the retry branch below.
                    // Record the failure in the tracing pipeline before the
                    // stage transitions into the error state.
                    await call.callController.trace(.init(error))
                    input.deliverySubject.send(completion: .failure(error))
                    call.leave(
                        initiator: .app,
                        reason: Call.LeaveReason.joinInterceptionFailed.rawValue
                    )
                    transitionErrorOrLog(error)
                } catch {
                    // `joinCall` can still throw TimeOutError after leave.
                    if Task.isCancelled {
                        return
                    }

                    input.currentNumberOfRetries += 1
                    let isUnrecoverable = (error as? APIError)?.unrecoverable == true

                    if !isUnrecoverable,
                       input.currentNumberOfRetries < input.retryPolicy.maxRetries {
                        let delay = UInt64(
                            (input.retryPolicy.delay(input.currentNumberOfRetries))
                                * 1_000_000_000
                        )
                        log.error(
                            "Joining call id:\(call.callId) type:\(call.callType) failed. Will retry after a delay.",
                            error: error
                        )
                        // `try? Task.sleep` swallowed CancellationError
                        // and re-entered `.joining` after leave (CI hang).
                        // Cancel must return.
                        do {
                            try await Task.sleep(nanoseconds: delay)
                            try Task.checkCancellation()
                        } catch is CancellationError {
                            return
                        }
                        transitionOrError(.joining(call, input: .join(input)))
                    } else {
                        try? await update(
                            callingState: input.callingStateBeforeJoin,
                            of: call
                        )
                        input.deliverySubject.send(completion: .failure(error))
                        // The call never joined, so there is nothing to leave.
                        // Evict it so the next lookup creates a fresh instance.
                        callCache.remove(for: call.cId)
                        transitionErrorOrLog(error)
                    }
                }
            }
        }

        /// Executes the join call operation with retry logic.
        /// The call result is returned both as a stage-local response and through the
        /// shared `join` completion channel.
        ///
        /// Before the stage publishes the join result, it gives the optional
        /// join interceptor a bounded window to perform app-specific readiness
        /// work.
        ///
        /// - Parameters:
        ///   - call: The call to join.
        ///   - input: The join parameters.
        /// - Returns: The join call response.
        private func executeJoin(
            call: Call,
            input: Context.JoinInput
        ) async throws -> JoinCallResponse {
            try await update(callingState: .joining, of: call)

            try await leavePreviousActiveCallIfNeeded(for: call)

            try Task.checkCancellation()

            let response = try await call.callController.joinCall(
                create: input.create,
                callSettings: input.callSettings,
                options: input.options,
                ring: input.ring,
                notify: input.notify,
                source: input.source,
                policy: input.policy,
                enableHLSPlayback: input.enableHLSPlayback,
                coordinatorJoinAttemptCount: input.currentNumberOfRetries
            )

            try Task.checkCancellation()

            let sessionID = await call.callController.sessionID()
            try await apply(response, sessionID: sessionID, to: call)
            call.update(recordingState: response.call.recording ? .recording : .noRecording)

            try Task.checkCancellation()

            let updated = await call.state.callSettings

            call.updateCallSettingsManagers(with: updated)

            try Task.checkCancellation()

            // Use the shared call configuration so production and test builds
            // can tune interception timing independently.
            try await interceptJoinIfNeeded(
                input.joinInterceptor,
                call: call,
                timeout: CallConfiguration.timeout.joinInterception
            )

            try await didJoin(call)

            try Task.checkCancellation()

            input.deliverySubject.send(response)

            call.callController.observeWebRTCStateUpdated()

            return response
        }

        /// Publishes the joined call.
        ///
        /// The cancellation check and the writes share one main-actor hop, so
        /// a join that a leave cancelled cannot report the call as joined.
        @MainActor
        private func didJoin(_ call: Call) throws {
            try Task.checkCancellation()
            streamVideo.state.activeCall = call
            call.update(callingState: .joined)

            // The call is now fully joined (including any interceptor
            // delay). If the join was initiated from CallKit, invoke the
            // completion hook so the pending `CXAnswerCallAction` is
            // fulfilled. This is the audio hand-off point: the WebRTC
            // layer configured the session earlier with
            // `shouldSetActive: false`, so once CallKit (now fulfilled)
            // activates the session and `didActivate` dispatches the
            // activation into the audio store, the deferred activation
            // wakes up and audio starts. Failure paths never reach this
            // point; they complete the action through `CallKitService`'s
            // join error handling.
            if case let .callKit(completion) = call.state.joinSource {
                completion.complete()
            }
        }

        /// Writes the calling state of a join that is still running.
        ///
        /// The cancellation check and the write share one main-actor hop, so a
        /// join that a leave cancelled cannot overwrite its state.
        @MainActor
        private func update(
            callingState: CallLifecycleState,
            of call: Call
        ) throws {
            try Task.checkCancellation()
            call.update(callingState: callingState)
        }

        /// Leaves the active call when it is a different call.
        ///
        /// The previous call starts to leave before this call joins.
        @MainActor
        private func leavePreviousActiveCallIfNeeded(for call: Call) throws {
            try Task.checkCancellation()
            if let active = streamVideo.state.activeCall, active.cId != call.cId {
                active.leave(
                    initiator: .unknown,
                    reason: Call.LeaveReason.activeCallReplaced.rawValue
                )
            }
        }

        /// Stores the session id and the join response on the call state.
        ///
        /// The cancellation check and the update share one main-actor hop. A
        /// leave in between could otherwise let a late response restore the
        /// state that the leave reset.
        @MainActor
        private func apply(
            _ response: JoinCallResponse,
            sessionID: String,
            to call: Call
        ) throws {
            try Task.checkCancellation()
            call.state.sessionId = sessionID
            call.state.update(from: response)
        }

        /// Runs the optional join interceptor without letting it block the join
        /// flow indefinitely.
        ///
        /// If the interceptor completes first, the join flow continues
        /// immediately. If the timeout completes first, the interceptor is
        /// cancelled and the join continues. If the interceptor throws before
        /// timing out, the error is wrapped and surfaced to the caller.
        ///
        /// - Parameters:
        ///   - interceptor: The interceptor provided by the integrator.
        ///   - call: The call that is about to become active.
        ///   - timeout: The maximum number of seconds the interceptor may delay
        ///     the join flow.
        /// - Throws: A `CallJoinInterceptionError` when the interceptor throws.
        private func interceptJoinIfNeeded(
            _ interceptor: CallJoinIntercepting?,
            call: Call,
            timeout: TimeInterval
        ) async throws {
            guard let interceptor else {
                return
            }

            let timeoutInNanoseconds = timeout > 0
                ? UInt64(timeout * 1_000_000_000)
                : 0

            let result = await withFirstTaskCompleted(
                {
                    try await interceptor.callReadyToJoin(call)
                },
                {
                    if timeoutInNanoseconds > 0 {
                        try await Task.sleep(nanoseconds: timeoutInNanoseconds)
                    }
                }
            )

            switch result {
            case .first(.success):
                return
            case let .first(.failure(error)):
                throw CallJoinInterceptionError(with: error)
            case .second:
                return
            case .cancelled:
                throw CancellationError()
            }
        }
    }
}
