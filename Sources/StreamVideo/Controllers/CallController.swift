//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
import Foundation
import StreamWebRTC

/// Class that handles a particular call.
class CallController: @unchecked Sendable {
    private enum DisposableKey: String {
        case participantsCountUpdatesEvent
        case currentUserBlocked
        case backstageSetting
        case hlsCallEnded
        case hlsBackstage
    }

    private lazy var clientEventReporter: ClientEventReporting = ClientEventReporter(
        api: defaultAPI,
        context: .init(
            userId: user.id,
            callType: callType,
            callId: callId
        )
    )

    private lazy var webRTCCoordinator = webRTCCoordinatorFactory.buildCoordinator(
        user: user,
        apiKey: apiKey,
        callCid: callCid(from: callId, callType: callType),
        videoConfig: videoConfig,
        callSettings: initialCallSettings,
        clientEventReporter: clientEventReporter
    ) {
        [weak self, callId] create, ring, migratingFrom, migratingFromList, notify, options, declaresPlaybackCapabilities in
        if let self {
            return try await authenticateCall(
                create: create,
                ring: ring,
                migratingFrom: migratingFrom,
                migratingFromList: migratingFromList,
                notify: notify,
                options: options,
                declaresPlaybackCapabilities: declaresPlaybackCapabilities
            )
        } else {
            throw ClientError("Unable to authenticate callId:\(callId).")
        }
    }

    weak var call: Call? {
        didSet {
            subscribeToParticipantsCountUpdatesEvent(call)
            subscribeToCurrentUserBlockedState(call)
            subscribeToBackstageSetting(call)
            if let call {
                Task(disposableBag: disposableBag) { @MainActor [weak self] in
                    guard let self else { return }
                    call.state.sessionId = await webRTCCoordinator.stateAdapter.sessionID
                    call.state.isSpeakingWhileMuted = await webRTCCoordinator
                        .stateAdapter
                        .isSpeakingWhileMuted
                }
            }
        }
    }

    private let user: User
    private let callId: String
    private let callType: String
    private let apiKey: String
    private let defaultAPI: DefaultAPIEndpoints
    private let videoConfig: VideoConfig
    private let webRTCCoordinatorFactory: WebRTCCoordinatorProviding
    private var cachedLocation: String?
    private let initialCallSettings: CallSettings

    private var webRTCClientSessionIDObserver: AnyCancellable?
    private var webRTCClientStateObserver: AnyCancellable?
    private var webRTCParticipantsObserver: AnyCancellable?
    private var participants: CollectionDelayedUpdateObserver<[String: CallParticipant]>?

    /// Owns the HLS player of the call.
    let hlsStateAdapter: HLSStateAdapter

    private let disposableBag = DisposableBag()
    private let callSettingsProcessingQueue = OperationQueue(maxConcurrentOperationCount: 1)

    init(
        defaultAPI: DefaultAPIEndpoints,
        user: User,
        callId: String,
        callType: String,
        apiKey: String,
        videoConfig: VideoConfig,
        initialCallSettings: CallSettings,
        cachedLocation: String?,
        webRTCCoordinatorFactory: WebRTCCoordinatorProviding = WebRTCCoordinatorFactory(),
        hlsStateAdapter: HLSStateAdapter = .init()
    ) {
        self.user = user
        self.callId = callId
        self.callType = callType
        self.apiKey = apiKey
        self.videoConfig = videoConfig
        self.initialCallSettings = initialCallSettings
        self.defaultAPI = defaultAPI
        self.cachedLocation = cachedLocation
        self.webRTCCoordinatorFactory = webRTCCoordinatorFactory
        self.hlsStateAdapter = hlsStateAdapter

        _ = webRTCCoordinator

        Task(disposableBag: disposableBag) { @MainActor [weak self] in
            guard let self else { return }
            await handleParticipantCountUpdated()
            let participantsPublisher = await webRTCCoordinator.stateAdapter.$participants
            participants = CollectionDelayedUpdateObserver(
                publisher: participantsPublisher.eraseToAnyPublisher(),
                initial: [:],
                mode: .throttle(scheduler: DispatchQueue.main, latest: true)
            )
            handleParticipantsUpdated()
            await observeSessionIDUpdates()
            await observeStatsReporterUpdates()
            await observeCallSettingsUpdates()
            await observeSpeakingWhileMutedUpdates()
            await observeOwnCapabilitiesUpdates()
            await observeSFUEvents()
        }
    }

    func sessionID() async -> String { await webRTCCoordinator.stateAdapter.sessionID }

    /// Joins a call with the provided information and join source.
    /// The returned `JoinCallResponse` is emitted only after the call flow has
    /// reached the connected state.
    ///
    /// - Parameters:
    ///   - callType: The type of the call.
    ///   - callId: The id of the call.
    ///   - callSettings: The current call settings.
    ///   - videoOptions: Configuration options about the video.
    ///   - options: Create call options.
    ///   - migratingFrom: If SFU migration is being performed.
    ///   - ring: Whether ringing events should be handled.
    ///   - notify: Whether users should be notified about the call.
    ///   - source: Describes the source from which the join action was triggered.
    ///            Use this to indicate if the call was joined from in-app UI or
    ///            via CallKit.
    ///   - enableHLSPlayback: Whether the first join opts in to HLS playback.
    ///   - coordinatorJoinAttemptCount: Zero-based retry index of the
    ///     coordinator join attempt.
    /// - Returns: A newly created `JoinCallResponse`.
    /// - Throws: If authentication, API call, or SFU connection fails.
    @discardableResult
    func joinCall(
        create: Bool = true,
        callSettings: CallSettings?,
        options: CreateCallOptions? = nil,
        ring: Bool = false,
        notify: Bool = false,
        source: JoinSource,
        policy: WebRTCJoinPolicy = .default,
        enableHLSPlayback: Bool = false,
        coordinatorJoinAttemptCount: Int = 0
    ) async throws -> JoinCallResponse {
        /// Each join attempt creates a fresh `PassthroughSubject` so
        /// that a failure from a previous attempt cannot accidentally
        /// complete a future retry on the same controller.
        ///
        /// The subject is handed to the WebRTC coordinator via
        /// ``WebRTCCoordinator/connect(create:callSettings:options:ring:notify:source:joinResponseHandler:policy:)``
        /// which stores it on the state-machine context. Once the
        /// coordinator's joining flow succeeds, it calls
        /// ``WebRTCCoordinator.StateMachine.Stage/reportJoinCompletion()``
        /// which sends the ``JoinCallResponse`` on this subject.
        ///
        /// Because `PassthroughSubject` does **not** replay values,
        /// a response emitted between the moment `connect()` returns
        /// and the moment `nextValue` establishes its Combine
        /// subscription would be silently lost — causing a spurious
        /// 30-second timeout (`TimeOutError`).
        ///
        /// Wrapping the subject with `.relay()` eliminates this race:
        /// the relay subscribes eagerly and synchronously, buffering
        /// the latest value in a `CurrentValueSubject` so that
        /// `nextValue` always receives it regardless of timing.
        let joinCallResponseSubject = PassthroughSubject<JoinCallResponse, Error>()
        let relay = joinCallResponseSubject.relay()

        try await webRTCCoordinator.connect(
            create: create,
            callSettings: callSettings,
            options: options,
            ring: ring,
            notify: notify,
            source: source,
            ringJoinSource: await ringJoinSource(),
            joinResponseHandler: joinCallResponseSubject,
            policy: policy,
            enableHLSPlayback: enableHLSPlayback,
            coordinatorJoinAttemptCount: coordinatorJoinAttemptCount
        )

        do {
            return try await relay
                .nextValue(timeout: WebRTCConfiguration.timeout.join)
        } catch {
            // A leave or a coordinator error cancels the join, and both clean
            // up. Cleaning up here would race the SFU leave request.
            if !Task.isCancelled {
                await webRTCCoordinator.cleanUp()
            }
            throw error
        }
    }

    /// Changes the audio state for the current user.
    /// - Parameter isEnabled: whether audio should be enabled.
    func changeAudioState(
        isEnabled: Bool,
        file: StaticString = #file,
        function: StaticString = #function,
        line: UInt = #line
    ) async throws {
        await webRTCCoordinator.changeAudioState(
            isEnabled: isEnabled,
            file: file,
            function: function,
            line: line
        )
    }

    /// Applies an in-call audio bitrate/processing profile.
    ///
    /// Hi-fi profiles require dashboard `hifi_audio_enabled`.
    /// ``AudioBitrateProfile/voiceStandard`` does not, so a mid-call
    /// dashboard disable can still restore voice. Fetches call settings
    /// when they have not been loaded yet. The coordinator/applicator owns
    /// session, ADM, and stored profile; a throw means those were rolled
    /// back.
    func setAudioBitrateProfile(_ profile: AudioBitrateProfile) async throws {
        guard let call, await call.state.session != nil else {
            throw ClientError("Audio bitrate profiles require a joined call.")
        }
        if profile != .voiceStandard {
            try await ensureHiFiAudioEnabled()
        }
        try await webRTCCoordinator.setAudioBitrateProfile(profile)
    }

    /// Changes the video state for the current user.
    /// - Parameter isEnabled: whether video should be enabled.
    func changeVideoState(isEnabled: Bool) async throws {
        await webRTCCoordinator.changeVideoState(isEnabled: isEnabled)
    }

    /// Changes the availability of sound during the call.
    /// - Parameter isEnabled: whether the sound should be enabled.
    func changeSoundState(isEnabled: Bool) async throws {
        await webRTCCoordinator.changeSoundState(isEnabled: isEnabled)
    }

    /// Changes the camera position (front/back) for the current user.
    /// - Parameters:
    ///  - position: the new camera position.
    func changeCameraMode(position: CameraPosition) async throws {
        try await webRTCCoordinator.changeCameraMode(position: position)
    }

    /// Changes the speaker state.
    /// - Parameter isEnabled: whether the speaker should be enabled.
    func changeSpeakerState(isEnabled: Bool) async throws {
        await webRTCCoordinator.changeSpeakerState(isEnabled: isEnabled)
    }

    /// Changes the track visibility for a participant (not visible if they go off-screen).
    /// - Parameters:
    ///  - participant: the participant whose track visibility would be changed.
    ///  - isVisible: whether the track should be visible.
    func changeTrackVisibility(for participant: CallParticipant, isVisible: Bool) async {
        await webRTCCoordinator.changeTrackVisibility(
            for: participant,
            isVisible: isVisible
        )
    }

    /// Attaches or clears an E2EE manager. Must run before peer connections
    /// exist.
    ///
    /// Forwards to ``WebRTCStateAdapter/setE2EEManager(_:)``. Join then
    /// reads that same instance for ``JoinCallRequest.e2ee``.
    ///
    /// - Parameter manager: The encryption manager to attach, or `nil`
    ///   to clear it.
    /// - Throws: If publisher or subscriber peer connections already exist.
    func setE2EEManager(_ manager: E2EEManager?) async throws {
        try await webRTCCoordinator.stateAdapter.setE2EEManager(manager)
    }

    /// Sets a `videoFilter` for the current call.
    /// - Parameter videoFilter: A `VideoFilter` instance representing the video filter to set.
    func setVideoFilter(_ videoFilter: VideoFilter?) {
        Task(disposableBag: disposableBag) { [weak self] in
            guard let self else { return }
            await webRTCCoordinator.setVideoFilter(videoFilter)
        }
    }

    /// Sets an `audioFilter` for the current call.
    ///
    /// Forwards to the applicator so music and screenshare can suppress
    /// live output without `Call` knowing about either.
    /// - Parameter audioFilter: An `AudioFilter` instance to apply, or
    ///   `nil` to clear it.
    func setAudioFilter(_ audioFilter: AudioFilter?) {
        webRTCCoordinator.setAudioFilter(audioFilter)
    }

    /// Filter last requested by `Call.setAudioFilter`, including while
    /// music or screenshare stash live output.
    var requestedAudioFilter: AudioFilter? {
        webRTCCoordinator.requestedAudioFilter
    }

    /// Starts screensharing for the current call.
    /// - Parameters:
    ///   - type: The screensharing type (in-app or broadcasting).
    ///   - includeAudio: Whether to capture app audio during screensharing.
    ///     Only valid for `.inApp`; ignored otherwise.
    func startScreensharing(
        type: ScreensharingType,
        includeAudio: Bool
    ) async throws {
        try await webRTCCoordinator.startScreensharing(
            type: type,
            includeAudio: includeAudio
        )
    }

    func stopScreensharing() async throws {
        try await webRTCCoordinator.stopScreensharing()
    }

    /// Starts noise cancellation asynchronously.
    /// - Throws: An error if starting noise cancellation fails.
    func startNoiseCancellation(_ sessionID: String) async throws {
        try await webRTCCoordinator.startNoiseCancellation(sessionID)
    }

    /// Stops noise cancellation asynchronously.
    /// - Throws: An error if stopping noise cancellation fails.
    func stopNoiseCancellation(_ sessionID: String) async throws {
        try await webRTCCoordinator.stopNoiseCancellation(sessionID)
    }

    func changePinState(
        isEnabled: Bool,
        sessionId: String
    ) async throws {
        try await webRTCCoordinator.changePinState(
            isEnabled: isEnabled,
            sessionId: sessionId
        )
    }

    /// Updates the track size for the provided participant.
    /// - Parameters:
    ///  - trackSize: the size of the track in points.
    ///  - participant: the call participant.
    func updateTrackSize(_ trackSize: CGSize, for participant: CallParticipant) async {
        guard participant.trackSize != trackSize else { return }
        await webRTCCoordinator.updateTrackSize(trackSize, for: participant)
    }

    func updateOwnCapabilities(ownCapabilities: [OwnCapability]) async {
        let oldValue = await webRTCCoordinator.stateAdapter.ownCapabilities
        let newValue = Set(ownCapabilities)

        guard oldValue != newValue else {
            return
        }

        await webRTCCoordinator
            .stateAdapter
            .enqueueOwnCapabilities { .init(ownCapabilities) }
    }

    /// Initiates a focus operation at a specific point on the camera's view.
    ///
    /// This method attempts to focus the camera at the given point by calling the `focus(at:)`
    /// method on the current WebRTC client. The focus point is specified as a `CGPoint` within the
    /// coordinate space of the view.
    ///
    /// - Parameter point: A `CGPoint` value representing the location within the view where the
    /// camera should attempt to focus. The coordinate space of the point is typically normalized to the
    /// range [0, 1], where (0, 0) represents the top-left corner of the view, and (1, 1) represents the
    /// bottom-right corner.
    /// - Throws: An error if the focus operation cannot be completed. This might occur if there is no
    /// current WebRTC client available, if the camera does not support tap to focus, or if an internal error
    /// occurs within the WebRTC client.
    ///
    /// - Note: Before calling this method, ensure that the device's camera supports tap to focus
    /// functionality and that the current WebRTC client is properly configured and connected. Otherwise,
    /// the method may throw an error.
    func focus(at point: CGPoint) async throws {
        try await webRTCCoordinator.focus(at: point)
    }

    /// Adds the `AVCapturePhotoOutput` on the `CameraVideoCapturer` to enable photo
    /// capturing capabilities.
    ///
    /// This method configures the local user's `CameraVideoCapturer` with an
    /// `AVCapturePhotoOutput` for capturing photos. This enhancement allows applications to capture
    /// still images while video capturing is ongoing.
    ///
    /// - Parameter capturePhotoOutput: The `AVCapturePhotoOutput` instance to be added
    /// to the `CameraVideoCapturer`. This output enables the capture of photos alongside video
    /// capturing.
    ///
    /// - Throws: An error if the `CameraVideoCapturer` does not support adding an `AVCapturePhotoOutput`.
    /// This method is specifically designed for `RTCCameraVideoCapturer` instances. If the
    /// `CameraVideoCapturer` in use does not support photo output functionality, an appropriate error
    /// will be thrown to indicate that the operation is not supported.
    ///
    /// - Warning: A maximum of one output of each type may be added.
    func addCapturePhotoOutput(_ capturePhotoOutput: AVCapturePhotoOutput) async throws {
        try await webRTCCoordinator.addCapturePhotoOutput(capturePhotoOutput)
    }

    /// Removes the `AVCapturePhotoOutput` from the `CameraVideoCapturer` to disable photo
    /// capturing capabilities.
    ///
    /// This method configures the local user's `CameraVideoCapturer` by removing an
    /// `AVCapturePhotoOutput` previously added for capturing photos. This action is necessary when
    /// the application needs to stop capturing still images or when adjusting the capturing setup. It ensures
    /// that the video capturing process can continue without the overhead or interference of photo
    /// capturing capabilities.
    ///
    /// - Parameter capturePhotoOutput: The `AVCapturePhotoOutput` instance to be removed
    /// from the `CameraVideoCapturer`. Removing this output disables the capture of photos alongside
    /// video capturing.
    ///
    /// - Throws: An error if the `CameraVideoCapturer` does not support removing an
    /// `AVCapturePhotoOutput`.
    /// This method is specifically designed for `RTCCameraVideoCapturer` instances. If the
    /// `CameraVideoCapturer` in use does not support the removal of photo output functionality, an
    /// appropriate error will be thrown to indicate that the operation is not supported.
    ///
    /// - Note: Ensure that the `AVCapturePhotoOutput` being removed was previously added to the
    /// `CameraVideoCapturer`. Attempting to remove an output that is not currently added will not
    /// affect the capture session but may result in unnecessary processing.
    func removeCapturePhotoOutput(_ capturePhotoOutput: AVCapturePhotoOutput) async throws {
        try await webRTCCoordinator.removeCapturePhotoOutput(capturePhotoOutput)
    }

    /// Adds an `AVCaptureVideoDataOutput` to the `CameraVideoCapturer` for video frame
    /// processing capabilities.
    ///
    /// This method configures the local user's `CameraVideoCapturer` with an
    /// `AVCaptureVideoDataOutput`, enabling the processing of video frames. This is particularly
    /// useful for applications that require access to raw video data for analysis, filtering, or other processing
    /// tasks while video capturing is in progress.
    ///
    /// - Parameter videoOutput: The `AVCaptureVideoDataOutput` instance to be added to
    /// the `CameraVideoCapturer`. This output facilitates the capture and processing of live video
    /// frames.
    ///
    /// - Throws: An error if the `CameraVideoCapturer` does not support adding an
    /// `AVCaptureVideoDataOutput`. This functionality is specific to `RTCCameraVideoCapturer`
    /// instances. If the current `CameraVideoCapturer` does not accommodate video output, an error
    /// will be thrown to signify the unsupported operation.
    ///
    /// - Warning: A maximum of one output of each type may be added. For applications linked on or
    /// after iOS 16.0, this restriction no longer applies to AVCaptureVideoDataOutputs. When adding more
    /// than one AVCaptureVideoDataOutput, AVCaptureSession.hardwareCost must be taken into account.
    func addVideoOutput(_ videoOutput: AVCaptureVideoDataOutput) async throws {
        try await webRTCCoordinator.addVideoOutput(videoOutput)
    }

    /// Removes an `AVCaptureVideoDataOutput` from the `CameraVideoCapturer` to disable
    /// video frame processing capabilities.
    ///
    /// This method reconfigures the local user's `CameraVideoCapturer` by removing an
    /// `AVCaptureVideoDataOutput` that was previously added. This change is essential when the
    /// application no longer requires access to raw video data for analysis, filtering, or other processing
    /// tasks, or when adjusting the video capturing setup for different operational requirements. It ensures t
    /// hat video capturing can proceed without the additional processing overhead associated with
    /// handling video frame outputs.
    ///
    /// - Parameter videoOutput: The `AVCaptureVideoDataOutput` instance to be removed
    /// from the `CameraVideoCapturer`. Removing this output stops the capture and processing of live video
    /// frames through the specified output, simplifying the capture session.
    ///
    /// - Throws: An error if the `CameraVideoCapturer` does not support removing an
    /// `AVCaptureVideoDataOutput`. This functionality is tailored for `RTCCameraVideoCapturer`
    /// instances. If the `CameraVideoCapturer` being used does not permit the removal of video outputs,
    /// an error will be thrown to indicate the unsupported operation.
    ///
    /// - Note: It is crucial to ensure that the `AVCaptureVideoDataOutput` intended for removal
    /// has been previously added to the `CameraVideoCapturer`. Trying to remove an output that is
    /// not part of the capture session will have no negative impact but could lead to unnecessary processing
    /// and confusion.
    func removeVideoOutput(_ videoOutput: AVCaptureVideoDataOutput) async throws {
        try await webRTCCoordinator.removeVideoOutput(videoOutput)
    }

    /// Zooms the camera video by the specified factor.
    ///
    /// This method attempts to zoom the camera's video feed by adjusting the `videoZoomFactor` of
    /// the camera's active device. It first checks if the video capturer is of type `RTCCameraVideoCapturer`
    /// and if the current camera device supports zoom by verifying that the `videoMaxZoomFactor` of
    /// the active format is greater than 1.0. If these conditions are met, it proceeds to apply the requested
    /// zoom factor, clamping it within the supported range to avoid exceeding the device's capabilities.
    ///
    /// - Parameter factor: The desired zoom factor. A value of 1.0 represents no zoom, while values
    /// greater than 1.0 increase the zoom level. The factor is clamped to the maximum zoom factor supported
    /// by the device to ensure it remains within valid bounds.
    ///
    /// - Throws: `ClientError.Unexpected` if the video capturer is not of type
    /// `RTCCameraVideoCapturer`, or if the device does not support zoom. Also, throws an error if
    /// locking the device for configuration fails.
    ///
    /// - Note: This method should be used cautiously, as setting a zoom factor significantly beyond the
    /// optimal range can degrade video quality.
    func zoom(by factor: CGFloat) async throws {
        try await webRTCCoordinator.zoom(by: factor)
    }

    /// The shared HLS player of the call. `nil` unless the call plays HLS.
    func hlsPlayer() async -> HLSPlayer? {
        guard let call else { return nil }
        return await hlsStateAdapter.player(for: call)
    }

    func leave(reason: String?, initiator: Call.LeaveInitiator = .unknown) {
        resetPlaybackType(of: call)
        call = nil
        // The next join observes again. Until then the old observer would
        // leave the call on a failed attempt that the join retries.
        webRTCClientStateObserver = nil
        webRTCCoordinator.leave(reason: reason, initiator: initiator)
    }

    /// Waits until the WebRTC coordinator is idle.
    func waitForLeave() async throws {
        _ = try await webRTCCoordinator
            .stateMachine
            .publisher
            .filter { $0.id == .idle }
            .nextValue(timeout: CallConfiguration.timeout.leave)
    }

    /// Cleans up the call controller.
    func cleanUp() {
        guard call != nil else { return }
        resetPlaybackType(of: call)
        call = nil
        Task(disposableBag: disposableBag) { [weak self] in
            guard let self else { return }
            await webRTCCoordinator.cleanUp()
        }
    }

    /// Collects user feedback asynchronously.
    ///
    /// The submission carries the call's session id, which allows the feedback
    /// to be correlated with the call session (and its stats) on the backend.
    /// It is reported even when the feedback is collected after the call
    /// ended, which is the common case for a post-call rating screen.
    ///
    /// - Parameters:
    ///   - custom: Optional custom data in the form of a dictionary of String keys and RawJSON values.
    ///   - rating: Optional rating provided by the user.
    ///   - reason: Optional reason for the user's feedback.
    /// - Returns: An instance of `CollectUserFeedbackResponse` representing the result of collecting feedback.
    /// - Throws: An error if the feedback collection process encounters an issue.
    func collectUserFeedback(
        custom: [String: RawJSON]? = nil,
        rating: Int,
        reason: String? = nil
    ) async throws -> CollectUserFeedbackResponse {
        try await defaultAPI.collectUserFeedback(
            type: callType,
            id: callId,
            collectUserFeedbackRequest: .init(
                custom: custom,
                rating: rating,
                reason: reason,
                sdk: SystemEnvironment.sdkName,
                sdkVersion: SystemEnvironment.version,
                userSessionId: await webRTCCoordinator.stateAdapter.lastSessionID
            )
        )
    }

    // MARK: - Incoming video policy

    /// Sets the incoming video policy. This function updates the state and informs the coordinator
    /// about the new video policy asynchronously.
    ///
    /// - Parameter value: The new `setIncomingVideoQualitySettings` to be applied. It determines
    ///   whether video streams are allowed, manually controlled, or disabled for
    ///   specific session groups.
    func setIncomingVideoQualitySettings(
        _ value: IncomingVideoQualitySettings
    ) async {
        await webRTCCoordinator.setIncomingVideoQualitySettings(value)
    }

    // MARK: - Disconnection timeout

    /// Sets the disconnection timeout for the current call.
    ///
    /// The timeout defines how long a user can stay disconnected
    /// before being dropped from the call.
    ///
    /// - Parameter timeout: The time interval to set as the timeout.
    func setDisconnectionTimeout(_ timeout: TimeInterval) {
        webRTCCoordinator.setDisconnectionTimeout(timeout)
    }

    /// Sets the capture session that the camera capturer uses.
    func setVideoCaptureSession(_ videoCaptureSession: AVCaptureSession) {
        webRTCCoordinator.setVideoCaptureSession(videoCaptureSession)
    }

    /// Sets how many consecutive publisher negotiations the SFU may reject
    /// before the call is left.
    ///
    /// The default is `3`. Clean-up resets the count and keeps the limit.
    ///
    /// - Parameter count: The limit. Values below `1` are clamped to `1`,
    ///   like the JS SDK. This prevents a rejoin loop.
    func setMaxConsecutiveNegotiationFailures(_ count: Int) {
        webRTCCoordinator.setMaxConsecutiveNegotiationFailures(count)
    }

    // MARK: - Codec preference

    /// Updates video publishing options with the preferred video codec and max bitrate for video
    /// streaming.
    ///
    /// - Parameters:
    ///    - preferredVideoCodec: The preferred video codec (e.g., H264, VP8, VP9, AV1).
    ///    - maxBitrate: The maximum allowed bitrate for video streaming.
    func updatePublishOptions(
        preferredVideoCodec: VideoCodec,
        maxBitrate: Int
    ) async {
        await webRTCCoordinator.updatePublishOptions(
            preferredVideoCodec: preferredVideoCodec,
            maxBitrate: maxBitrate
        )
    }

    /// Updates the audio session policy for the WebRTC coordinator.
    ///
    /// This function configures how the audio session behaves during calls,
    /// such as mixing with other audio or interrupting other audio sources.
    ///
    /// - Parameter policy: The audio session policy to apply
    /// - Throws: An error if the policy update fails
    func updateAudioSessionPolicy(_ policy: AudioSessionPolicy) async {
        await webRTCCoordinator.updateAudioSessionPolicy(policy)
    }

    /// Sets up observation of WebRTC state changes.
    ///
    /// This function establishes a subscription to the WebRTC coordinator's
    /// state machine to monitor connection status changes. The observer
    /// will be notified on the main queue when the WebRTC state changes.
    func observeWebRTCStateUpdated() {
        guard webRTCClientStateObserver == nil else {
            return
        }
        
        webRTCClientStateObserver = webRTCCoordinator
            .stateMachine
            .publisher
            .log(.debug) { "WebRTC stack connection status updated to \($0.id)." }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.webRTCClientDidUpdateStage($0) }
    }

    // MARK: - Client Capabilities

    func enableClientCapabilities(_ capabilities: Set<ClientCapability>) async {
        await webRTCCoordinator.enableClientCapabilities(capabilities)
    }

    func disableClientCapabilities(_ capabilities: Set<ClientCapability>) async {
        await webRTCCoordinator.disableClientCapabilities(capabilities)
    }

    // MARK: - CallKit tracing

    func didPerform(_ action: WebRTCTrace.CallKitAction) async {
        await webRTCCoordinator.didPerform(action)
    }

    // MARK: - Call tracing

    /// Records a call-level trace that should be forwarded into the WebRTC
    /// tracing pipeline.
    ///
    /// This is used for call flow events that are not emitted by a lower-level
    /// WebRTC component directly, such as join interception failures.
    func trace(_ trace: WebRTCTrace) async {
        await webRTCCoordinator.trace(trace)
    }

    // MARK: - private

    /// Source of an outgoing ring's acceptance, or nil for other joins.
    /// Ringing clears only after the call becomes active.
    @MainActor
    private func ringJoinSource() -> ClientEventJoinSource? {
        guard
            let call,
            call.streamVideo.state.ringingCall === call,
            call.state.createdBy?.id == user.id
        else {
            return nil
        }

        if
            let sessionId = call.state.session?.id,
            sessionId == call.state.sessionIdWithPolledAccept {
            return .ringPollAPI
        }
        return .ringWS
    }

    private func handleParticipantsUpdated() {
        webRTCParticipantsObserver = participants?
            .$value
            .removeDuplicates() // Avoid unnecessary updates when participants haven't changed.
            .sinkTask(storeIn: disposableBag) { @MainActor [weak self] participants in
                self?.call?.state.participantsMap = participants
            }
    }

    private func handleParticipantCountUpdated() async {
        await webRTCCoordinator
            .stateAdapter
            .$participantsCount
            .sinkTask(storeIn: disposableBag) { @MainActor [weak self] in self?.call?.state.participantCount = $0 }
            .store(in: disposableBag)

        await webRTCCoordinator
            .stateAdapter
            .$anonymousCount
            .sinkTask(storeIn: disposableBag) { @MainActor [weak self] in self?.call?.state.anonymousParticipantCount = $0 }
            .store(in: disposableBag)
    }

    /// Authenticates a join request and forwards SFU migration metadata to the
    /// backend.
    ///
    /// - Parameters:
    ///   - create: Whether the backend should create the call if needed.
    ///   - ring: Whether ringing side effects should be emitted.
    ///   - migratingFrom: The immediate SFU edge this flow is migrating from.
    ///   - migratingFromList: All exhausted SFU edges that should be avoided.
    ///   - notify: Whether the backend should notify call members.
    ///   - options: Additional call creation options and join-only hints.
    ///   - declaresPlaybackCapabilities: Whether the request tells the backend
    ///     that this client can play HLS.
    /// - Returns: The backend join response used to continue the WebRTC flow.
    /// - Throws: An error if location fetch or join request fails.
    ///
    /// - Note: `JoinCallRequest.e2ee` is `true` when an E2EE manager is set
    ///   on ``WebRTCStateAdapter``. `JoinCallRequest.unifiedSessionId` is the
    ///   id of that adapter. It stays the same across rejoins and migrations.
    private func authenticateCall(
        create: Bool,
        ring: Bool,
        migratingFrom: String?,
        migratingFromList: [String]?,
        notify: Bool,
        options: CreateCallOptions?,
        declaresPlaybackCapabilities: Bool
    ) async throws -> JoinCallResponse {
        let location = try await getLocation()
        var membersRequest = [MemberRequest]()
        
        options?.memberIds?.forEach {
            membersRequest.append(.init(userId: $0))
        }
        options?.members?.forEach {
            membersRequest.append($0)
        }

        let callRequest = CallRequest(
            custom: options?.custom,
            members: membersRequest,
            settingsOverride: options?.settings,
            startsAt: options?.startsAt,
            team: options?.team
        )
        let joinCall = JoinCallRequest(
            create: create,
            data: callRequest,
            e2ee: await webRTCCoordinator.stateAdapter.e2eeManager != nil,
            hintHighScaleLivestreamPublisher: options?.highScaleLivestreamPublisherHint,
            location: location,
            migratingFrom: migratingFrom,
            migratingFromList: migratingFromList?.isEmpty == false ? migratingFromList : nil,
            notify: notify,
            playbackCapabilities: declaresPlaybackCapabilities ? [PlaybackResponseType.hls.rawValue] : nil,
            ring: ring,
            ringId: await call?.ringContext.ringId,
            unifiedSessionId: webRTCCoordinator.stateAdapter.unifiedSessionId
        )

        return try await defaultAPI.joinCall(
            type: callType,
            id: callId,
            joinCallRequest: joinCall
        )
    }

    /// Dashboard gate for music / hi-fi profiles. Fetches call settings
    /// once if they have not been loaded yet.
    private func ensureHiFiAudioEnabled() async throws {
        guard let call else {
            throw ClientError("Call is not available.")
        }
        if let settings = await call.state.settings {
            guard settings.audio.hifiAudioEnabled == true else {
                throw ClientError("Hi-fi audio is not enabled on dashboard settings.")
            }
            return
        }
        _ = try await call.get()
        guard await call.state.settings?.audio.hifiAudioEnabled == true else {
            throw ClientError("Hi-fi audio is not enabled on dashboard settings.")
        }
    }

    private func prefetchLocation() {
        Task(disposableBag: disposableBag) { [weak self] in
            guard let self else { return }
            do {
                self.cachedLocation = try await getLocation()
            } catch {
                log.error(error)
            }
        }
    }

    private func getLocation() async throws -> String {
        if let cachedLocation {
            return cachedLocation
        }
        return try await LocationFetcher.getLocation()
    }

    /// Builds the adapter that reports HLS playback of `player` for `call`.
    ///
    /// Returns nil when the join response disabled HLS stats or sent no usable
    /// `stats_token`, or when `call` has no call session id.
    @MainActor
    func makeHLSStatsAdapter(player: AVPlayer, call: Call) -> HLSStatsAdapter? {
        let callSessionId = call.state.session?.id ?? ""
        let stats = call.state.hlsStats
        guard let stats, !callSessionId.isEmpty else { return nil }
        return HLSStatsAdapter(
            player: player,
            api: defaultAPI,
            callType: call.callType,
            callId: call.callId,
            callSessionId: callSessionId,
            unifiedSessionId: webRTCCoordinator.stateAdapter.unifiedSessionId,
            statsToken: stats.token,
            interval: stats.interval
        )
    }

    /// Returns the call state to WebRTC once the call that played HLS ends,
    /// and frees the HLS player.
    private func resetPlaybackType(of call: Call?) {
        guard let call else { return }
        Task(disposableBag: disposableBag) { @MainActor [hlsStateAdapter] in
            if call.state.playbackType != .webRTC {
                call.state.playbackType = .webRTC
            }
            hlsStateAdapter.releasePlayer()
        }
    }

    private func webRTCClientDidUpdateStage(
        _ stage: WebRTCCoordinator.StateMachine.Stage
    ) {
        if stage.id != .hlsPlayback {
            disposableBag.remove(DisposableKey.hlsCallEnded.rawValue)
            disposableBag.remove(DisposableKey.hlsBackstage.rawValue)
        }

        switch stage.id {
        case .idle:
            resetPlaybackType(of: call)
            call?.update(reconnectionStatus: .disconnected)
        case .rejoining:
            call?.update(reconnectionStatus: .reconnecting)
        case .migrating:
            call?.update(reconnectionStatus: .migrating)
        case .leaving:
            call?.leave()
        case .hlsPlayback:
            /// HLS has no SFU health check, so coordinator count events stay
            /// the source of `participantCount`. It has no reconnection
            /// either, so the status stays `.connected`.
            let hlsStage = stage as? WebRTCCoordinator.StateMachine.Stage.HLSPlaybackStage
            subscribeToHLSCallEndedEvent(call, joinEndedAt: hlsStage?.joinEndedAt)
            subscribeToHLSBackstage(call, joinBackstage: hlsStage?.joinBackstage ?? false)
        case .joined:
            /// Once connected we should stop listening for CallSessionParticipantCountsUpdatedEvent
            /// updates and only rely on the healthCheck event.
            disposableBag.remove(DisposableKey.participantsCountUpdatesEvent.rawValue)

            call?.update(reconnectionStatus: .connected)
        case .error:
            Task(disposableBag: disposableBag) { @MainActor [weak self] in
                guard let self else { return }
                if let call, let errorStage = stage as? WebRTCCoordinator.StateMachine.Stage.ErrorStage {
                    call.transitionDueToError(errorStage.error)
                }
                call?.leave(
                    initiator: .sdkError,
                    reason: Call.LeaveReason.error.rawValue
                )
            }
        default:
            break
        }
    }

    /// Leaves when the call ends. HLS has no SFU `CallEnded` event, so this
    /// watches `endedAt`, which replays an end from before the stage started.
    /// `joinEndedAt` is the end the join response already carried. Ignore it.
    private func subscribeToHLSCallEndedEvent(
        _ call: Call?,
        joinEndedAt: Date?
    ) {
        disposableBag.remove(DisposableKey.hlsCallEnded.rawValue)

        guard let call else { return }

        /// The stage updates arrive on the main queue. Subscribing at once
        /// keeps the current value from slipping past the subscription.
        MainActor.assumeIsolated {
            call
                .state
                .$endedAt
                .compactMap { $0 }
                .filter { $0 != joinEndedAt }
                // An end while the call is not on HLS must not use up
                // the subscription.
                .filter { [weak call] _ in
                    MainActor.assumeIsolated { call?.state.playbackType != .webRTC }
                }
                .first()
                .sinkTask(storeIn: disposableBag) { @MainActor [weak call] _ in
                    /// The stage can end before this task runs.
                    guard let call, call.state.playbackType != .webRTC else { return }
                    call.leave(
                        initiator: .remoteEvent,
                        reason: Call.LeaveReason.callEnded.rawValue
                    )
                }
                .store(in: disposableBag, key: DisposableKey.hlsCallEnded.rawValue)
        }
    }

    /// Leaves when the call goes backstage and the user cannot join it there,
    /// like `liveEnded` does for WebRTC. A `join-backstage` user stays.
    /// The current value is skipped only when the join response was already
    /// backstage. Any other `true` is a change after the join.
    private func subscribeToHLSBackstage(_ call: Call?, joinBackstage: Bool) {
        disposableBag.remove(DisposableKey.hlsBackstage.rawValue)

        guard let call else { return }

        MainActor.assumeIsolated {
            call
                .state
                .$backstage
                .removeDuplicates()
                .dropFirst(joinBackstage ? 1 : 0)
                .filter { $0 }
                .sinkTask(storeIn: disposableBag) { @MainActor [weak call] _ in
                    guard
                        let call,
                        call.state.playbackType != .webRTC,
                        !call.state.ownCapabilities.contains(.joinBackstage)
                    else {
                        return
                    }
                    call.leave(
                        initiator: .remoteEvent,
                        reason: Call.LeaveReason.liveEnded.rawValue
                    )
                }
                .store(in: disposableBag, key: DisposableKey.hlsBackstage.rawValue)
        }
    }

    private func subscribeToParticipantsCountUpdatesEvent(_ call: Call?) {
        disposableBag.remove(DisposableKey.participantsCountUpdatesEvent.rawValue)

        guard let call else { return }

        let anonymousUserRoleKey = "anonymous"

        call
            .eventPublisher(for: CallSessionParticipantCountsUpdatedEvent.self)
            .sinkTask(storeIn: disposableBag) { @MainActor [weak call] event in
                call?.state.participantCount = event
                    .participantsCountByRole
                    .filter { $0.key != anonymousUserRoleKey } // TODO: Workaround. To be removed
                    .values
                    .map(UInt32.init)
                    .reduce(0) { $0 + $1 }

                // TODO: Workaround. To be removed
                if event.anonymousParticipantCount > 0 {
                    call?.state.anonymousParticipantCount = UInt32(event.anonymousParticipantCount)
                } else if let anonymousCount = event.participantsCountByRole[anonymousUserRoleKey] {
                    call?.state.anonymousParticipantCount = UInt32(anonymousCount)
                } else {
                    call?.state.anonymousParticipantCount = 0
                }
            }
            .store(in: disposableBag, key: DisposableKey.participantsCountUpdatesEvent.rawValue)
    }

    /// Copies `settings.backstage.enabled` onto the WebRTC state adapter.
    /// A `join-backstage` user leaves on `liveEnded` when this is false.
    private func subscribeToBackstageSetting(_ call: Call?) {
        disposableBag.remove(DisposableKey.backstageSetting.rawValue)
        guard let call else { return }
        Task(disposableBag: disposableBag) { @MainActor [weak self] in
            guard let self else { return }
            call.state
                .$settings
                .sinkTask(storeIn: disposableBag) { [weak self] settings in
                    let enabled = settings?.backstage.enabled == true
                    await self?.webRTCCoordinator
                        .stateAdapter
                        .set(isBackstageEnabled: enabled)
                }
                .store(
                    in: self.disposableBag,
                    key: DisposableKey.backstageSetting.rawValue
                )
        }
    }

    private func subscribeToCurrentUserBlockedState(_ call: Call?) {
        disposableBag.remove(DisposableKey.currentUserBlocked.rawValue)
        guard let call else { return }
        let currentUser = user
        Task(disposableBag: disposableBag) { @MainActor [weak self] in
            guard let self else {
                return
            }

            call
                .state
                .$blockedUserIds
                .filter { $0.contains(currentUser.id) }
                .log(.debug, subsystems: .webRTC) { _ in "Current user was blocked. Will leave the call now." }
                .sinkTask(storeIn: disposableBag) { [weak self] _ in
                    guard let self else { return }
                    self
                        .webRTCCoordinator
                        .stateMachine
                        .transition(.blocked(self.webRTCCoordinator.stateMachine.currentStage.context))
                    // Blocked cleans the coordinator without Call.leave(),
                    // so reset the published profile or a later music set
                    // on this Call is a no-op.
                    await self.call?.microphone.resetAudioBitrateProfile()
                }
                .store(in: disposableBag, key: DisposableKey.currentUserBlocked.rawValue)
        }
    }

    private func observeSessionIDUpdates() async {
        webRTCClientSessionIDObserver = await webRTCCoordinator
            .stateAdapter
            .$sessionID
            .sinkTask(storeIn: disposableBag) { @MainActor [weak self] in self?.call?.state.sessionId = $0 }
    }

    private func observeStatsReporterUpdates() async {
        await webRTCCoordinator
            .stateAdapter
            .$statsAdapter
            .compactMap { $0 }
            .sink { [weak disposableBag, weak self] statsReporter in
                if let disposableBag {
                    statsReporter
                        .latestReportPublisher
                        .sinkTask(storeIn: disposableBag) { @MainActor [weak self] in self?.call?.state.statsReport = $0 }
                        .store(in: disposableBag)
                }
            }
            .store(in: disposableBag)
    }

    private func observeCallSettingsUpdates() async {
        await webRTCCoordinator
            .stateAdapter
            .$callSettings
            .removeDuplicates()
            // A task per value is unordered, and a stale value would
            // overwrite a newer one on the call state.
            .sinkTask(queue: callSettingsProcessingQueue) { @MainActor [weak self] in
                self?.call?.state.update(callSettings: $0)
            }
            .store(in: disposableBag)
    }

    private func observeSpeakingWhileMutedUpdates() async {
        await webRTCCoordinator
            .stateAdapter
            .$isSpeakingWhileMuted
            .removeDuplicates()
            .log(.debug) { "Speaking while muted updated to \($0)" }
            .sinkTask(storeIn: disposableBag) { @MainActor [weak self] in
                self?.call?.state.isSpeakingWhileMuted = $0
            }
            .store(in: disposableBag)
    }

    /// Applies SFU events that change call state, such as `liveEnded`.
    /// Rejoin and migration replace the adapter. `switchToLatest` follows
    /// that instance. Refresh keeps the adapter and its event relay.
    private func observeSFUEvents() async {
        await webRTCCoordinator
            .stateAdapter
            .$sfuAdapter
            .map { adapter in
                adapter?.publisher
                    ?? Empty<
                        Stream_Video_Sfu_Event_SfuEvent.OneOf_EventPayload,
                        Never
                    >()
                    .eraseToAnyPublisher()
            }
            .switchToLatest()
            .sinkTask(storeIn: disposableBag) { @MainActor [weak self] event in
                self?.call?.state.update(from: event)
            }
            .store(in: disposableBag)
    }

    /// Observes own capability changes that originate below the call state, such
    /// as the publishing rights the SFU grants or revokes mid-call, and applies
    /// them on the call state.
    ///
    /// Capability updates that flow the other way, from the call state down to
    /// the WebRTC layer, are skipped here because the value is already in sync.
    private func observeOwnCapabilitiesUpdates() async {
        await webRTCCoordinator
            .stateAdapter
            .$ownCapabilities
            .removeDuplicates()
            .log(.debug) { "OwnCapabilities updated to \($0)" }
            .sinkTask(storeIn: disposableBag) { @MainActor [weak self] value in
                guard
                    let state = self?.call?.state,
                    Set(state.ownCapabilities) != value
                else {
                    return
                }
                state.ownCapabilities = Array(value)
            }
            .store(in: disposableBag)
    }
}
