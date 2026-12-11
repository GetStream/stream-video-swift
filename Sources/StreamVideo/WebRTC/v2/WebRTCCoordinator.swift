//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
import Foundation
import StreamWebRTC

/// A coordinator that manages WebRTC connections, state transitions, and media
/// operations. It interacts with a state machine to handle different WebRTC
/// stages and uses adapters to handle the media-related functionalities.
final class WebRTCCoordinator: @unchecked Sendable {

    /// A typealias for a closure that handles authentication for joining a call.
    /// - Parameters:
    ///   - create: Whether the call should be created on the backend side.
    ///   - ring: Whether the call is a ringing call.
    ///   - migratingFrom: If migrating, where are we migrating from.
    ///   - migratingFromList: Previously rejected SFU edge names. This lets the
    ///     backend avoid assigning an SFU that has already failed with
    ///     capacity-related errors during the same join flow.
    ///   - notify: Whether users should receive notification side effects.
    ///   - options: Additional call creation options.
    ///   - declaresPlaybackCapabilities: Whether the join request tells the
    ///     backend that the client can play HLS. Only a first join declares it.
    /// - Returns: A `JoinCallResponse` wrapped in an async throw.
    typealias AuthenticationHandler = (
        Bool,
        Bool,
        String?,
        [String]?,
        Bool,
        CreateCallOptions?,
        Bool
    ) async throws -> JoinCallResponse

    private static let recordingUserId = "recording-egress"
    private static let participantsThreshold = 10

    /// The state adapter manages the WebRTC state and media configuration.
    let stateAdapter: WebRTCStateAdapter

    /// Reports client-side join-lifecycle events so the backend can track and
    /// reconcile the user's progress through the join flow.
    let clientEventReporter: ClientEventReporting

    /// The handler used for authenticating the user during call joining.
    let callAuthentication: AuthenticationHandler

    /// The state machine that manages the different stages of the WebRTC
    /// lifecycle.
    ///
    /// The coordinator constructs this eagerly so its stage publisher can be
    /// passed to `WebRTCStateAdapter` during initialization.
    let stateMachine: StateMachine

    @Injected(\.applicationTerminationAdapter) private var applicationTerminationAdapter

    private let disposableBag = DisposableBag()
    /// Serializes the negotiation failure state below.
    private let negotiationQueue = UnfairQueue()
    private var consecutiveNegotiationFailures = 0
    private var negotiationFailuresLimit = 3
    /// A rejection that ended before `joined` and waits for that stage.
    private var hasPendingNegotiationRejection = false

    /// Initializes the `WebRTCCoordinator` with user details, video settings,
    /// and connection handlers.
    ///
    /// - Parameters:
    ///   - user: The current user participating in the call.
    ///   - apiKey: The API key to authenticate with the WebRTC service.
    ///   - callCid: The call identifier (cid).
    ///   - videoConfig: The video configuration for the call.
    ///   - callSettings: Initial media settings applied before the join flow
    ///     starts.
    ///   - clientEventReporter: Reports join-lifecycle client events.
    ///   - peerConnectionFactory: An optional preconfigured factory. When
    ///     omitted, the coordinator creates the standard production factory
    ///     from `videoConfig`.
    ///   - rtcPeerConnectionCoordinatorFactory: Factory for creating peer
    ///     connection coordinators.
    ///   - webRTCAuthenticator: The authenticator used during WebRTC flows.
    ///   - callAuthentication: A closure for handling call authentication.
    init(
        user: User,
        apiKey: String,
        callCid: String,
        videoConfig: VideoConfig,
        callSettings: CallSettings,
        clientEventReporter: ClientEventReporting,
        peerConnectionFactory: PeerConnectionFactory? = nil,
        rtcPeerConnectionCoordinatorFactory: RTCPeerConnectionCoordinatorProviding = StreamRTCPeerConnectionCoordinatorFactory(),
        webRTCAuthenticator: WebRTCAuthenticating = WebRTCAuthenticator(),
        callAuthentication: @escaping AuthenticationHandler
    ) {
        let stateMachine = StateMachine.init(.init(coordinator: nil))
        let peerConnectionFactory = peerConnectionFactory ?? .build(
            audioProcessingModule: videoConfig.audioProcessingModule
        )
        stateAdapter = .init(
            user: user,
            apiKey: apiKey,
            callCid: callCid,
            videoConfig: videoConfig,
            callSettings: callSettings,
            peerConnectionFactory: peerConnectionFactory,
            clientEventReporter: clientEventReporter,
            rtcPeerConnectionCoordinatorFactory: rtcPeerConnectionCoordinatorFactory,
            stagePublisher: stateMachine.publisher.map(\.id).eraseToAnyPublisher()
        )
        self.stateMachine = stateMachine
        self.clientEventReporter = clientEventReporter
        self.callAuthentication = callAuthentication

        // Initialize the state machine.
        stateMachine.transition(.idle(.init(coordinator: self)))
        stateMachine.currentStage.context.authenticator = webRTCAuthenticator
        observePublisherNegotiations()
        observeStageTransitionsForNegotiations()

        observeApplicationWillTerminate()

        #if OBSERVE_RECONNECTION_NOTIFICATIONS
        observeForceReconnectionRequests()
        #endif
    }

    // MARK: - Connection

    /// Connects to a call with the specified settings and whether to ring.
    ///
    /// - Parameters:
    ///   - callSettings: Optional initial `CallSettings` to apply on join.
    ///   - options: Optional settings to pass to the join/create request.
    ///   - ring: Whether a ring tone should be played.
    ///   - notify: Whether users should be notified about call join.
    ///   - source: Source that initiated the join.
    ///   - ringJoinSource: Acceptance source for the caller's outgoing ring.
    ///   - joinResponseHandler: A subject that receives the join completion
    ///     result once the flow finishes.
    ///   - enableHLSPlayback: Whether the first join opts in to HLS playback.
    ///   - coordinatorJoinAttemptCount: Zero-based retry index of the
    ///     coordinator join attempt.
    func connect(
        create: Bool = true,
        callSettings: CallSettings?,
        options: CreateCallOptions?,
        ring: Bool,
        notify: Bool,
        source: JoinSource,
        ringJoinSource: ClientEventJoinSource? = nil,
        joinResponseHandler: PassthroughSubject<JoinCallResponse, Error>,
        policy: WebRTCJoinPolicy = .default,
        enableHLSPlayback: Bool = false,
        coordinatorJoinAttemptCount: Int = 0
    ) async throws {
        // We update the initial CallSettings so that we have a reference
        // on what CallSettings the caller wants to have after the user joins
        // the call.
        await stateAdapter.set(initialCallSettings: callSettings)

        stateMachine.currentStage.context.joinSource = source
        stateMachine.currentStage.context.ringJoinSource = ringJoinSource
        stateMachine.currentStage.context.joinResponseHandler = joinResponseHandler
        stateMachine.currentStage.context.joinPolicy = policy
        stateMachine.currentStage.context.coordinatorJoinAttemptCount = coordinatorJoinAttemptCount

        stateMachine.transition(
            .connecting(
                stateMachine.currentStage.context,
                create: create,
                options: options,
                ring: ring,
                notify: notify,
                enableHLSPlayback: enableHLSPlayback
            )
        )
    }

    /// Cleans up the state adapter resources after a call ends.
    func cleanUp() async {
        await stateAdapter.cleanUp()
        resetNegotiationFailures()
    }

    /// Leaves the call and transitions the state machine to the `leaving` stage.
    func leave(reason: String?, initiator: Call.LeaveInitiator = .unknown) {
        stateMachine.transition(
            .leaving(
                stateMachine.currentStage.context,
                reason: reason,
                initiator: initiator
            )
        )
    }

    // MARK: - Media

    /// Changes the camera position between front and back.
    ///
    /// - Parameter position: The desired camera position.
    func changeCameraMode(
        position: CameraPosition
    ) async throws {
        await stateAdapter
            .enqueueCallSettings { $0.withUpdatedCameraPosition(position) }
    }

    /// Changes the audio state (enabled/disabled) for the call.
    ///
    /// - Parameter isEnabled: Whether the audio should be enabled.
    func changeAudioState(
        isEnabled: Bool,
        file: StaticString = #file,
        function: StaticString = #function,
        line: UInt = #line
    ) async {
        await stateAdapter
            .enqueueCallSettings(
                functionName: function,
                fileName: file,
                lineNumber: line
            ) {
                $0.withUpdatedAudioState(
                    isEnabled,
                    file: file,
                    function: function,
                    line: line
                )
            }
    }

    /// Changes the video state (enabled/disabled) for the call.
    ///
    /// - Parameter isEnabled: Whether the video should be enabled.
    func changeVideoState(isEnabled: Bool) async {
        await stateAdapter
            .enqueueCallSettings { $0.withUpdatedVideoState(isEnabled) }
    }

    /// Changes the audio output state (e.g., speaker or headphones).
    ///
    /// - Parameter isEnabled: Whether the output should be enabled.
    func changeSoundState(isEnabled: Bool) async {
        await stateAdapter
            .enqueueCallSettings { $0.withUpdatedAudioOutputState(isEnabled) }
    }

    /// Changes the speaker state (enabled/disabled) for the call.
    ///
    /// - Parameter isEnabled: Whether the speaker should be enabled.
    func changeSpeakerState(isEnabled: Bool) async {
        await stateAdapter
            .enqueueCallSettings { $0.withUpdatedSpeakerState(isEnabled) }
    }

    /// Applies an in-call audio bitrate/processing profile.
    ///
    /// The applicator is the source of truth. A throw means session, ADM,
    /// and stored profile were rolled back there.
    func setAudioBitrateProfile(_ profile: AudioBitrateProfile) async throws {
        try await stateAdapter.setAudioBitrateProfile(profile)
    }

    /// Updates the visibility of a participant's track.
    ///
    /// - Parameters:
    ///   - participant: The participant whose track's visibility is to be updated.
    ///   - isVisible: Boolean flag indicating if the track should be visible.
    func changeTrackVisibility(
        for participant: CallParticipant,
        isVisible: Bool
    ) async {
        await stateAdapter.enqueue { participants in
            guard
                let participant = participants[participant.id],
                participant.showTrack != isVisible
            else {
                return participants
            }
            var updatedParticipants = participants
            updatedParticipants[participant.id] = participant
                .withUpdated(showTrack: isVisible)
            return updatedParticipants
        }
    }

    /// Updates the track size for a participant.
    ///
    /// - Parameters:
    ///   - trackSize: The new size of the video track.
    ///   - participant: The participant whose track's size is being updated.
    func updateTrackSize(
        _ trackSize: CGSize,
        for participant: CallParticipant
    ) async {
        await stateAdapter.enqueue { participants in
            guard
                let participant = participants[participant.id],
                participant.trackSize != trackSize
            else {
                return participants
            }
            var updatedParticipants = participants
            updatedParticipants[participant.id] = participant
                .withUpdated(trackSize: trackSize)
            return updatedParticipants
        }
    }

    /// Sets a video filter for the call.
    ///
    /// - Parameter videoFilter: The filter to be applied on the video.
    func setVideoFilter(_ videoFilter: VideoFilter?) async {
        await stateAdapter.set(videoFilter: videoFilter)
    }

    /// Sets an audio filter for the call.
    ///
    /// The applicator stashes the filter while music or screenshare is
    /// suppressing live processing.
    /// - Parameter audioFilter: The filter to apply, or `nil` to clear it.
    func setAudioFilter(_ audioFilter: AudioFilter?) {
        stateAdapter.setAudioFilter(audioFilter)
    }

    /// Filter last requested by `Call.setAudioFilter`, including while
    /// music or screenshare stash live output.
    var requestedAudioFilter: AudioFilter? {
        stateAdapter.requestedAudioFilter
    }

    // MARK: - Screensharing

    /// Starts screensharing of the specified type.
    ///
    /// - Parameters:
    ///   - type: The type of screensharing.
    ///   - includeAudio: Whether to capture app audio during screensharing.
    ///     Only valid for `.inApp`; ignored otherwise.
    func startScreensharing(
        type: ScreensharingType,
        includeAudio: Bool
    ) async throws {
        try await stateAdapter.publisher?.beginScreenSharing(
            of: type,
            ownCapabilities: Array(stateAdapter.ownCapabilities),
            includeAudio: includeAudio
        )
    }

    /// Stops screensharing.
    func stopScreensharing() async throws {
        try await stateAdapter.publisher?.stopScreenSharing()
    }

    /// Changes the pin state of a participant.
    ///
    /// - Parameters:
    ///   - isEnabled: Boolean flag indicating if pinning is enabled.
    ///   - sessionId: The session ID of the participant to pin.
    func changePinState(
        isEnabled: Bool,
        sessionId: String
    ) async throws {
        await stateAdapter.enqueue { participants in
            guard
                let participant = participants[sessionId]
            else {
                return participants
            }
            var updatedParticipants = participants
            let pin = isEnabled ? PinInfo(isLocal: true, pinnedAt: Date()) : nil
            updatedParticipants[participant.id] = participant.withUpdated(pin: pin)
            return updatedParticipants
        }
    }

    /// Starts noise cancellation for a participant's session.
    ///
    /// - Parameter sessionID: The session ID to apply noise cancellation to.
    func startNoiseCancellation(
        _ sessionID: String
    ) async throws {
        try await stateAdapter
            .sfuAdapter?
            .toggleNoiseCancellation(true, for: sessionID)
    }

    /// Stops noise cancellation for a participant's session.
    ///
    /// - Parameter sessionID: The session ID to disable noise cancellation for.
    func stopNoiseCancellation(
        _ sessionID: String
    ) async throws {
        try await stateAdapter
            .sfuAdapter?
            .toggleNoiseCancellation(false, for: sessionID)
    }

    /// Focuses on a specific point in the video.
    ///
    /// - Parameter point: The point at which to focus.
    func focus(at point: CGPoint) async throws {
        try await stateAdapter.publisher?.focus(at: point)
    }

    /// Adds a photo output to the capture session.
    ///
    /// - Parameter capturePhotoOutput: The capture output for photo capturing.
    func addCapturePhotoOutput(
        _ capturePhotoOutput: AVCapturePhotoOutput
    ) async throws {
        try await stateAdapter
            .publisher?
            .addCapturePhotoOutput(capturePhotoOutput)
    }

    /// Removes a photo output from the capture session.
    ///
    /// - Parameter capturePhotoOutput: The capture output for photo capturing.
    func removeCapturePhotoOutput(
        _ capturePhotoOutput: AVCapturePhotoOutput
    ) async throws {
        try await stateAdapter
            .publisher?
            .removeCapturePhotoOutput(capturePhotoOutput)
    }

    /// Adds a video output to the capture session.
    ///
    /// - Parameter videoOutput: The capture output for video capturing.
    func addVideoOutput(
        _ videoOutput: AVCaptureVideoDataOutput
    ) async throws {
        try await stateAdapter
            .publisher?
            .addVideoOutput(videoOutput)
    }

    /// Removes a video output from the capture session.
    ///
    /// - Parameter videoOutput: The capture output for video capturing.
    func removeVideoOutput(
        _ videoOutput: AVCaptureVideoDataOutput
    ) async throws {
        try await stateAdapter
            .publisher?
            .removeVideoOutput(videoOutput)
    }

    /// Zooms the camera by a specified factor.
    ///
    /// - Parameter factor: The zoom factor to apply.
    func zoom(by factor: CGFloat) async throws {
        try await stateAdapter
            .publisher?
            .zoom(by: factor)
    }

    // MARK: - Incoming video policy

    /// Sets the incoming video quality settings. This function updates the state with the new policy. This
    /// change is then triggering an update in the policy observation (in JoinedStage).
    ///
    /// - Parameter value: The new `IncomingVideoQualitySettings` to be applied. It
    /// determines whether video streams are allowed, manually controlled, or disabled for
    /// specific session groups.
    func setIncomingVideoQualitySettings(
        _ value: IncomingVideoQualitySettings
    ) async {
        await stateAdapter.set(incomingVideoQualitySettings: value)
    }

    // MARK: - Disconnection timeout

    /// Sets the disconnection timeout for the current call.
    ///
    /// Updates the disconnection timeout in the state machine's context.
    /// The timeout defines how long a user can stay disconnected
    /// before being dropped from the call.
    ///
    /// - Parameter timeout: The time interval to set as the timeout.
    func setDisconnectionTimeout(_ timeout: TimeInterval) {
        stateMachine.currentStage.context.disconnectionTimeout = timeout
        log.debug("Disconnection timeout was set to \(timeout).")
    }

    /// How many consecutive publisher negotiations the SFU may reject before
    /// the call is left. `0` means the call is never left for this reason.
    ///
    /// The coordinator owns the value for the whole call, so it survives
    /// stage transitions and rejoins.
    var maxConsecutiveNegotiationFailures: Int {
        negotiationQueue.sync { negotiationFailuresLimit }
    }

    /// Sets how many consecutive publisher negotiations the SFU may reject
    /// before the call is left.
    ///
    /// The default is `3`. The value returns to `3` on clean-up.
    ///
    /// - Parameter count: The limit. `0`, and values below `0` (raised to
    ///   `0`), never leave the call for repeated rejections and keep
    ///   requesting a rejoin. The separate rejoin limit still applies. The
    ///   JS SDK raises values below `1` to `1`. This differs on purpose, like
    ///   `setDisconnectionTimeout(0)`.
    func setMaxConsecutiveNegotiationFailures(_ count: Int) {
        let count = max(0, count)
        negotiationQueue.sync { negotiationFailuresLimit = count }
        log.debug("Max consecutive negotiation failures was set to \(count).")
    }

    /// Clears the failure state and restores the default limit of `3`.
    func resetNegotiationFailures() {
        negotiationQueue.sync {
            hasPendingNegotiationRejection = false
            consecutiveNegotiationFailures = 0
            negotiationFailuresLimit = 3
        }
    }

    /// Observes the SFU decision for every publisher negotiation.
    ///
    /// The sink must not hop queues, so the outcomes keep their order.
    private func observePublisherNegotiations() {
        stateAdapter
            .publisherNegotiationPublisher
            .sink { [weak self] in self?.didNegotiatePublisher(accepted: $0) }
            .store(in: disposableBag)
    }

    /// Observes the stages, to apply or drop a rejection that ended before
    /// `joined`.
    private func observeStageTransitionsForNegotiations() {
        stateMachine
            .publisher
            .sink { [weak self] in self?.didUpdateStageForNegotiations($0) }
            .store(in: disposableBag)
    }

    /// Rejoins when the SFU rejects a publisher negotiation and leaves the
    /// call after `maxConsecutiveNegotiationFailures` rejections in a row.
    ///
    /// Only the stages that own the session (`joining`,
    /// `peerConnectionPreparing`, `joined`) are considered. Any other stage
    /// means the peer connection is being replaced, so the outcome is stale.
    /// An acceptance resets the count and drops a pending rejection.
    ///
    /// A rejection before `joined` is recorded and applied once the stage is
    /// `joined`. Leaving earlier is unsafe, because leaving during a pending
    /// join does not fail `joinResponseHandler` yet (IOS-2343).
    ///
    /// The stage check, the count and the transition share the state machine
    /// lock. The lock order is always state machine, then `negotiationQueue`.
    private func didNegotiatePublisher(accepted: Bool) {
        stateMachine.withLock { stage, transition in
            guard [.joining, .peerConnectionPreparing, .joined]
                .contains(stage.id) else {
                return
            }
            guard !accepted else {
                negotiationQueue.sync {
                    consecutiveNegotiationFailures = 0
                    hasPendingNegotiationRejection = false
                }
                return
            }
            guard stage.id == .joined else {
                negotiationQueue.sync { hasPendingNegotiationRejection = true }
                return
            }

            let isLimitReached = negotiationQueue.sync {
                hasPendingNegotiationRejection = false
                consecutiveNegotiationFailures += 1
                return negotiationFailuresLimit > 0
                    && consecutiveNegotiationFailures >= negotiationFailuresLimit
            }
            transitionAfterNegotiationRejection(
                from: stage,
                isLimitReached: isLimitReached,
                transition: transition
            )
        }
    }

    /// Applies or drops a pending rejection when the stage changes.
    ///
    /// The state machine publishes while it holds its lock. This method must
    /// not take that lock, so `joined` applies the rejection in a task.
    private func didUpdateStageForNegotiations(
        _ stage: StateMachine.Stage
    ) {
        switch stage.id {
        case .joined:
            let hasPending = negotiationQueue
                .sync { hasPendingNegotiationRejection }
            guard hasPending else { return }
            Task(disposableBag: disposableBag) { [weak self] in
                self?.applyPendingNegotiationRejectionIfNeeded()
            }
        case .joining, .peerConnectionPreparing:
            break
        default:
            negotiationQueue.sync { hasPendingNegotiationRejection = false }
        }
    }

    /// Counts the pending rejection, if any, and transitions like a live one.
    private func applyPendingNegotiationRejectionIfNeeded() {
        stateMachine.withLock { stage, transition in
            guard stage.id == .joined else { return }
            let isLimitReached: Bool? = negotiationQueue.sync {
                guard hasPendingNegotiationRejection else { return nil }
                hasPendingNegotiationRejection = false
                consecutiveNegotiationFailures += 1
                return negotiationFailuresLimit > 0
                    && consecutiveNegotiationFailures >= negotiationFailuresLimit
            }
            guard let isLimitReached else { return }
            transitionAfterNegotiationRejection(
                from: stage,
                isLimitReached: isLimitReached,
                transition: transition
            )
        }
    }

    /// Leaves the call at the limit. Otherwise requests a rejoin.
    private func transitionAfterNegotiationRejection(
        from stage: StateMachine.Stage,
        isLimitReached: Bool,
        transition: (StateMachine.Stage) -> Void
    ) {
        if isLimitReached {
            log.warning(
                "The SFU rejected too many publisher negotiations. Leaving.",
                subsystems: .webRTC
            )
            transition(
                .leaving(
                    stage.context,
                    reason: Call.LeaveReason
                        .repeatedNegotiationFailures.rawValue,
                    initiator: .sdkError
                )
            )
        } else {
            log.warning(
                "The SFU rejected a publisher negotiation. Rejoining.",
                subsystems: .webRTC
            )
            var context = stage.context
            context.reconnectionStrategy = .rejoin
            transition(.disconnected(context))
        }
    }

    // MARK: - Codec preference

    /// Updates video publishing options asynchronously.
    ///
    /// Updates the preferred video codec and max bitrate for video streaming by
    /// modifying the current video options and applying them via the state
    /// adapter.
    ///
    /// - Parameters:
    ///    - preferredVideoCodec: The preferred video codec (e.g., H264, VP8, VP9, AV1).
    ///    - maxBitrate: The maximum allowed bitrate for video streaming.
    func updatePublishOptions(
        preferredVideoCodec: VideoCodec,
        maxBitrate: Int
    ) async {
        // For the request videoCodec, we query WebRTC to get the best
        // fmtp to use.
        let fmtp = stateAdapter
            .peerConnectionFactory
            .codecCapabilities(for: preferredVideoCodec)?.fmtp ?? ""

        if fmtp.isEmpty {
            log.warning(
                "Unable to detect fmtp for video codec:\(preferredVideoCodec).",
                subsystems: .webRTC
            )
        }

        await stateAdapter.set(
            publishOptions: PublishOptions(
                video: [
                    .init(
                        codec: preferredVideoCodec,
                        fmtp: fmtp,
                        bitrate: maxBitrate
                    )
                ]
            )
        )
    }

    func updateAudioSessionPolicy(_ policy: AudioSessionPolicy) async {
        await stateAdapter.set(audioSessionPolicy: policy)
    }

    func enableClientCapabilities(_ capabilities: Set<ClientCapability>) async {
        await stateAdapter.enableClientCapabilities(capabilities)
    }

    func disableClientCapabilities(_ capabilities: Set<ClientCapability>) async {
        await stateAdapter.disableClientCapabilities(capabilities)
    }

    // MARK: - CallKit tracing

    func didPerform(_ action: WebRTCTrace.CallKitAction) async {
        await stateAdapter.trace(.init(action))
    }

    // MARK: - Call Tracing

    /// Forwards a call-level trace to the shared tracing adapter.
    ///
    /// This keeps call-flow diagnostics, such as intercepted joins, in the
    /// same trace stream as lower-level WebRTC events.
    func trace(_ trace: WebRTCTrace) async {
        await stateAdapter.trace(trace)
    }

    // MARK: - Private

    /// Creates the state machine for managing WebRTC stages.
    ///
    /// - Returns: The newly created state machine.
    private func makeStateMachine() async -> WebRTCCoordinator.StateMachine {
        .init(.init(coordinator: self))
    }

    private func observeApplicationWillTerminate() {
        applicationTerminationAdapter
            .publisher
            .sink { [weak self] in self?.didReceiveApplicationWillTerminate($0) }
            .store(in: disposableBag)
    }

    /// Leaves the call through the leaving stage, and asks the adapter to
    /// wait until the stage is no longer `leaving`.
    private func didReceiveApplicationWillTerminate(
        _ addWork: (@escaping ApplicationTerminationAdapter.Work) -> Void
    ) {
        leave(reason: Call.LeaveReason.appTerminated.rawValue)
        addWork { [weak self] in
            _ = try await self?
                .stateMachine
                .publisher
                .filter { $0.id != .leaving }
                .nextValue()
        }
    }

    #if OBSERVE_RECONNECTION_NOTIFICATIONS
    /// Observes notifications for forced reconnection requests and transitions
    /// the state machine accordingly.
    private func observeForceReconnectionRequests() {
        NotificationCenter
            .default
            .publisher(for: .init("video.getstream.io.reconnect.fast"))
            .sink { [weak self] _ in
                guard let self else { return }
                stateMachine.currentStage.context.reconnectionStrategy = .fast(
                    disconnectedSince: .init(),
                    deadline: stateMachine.currentStage.context.fastReconnectDeadlineSeconds
                )
                stateMachine.transition(
                    .disconnected(stateMachine.currentStage.context)
                )
            }
            .store(in: disposableBag)

        NotificationCenter
            .default
            .publisher(for: .init("video.getstream.io.reconnect.rejoin"))
            .sink { [weak self] _ in
                guard let self else { return }
                stateMachine.currentStage.context.reconnectionStrategy = .rejoin
                stateMachine.transition(
                    .disconnected(stateMachine.currentStage.context)
                )
            }
            .store(in: disposableBag)

        NotificationCenter
            .default
            .publisher(for: .init("video.getstream.io.reconnect.migrate"))
            .sink { [weak self] _ in
                guard let self else { return }
                stateMachine.currentStage.context.reconnectionStrategy = .migrate
                stateMachine.transition(
                    .disconnected(stateMachine.currentStage.context)
                )
            }
            .store(in: disposableBag)
    }
    #endif
}
