//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation

extension WebRTCCoordinator.StateMachine.Stage {

    /// Creates and returns a connecting stage for the WebRTC coordinator state
    /// machine.
    /// - Parameters:
    ///   - context: The context for the connecting stage.
    ///   - ring: A Boolean indicating whether to ring the other participants.
    ///   - enableHLSPlayback: Whether the first join opts in to HLS playback.
    /// - Returns: A `ConnectingStage` instance representing the connecting
    ///   state of the WebRTC coordinator.
    /// - Important: Rejoining transitions ignore ringing side effects.
    ///   They rebuild only recovery-safe join options from context.
    static func connecting(
        _ context: Context,
        create: Bool,
        options: CreateCallOptions?,
        ring: Bool,
        notify: Bool,
        enableHLSPlayback: Bool = false
    ) -> WebRTCCoordinator.StateMachine.Stage {
        ConnectingStage(
            context,
            create: create,
            options: options,
            ring: ring,
            notify: notify,
            enableHLSPlayback: enableHLSPlayback
        )
    }
}

extension WebRTCCoordinator.StateMachine.Stage {

    /// Represents the connecting stage in the WebRTC coordinator state machine.
    final class ConnectingStage:
        WebRTCCoordinator.StateMachine.Stage,
        @unchecked Sendable {
        let create: Bool
        let options: CreateCallOptions?
        /// Indicates whether to ring the other participants.
        let ring: Bool
        let notify: Bool
        /// Whether the first join opts in to HLS playback. A rejoin never
        /// does.
        let enableHLSPlayback: Bool

        private let disposableBag = DisposableBag()

        /// Initializes a new instance of `ConnectingStage`.
        /// - Parameters:
        ///   - context: The context for the connecting stage.
        ///   - ring: A Boolean indicating whether to ring other participants.
        init(
            _ context: Context,
            create: Bool,
            options: CreateCallOptions?,
            ring: Bool,
            notify: Bool,
            enableHLSPlayback: Bool = false
        ) {
            self.create = create
            self.options = options
            self.ring = ring
            self.notify = notify
            self.enableHLSPlayback = enableHLSPlayback
            super.init(id: .connecting, context: context)
        }

        /// Performs the transition from a previous stage to this connecting
        /// stage.
        /// - Parameter previousStage: The stage from which the transition is
        ///   occurring.
        /// - Returns: This `ConnectingStage` instance if the transition is
        ///   valid, otherwise `nil`.
        /// - Important: Rejoining transitions ignore ringing side effects.
        ///   They rebuild only recovery-safe join options from context.
        /// - Note: Valid transition from: `.idle`,  `.rejoining`
        override func transition(
            from previousStage: WebRTCCoordinator.StateMachine.Stage
        ) -> Self? {
            switch previousStage.id {
            case .idle:
                /// The join hint is captured only after the explicit
                /// `.idle -> .connecting` transition is accepted. Failed
                /// transition attempts must not mutate the active context.
                context.coordinatorConnectId = UUID().uuidString.lowercased()
                context.highScaleLivestreamPublisherHint =
                    options?.highScaleLivestreamPublisherHint
                execute(
                    create: create,
                    ring: ring,
                    notify: notify,
                    options: options,
                    updateSession: false,
                    declaresPlaybackCapabilities: enableHLSPlayback,
                    onErrorDisconnect: false
                )
                return self
            case .rejoining:
                if ring || notify {
                    log.assert(ring == false, "Ring cannot be true when rejoining.")
                    log.assert(notify == false, "Notify cannot be true when rejoining.")
                }
                context.coordinatorConnectId = UUID().uuidString.lowercased()
                execute(
                    create: false,
                    ring: false,
                    notify: false,
                    options: options,
                    updateSession: true,
                    declaresPlaybackCapabilities: false,
                    onErrorDisconnect: true
                )
                return self
            default:
                return nil
            }
        }

        override func willTransitionAway() {
            super.willTransitionAway()
            disposableBag.removeAll()
        }

        /// Executes the call connecting process.
        /// - Parameters:
        ///   - create: A Boolean indicating whether to create a new session.
        ///   - ring: A Boolean indicating whether to ring other participants.
        ///   - notify: A Boolean indicating whether to notify other participants.
        ///   - options: A `CreateCallOptions` instance to provide additional informations when
        ///   creating a call.
        ///   - updateSession: A Boolean indicating whether to update the
        ///     existing session.
        ///   - declaresPlaybackCapabilities: A Boolean indicating whether the
        ///     join request declares HLS playback support. Only a first join
        ///     that opted in does, so a rejoin never switches the playback
        ///     mode.
        ///   - onErrorDisconnect: If `true`, failures move to the disconnected
        ///     stage instead of error stage.
        private func execute(
            create: Bool,
            ring: Bool,
            notify: Bool,
            options: CreateCallOptions?,
            updateSession: Bool,
            declaresPlaybackCapabilities: Bool,
            onErrorDisconnect: Bool
        ) {
            Task(disposableBag: disposableBag) { [weak self] in
                guard let self else { return }
                do {
                    guard
                        let coordinator = context.coordinator
                    else {
                        throw ClientError("WebRTCCoordinator instance not available in stage id:\(id).")
                    }

                    await coordinator.clientEventReporter.reportJoinInitiated(
                        details: .init(coordinatorConnectId: context.coordinatorConnectId)
                    )

                    try Task.checkCancellation()

                    // A leave clears the session id.
                    let needsSession = await coordinator.stateAdapter.sessionID.isEmpty
                    if updateSession || needsSession {
                        /// By refreshing the session, we are asking the stateAdapter to update
                        /// the sessionId to a new one.
                        await coordinator.stateAdapter.refreshSession()
                    }

                    try Task.checkCancellation()

                    /// The authenticator will fetch a ``JoinCallResponse`` and use it to
                    /// create an ``SFUAdapter`` instance that we can later use in our
                    /// flow. The initial response is preserved so ``Call.join()`` can be
                    /// completed only once the handshake reaches the connected state.
                    ///
                    /// The `CoordinatorJoin` client event pair brackets the
                    /// coordinator `JoinCall` REST request.
                    let coordinatorJoinDetails = ClientEventStageDetails(
                        coordinatorConnectId: context.coordinatorConnectId,
                        joinReason: updateSession ? .fullRejoin : .firstAttempt,
                        // A rejoin is a recovery, not a reaction to the ring.
                        source: updateSession ? nil : context.ringJoinSource
                    )
                    let coordinatorJoinAttempt = await coordinator
                        .clientEventReporter
                        .beginStage(
                            .coordinatorJoin,
                            peerConnection: nil,
                            details: coordinatorJoinDetails
                        )
                    let grantedSFUAdapter: SFUAdapter?
                    let response: JoinCallResponse
                    do {
                        (grantedSFUAdapter, response) = try await context
                            .authenticator
                            .authenticate(
                                coordinator: coordinator,
                                currentSFU: nil,
                                migratingFromList: nil,
                                create: create,
                                ring: ring,
                                notify: notify,
                                options: options,
                                declaresPlaybackCapabilities: declaresPlaybackCapabilities
                            )
                        try Task.checkCancellation()
                    } catch {
                        await coordinator
                            .clientEventReporter
                            .completeStage(
                                coordinatorJoinAttempt,
                                retryCount: context.clientEventRetryCount,
                                details: coordinatorJoinDetails,
                                failure: .init(error)
                            )
                        throw error
                    }
                    await coordinator
                        .clientEventReporter
                        .completeStage(
                            coordinatorJoinAttempt,
                            outcome: .success,
                            retryCount: context.clientEventRetryCount,
                            details: coordinatorJoinDetails.merging(
                                .init(
                                    callSessionId: response.call.session?.id
                                        ?? response.call.currentSessionId
                                )
                            ),
                            failure: nil
                        )

                    try Task.checkCancellation()

                    context.initialJoinCallResponse = response

                    /// The backend granted HLS instead of an SFU. There is
                    /// nothing to connect to, so the flow ends in the HLS
                    /// playback stage.
                    guard let sfuAdapter = grantedSFUAdapter else {
                        try await configureHLSAudioSession(on: coordinator)
                        try Task.checkCancellation()
                        coordinator.stateAdapter.videoCaptureSessionProvider
                            .stopCaptureSession()
                        transitionOrError(.hlsPlayback(context))
                        return
                    }

                    // Start observing SFU full events before the WS handshake
                    // progresses so early server-side rejections are not lost.
                    context.sfuFullObserver = .init(sfuAdapter)

                    try Task.checkCancellation()

                    /// We provide the ``SFUAdapter`` to the authenticator which will ensure
                    /// that we will continue only when the WS `connectionState` on the
                    /// ``SFUAdapter`` has changed to `.authenticating`.
                    let coordinatorWSDetails = ClientEventStageDetails(
                        sfuId: response.credentials.server.edgeName,
                        callSessionId: response.call.session?.id,
                        coordinatorConnectId: context.coordinatorConnectId
                    )
                    let coordinatorWSAttempt = await coordinator
                        .clientEventReporter
                        .beginStage(
                            .coordinatorWS,
                            peerConnection: nil,
                            details: coordinatorWSDetails
                        )
                    do {
                        try Task.checkCancellation()
                        try await context.authenticator.waitForAuthentication(on: sfuAdapter)
                    } catch {
                        await coordinator
                            .clientEventReporter
                            .completeStage(
                                coordinatorWSAttempt,
                                retryCount: context.clientEventRetryCount,
                                details: coordinatorWSDetails,
                                failure: .init(error)
                            )
                        throw error
                    }
                    await coordinator
                        .clientEventReporter
                        .completeStage(
                            coordinatorWSAttempt,
                            outcome: .success,
                            retryCount: context.clientEventRetryCount,
                            details: coordinatorWSDetails,
                            failure: nil
                        )

                    try Task.checkCancellation()

                    /// With the ``SFUAdapter`` having a `connectionState` to
                    /// `.authenticating`, we store the instance on the ``WebRTCStateAdapter``.
                    await coordinator.stateAdapter.set(sfuAdapter: sfuAdapter)
                    /// From the ``JoinCallResponse`` we got from the authenticator, we extract
                    /// the name of the SFU we are currently connected, so we can use it later on
                    /// during `migration`.
                    context.currentSFU = response.credentials.server.edgeName

                    try Task.checkCancellation()

                    /// We are going to transition to the next stage ``.connected``. If that transition
                    /// fail for any reason, we will transition to ``.disconnected`` to allow for
                    /// reconnection.
                    transitionOrDisconnect(.connected(context))
                } catch {
                    if onErrorDisconnect {
                        /// In case of an error, we transition to ``.disconnected`` with the error
                        /// stored in the context, in order to allow for reconnection.
                        transitionDisconnectOrError(error)
                    } else {
                        transitionErrorOrLog(error)
                    }
                }
            }
        }

        /// Activates playback audio before the stage reports the join.
        /// The stage transition cannot await, so the setup stays here.
        /// A failure is logged and does not fail the join.
        private func configureHLSAudioSession(
            on coordinator: WebRTCCoordinator
        ) async throws {
            do {
                try await coordinator
                    .stateAdapter
                    .hlsAudioSession
                    .activate()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                log.error(error, subsystems: .audioSession)
            }
        }
    }
}
