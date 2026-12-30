//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
import Foundation
import StreamWebRTC

/// An actor class that handles WebRTC state management and media tracks for a
/// video call. This class manages the connection setup, track handling, and
/// participants, including their media settings, capabilities, and track
/// updates.
actor WebRTCStateAdapter: ObservableObject, StreamAudioSessionAdapterDelegate, WebRTCPermissionsAdapterDelegate {

    typealias ParticipantsStorage = [String: CallParticipant]
    typealias ParticipantOperation = @Sendable (ParticipantsStorage) -> ParticipantsStorage

    /// Enum representing different types of media tracks.
    enum TrackEntry {
        case audio(id: String, track: RTCAudioTrack)
        case video(id: String, track: RTCVideoTrack)
        case screenShare(id: String, track: RTCVideoTrack)

        /// Returns the ID associated with the track entry.
        var id: String {
            switch self {
            case let .audio(id, _):
                return id
            case let .video(id, _):
                return id
            case let .screenShare(id, _):
                return id
            }
        }
    }

    @Injected(\.permissions) private var permissions
    @Injected(\.audioStore) private var audioStore

    // Properties for user, API key, call ID, video configuration, and factories.
    let unifiedSessionId: String = UUID().uuidString
    let user: User
    let apiKey: String
    let callCid: String
    let videoConfig: VideoConfig
    let peerConnectionFactory: PeerConnectionFactory
    let videoCaptureSessionProvider: VideoCaptureSessionProvider
    let screenShareSessionProvider: ScreenShareSessionProvider
    let audioSession: CallAudioSession
    /// Owns the shared audio session while the call plays HLS.
    let hlsAudioSession = HLSAudioSession()
    let trackStorage: WebRTCTrackStorage = .init()

    /// The latest non-empty session id observed during the call's lifetime.
    ///
    /// ``cleanUp()`` resets ``sessionID`` while the call is torn down, but
    /// consumers may need to refer to the session that just ended (e.g. user
    /// feedback is usually collected *after* the call has ended). This
    /// property retains the id for them.
    private(set) var lastSessionID: String

    /// Published properties that represent different parts of the WebRTC state.
    @Published private(set) var sessionID: String
    @Published private(set) var token: String = ""
    @Published private(set) var callSettings: CallSettings
    @Published private(set) var audioSettings: AudioSettings = .init()

    /// Published property to track video options and update them.
    @Published private(set) var videoOptions: VideoOptions = .init() {
        didSet { didUpdate(videoOptions: videoOptions) }
    }

    /// Published property to track publish options and update them.
    @Published private(set) var publishOptions: PublishOptions = .init() {
        didSet { didUpdate(publishOptions: publishOptions) }
    }

    @Published private(set) var connectOptions: ConnectOptions = .init(iceServers: [])
    @Published private(set) var ownCapabilities: Set<OwnCapability> = []

    @Published private(set) var sfuAdapter: SFUAdapter?
    @Published private(set) var publisher: RTCPeerConnectionCoordinator?
    @Published private(set) var subscriber: RTCPeerConnectionCoordinator?
    @Published private(set) var statsCollector: WebRTCStatsCollector?
    @Published private(set) var statsAdapter: WebRTCStatsAdapting?
    @Published private(set) var participants: ParticipantsStorage = [:]
    @Published private(set) var participantsCount: UInt32 = 0
    @Published private(set) var anonymousCount: UInt32 = 0
    @Published private(set) var participantPins: [PinInfo] = []
    @Published private(set) var incomingVideoQualitySettings: IncomingVideoQualitySettings = .none
    @Published private(set) var isTracingEnabled: Bool = false
    @Published private(set) var isSpeakingWhileMuted: Bool = false

    /// E2EE manager for this session.
    private(set) var e2eeManager: E2EEManager?

    private(set) var clientCapabilities: Set<ClientCapability> = [
        .subscriberVideoPause
    ]

    // Various private and internal properties.
    private(set) var initialCallSettings: CallSettings?

    private var videoFilter: VideoFilter?
    /// Requested capture/publish profile. The applicator is the source of
    /// truth so a failed apply cannot briefly publish the new value.
    /// Kept across reconnects; leave resets it through the applicator.
    var audioBitrateProfile: AudioBitrateProfile {
        audioBitrateProfileApplicator.profile
    }

    private nonisolated let audioBitrateProfileApplicator: AudioBitrateProfileApplicator

    private let rtcPeerConnectionCoordinatorFactory: RTCPeerConnectionCoordinatorProviding
    private let disposableBag = DisposableBag()
    private let peerConnectionsDisposableBag = DisposableBag()
    private nonisolated let publisherNegotiationSubject =
        PassthroughSubject<Bool, Never>()
    /// Holds temporary peer-connection trace subscriptions created before the
    /// stats adapter is available.
    private let pendingPeerConnectionTracesDisposableBag = DisposableBag()

    private let processingQueue = OperationQueue(maxConcurrentOperationCount: 1)
    private let callSettingsProcessingQueue = OperationQueue(maxConcurrentOperationCount: 1)
    /// Publishes WebRTC stage changes so permission prompts can wait until the
    /// coordinator has fully joined.
    private let stagePublisher: AnyPublisher<WebRTCCoordinator.StateMachine.Stage.ID, Never>
    /// Stores traces emitted before the stats adapter is ready to consume them.
    private var queuedTraces: ConsumableBucket<WebRTCTrace> = .init()
    /// Reports join-lifecycle client events for this call.
    private let clientEventReporter: ClientEventReporting
    /// Observes remote media tracks for first rendered frame events.
    private lazy var mediaFrameReporter = MediaFrameReporter(
        clientEventReporter: clientEventReporter
    )
    private lazy var permissionsAdapter: WebRTCPermissionsAdapter = .init(
        self,
        stagePublisher: stagePublisher,
        clientEventReporter: clientEventReporter
    )
    private var pendingDecryptors: [PendingDecryptor] = []

    /// A remote track that arrived before its participant was known.
    ///
    /// Decrypt needs the remote `userId` to select a key. Subscriber tracks
    /// can appear before the participant list includes that session, so the
    /// receiver is stored here and flushed from
    /// ``processEnqueuedOperation(_:functionName:fileName:lineNumber:)``
    /// once participants are updated.
    private struct PendingDecryptor {
        var lookupId: String
        var trackType: TrackType
        var receiver: RTCRtpReceiver
    }

    /// Initializes the WebRTC state adapter with user details and connection
    /// configurations.
    ///
    /// - Parameters:
    ///   - user: The user participating in the call.
    ///   - apiKey: The API key for authenticating WebRTC calls.
    ///   - callCid: The call identifier (callCid).
    ///   - videoConfig: Configuration for video settings.
    ///   - callSettings: Initial call media settings.
    ///   - clientEventReporter: Reports join-lifecycle client events.
    ///   - rtcPeerConnectionCoordinatorFactory: Factory for peer connection
    ///     creation.
    ///   - stagePublisher: Publishes WebRTC stage transitions for permission
    ///     handling.
    ///   - videoCaptureSessionProvider: Provides sessions for video capturing.
    ///   - screenShareSessionProvider: Provides sessions for screen sharing.
    init(
        user: User,
        apiKey: String,
        callCid: String,
        videoConfig: VideoConfig,
        callSettings: CallSettings,
        clientEventReporter: ClientEventReporting,
        rtcPeerConnectionCoordinatorFactory: RTCPeerConnectionCoordinatorProviding,
        stagePublisher: AnyPublisher<WebRTCCoordinator.StateMachine.Stage.ID, Never>,
        videoCaptureSessionProvider: VideoCaptureSessionProvider = .init(),
        screenShareSessionProvider: ScreenShareSessionProvider = .init()
    ) {
        self.init(
            user: user,
            apiKey: apiKey,
            callCid: callCid,
            videoConfig: videoConfig,
            callSettings: callSettings,
            peerConnectionFactory: PeerConnectionFactory.build(
                audioProcessingModule: videoConfig.audioProcessingModule
            ),
            clientEventReporter: clientEventReporter,
            rtcPeerConnectionCoordinatorFactory: rtcPeerConnectionCoordinatorFactory,
            stagePublisher: stagePublisher,
            videoCaptureSessionProvider: videoCaptureSessionProvider,
            screenShareSessionProvider: screenShareSessionProvider
        )
    }

    /// Initializes the WebRTC state adapter with user details and connection
    /// configurations.
    ///
    /// - Parameters:
    ///   - user: The user participating in the call.
    ///   - apiKey: The API key for authenticating WebRTC calls.
    ///   - callCid: The call identifier (callCid).
    ///   - videoConfig: Configuration for video settings.
    ///   - peerConnectionFactory: Factory used to construct peer connections
    ///     and the audio session.
    ///   - callSettings: Initial call media settings.
    ///   - clientEventReporter: Reports join-lifecycle client events.
    ///   - rtcPeerConnectionCoordinatorFactory: Factory for peer connection
    ///     creation.
    ///   - stagePublisher: Publishes WebRTC stage transitions for permission
    ///     handling.
    ///   - videoCaptureSessionProvider: Provides sessions for video capturing.
    ///   - screenShareSessionProvider: Provides sessions for screen sharing.
    init(
        user: User,
        apiKey: String,
        callCid: String,
        videoConfig: VideoConfig,
        callSettings: CallSettings,
        peerConnectionFactory: PeerConnectionFactory,
        clientEventReporter: ClientEventReporting,
        rtcPeerConnectionCoordinatorFactory: RTCPeerConnectionCoordinatorProviding,
        stagePublisher: AnyPublisher<WebRTCCoordinator.StateMachine.Stage.ID, Never>,
        videoCaptureSessionProvider: VideoCaptureSessionProvider = .init(),
        screenShareSessionProvider: ScreenShareSessionProvider = .init()
    ) {
        self.user = user
        self.apiKey = apiKey
        self.callCid = callCid
        self.videoConfig = videoConfig
        let sessionID = UUID().uuidString
        self._sessionID = .init(initialValue: sessionID)
        self.lastSessionID = sessionID
        self._callSettings = .init(initialValue: callSettings)
        let peerConnectionFactory = peerConnectionFactory
        self.peerConnectionFactory = peerConnectionFactory
        self.clientEventReporter = clientEventReporter
        self.rtcPeerConnectionCoordinatorFactory = rtcPeerConnectionCoordinatorFactory
        self.videoCaptureSessionProvider = videoCaptureSessionProvider
        self.screenShareSessionProvider = screenShareSessionProvider
        self.audioSession = .init()
        self.stagePublisher = stagePublisher
        self.audioBitrateProfileApplicator = AudioBitrateProfileApplicator(
            audioSession: audioSession,
            audioProcessingModule: videoConfig.audioProcessingModule,
            audioDeviceModule: { [peerConnectionFactory] in
                peerConnectionFactory.audioDeviceModule
            }
        )
        // In-app screenshare audio suspends the live filter; music still
        // wins if both are active.
        screenShareSessionProvider.audioFilterGate = {
            [audioBitrateProfileApplicator] isActive in
            audioBitrateProfileApplicator.setScreenShareActive(isActive)
        }

        peerConnectionFactory
            .setFrameBufferPolicy(
                InjectedValues[\.videoRenderingOptions].bufferPolicy
            )

        log.debug(
            "Active videoRenderingOptions: \(InjectedValues[\.videoRenderingOptions])",
            subsystems: .webRTC
        )

        Task { [weak self] in
            _ = await self?.permissionsAdapter
            await self?.configureBatteryObservation()
        }
    }

    /// Sets the session ID.
    func set(sessionID value: String) {
        self.sessionID = value
        /// The empty value set during ``cleanUp()`` is skipped on purpose, so
        /// that ``lastSessionID`` keeps pointing to the session that ended.
        if !value.isEmpty {
            lastSessionID = value
        }
    }

    /// Sets the call settings.
    private func set(
        callSettings value: CallSettings,
        file: StaticString = #file,
        function: StaticString = #function,
        line: UInt = #line
    ) { self.callSettings = value }

    /// Sets the initial call settings.
    func set(initialCallSettings value: CallSettings?) { self.initialCallSettings = value }

    /// Sets the audio settings.
    func set(audioSettings value: AudioSettings) { self.audioSettings = value }

    /// Sets the video options.
    func set(videoOptions value: VideoOptions) { self.videoOptions = value }

    /// Sets the publish options.
    func set(publishOptions value: PublishOptions) { self.publishOptions = value }

    /// Sets the connection options.
    func set(connectOptions value: ConnectOptions) { self.connectOptions = value }

    /// Sets the own capabilities of the current user.
    private func set(ownCapabilities value: Set<OwnCapability>) { self.ownCapabilities = value }

    /// Sets the WebRTC stats reporter and drains traces collected before it was
    /// available.
    ///
    /// Peer connections can emit traceable events while they are being created
    /// and before `JoinedStage` installs the stats adapter. Those events are
    /// stored in `queuedTraces`; once a stats adapter is provided, the queued
    /// traces are transferred to it and the temporary peer-connection observers
    /// are removed so normal stats-adapter tracing can take over.
    func set(statsAdapter value: WebRTCStatsAdapting?) {
        self.statsAdapter = value
        value?.consume(queuedTraces)
        if value != nil {
            pendingPeerConnectionTracesDisposableBag.removeAll()
        }
    }

    /// `settings.backstage.enabled` for the current call.
    /// Stored here so a stage reads the latest value. `Context` is a struct
    /// and would keep the value from the last transition.
    private(set) var isBackstageEnabled = false

    /// Sets whether backstage is enabled for the current call.
    func set(isBackstageEnabled value: Bool) {
        isBackstageEnabled = value
    }

    /// Sets the SFU (Selective Forwarding Unit) adapter and updates the stats
    /// reporter.
    func set(sfuAdapter value: SFUAdapter?) {
        self.sfuAdapter = value
        statsAdapter?.sfuAdapter = value
    }

    /// Resets client-event details for media-related reporters.
    ///
    /// - Parameter value: Details attached to the next media events.
    func set(clientEventDetails value: ClientEventStageDetails) async {
        permissionsAdapter.set(
            clientEventDetails: value,
            callSettings: callSettings
        )
        await mediaFrameReporter.reset(details: value)
    }

    /// Sets the number of participants in the call.
    func set(participantsCount value: UInt32) { self.participantsCount = value }

    /// Sets the anonymous participant count.
    func set(anonymousCount value: UInt32) { self.anonymousCount = value }

    /// Sets the participant pins.
    func set(participantPins value: [PinInfo]) { self.participantPins = value }

    /// Sets the token for the session.
    func set(token value: String) { self.token = value }

    /// Sets the video filter and applies it to the publisher.
    func set(videoFilter value: VideoFilter?) {
        videoFilter = value
        publisher?.setVideoFilter(value)
    }

    /// Sets the manual trackSize that will be used when updating subscriptions with the SFU.
    func set(incomingVideoQualitySettings value: IncomingVideoQualitySettings) {
        self.incomingVideoQualitySettings = value
    }

    func set(isTracingEnabled value: Bool) {
        self.isTracingEnabled = value
        statsAdapter?.isTracingEnabled = value
    }

    func set(isSpeakingWhileMuted value: Bool) {
        self.isSpeakingWhileMuted = value
    }

    func set(audioSessionPolicy: AudioSessionPolicy) {
        audioSession.didUpdatePolicy(
            audioSessionPolicy,
            callSettings: callSettings,
            ownCapabilities: ownCapabilities
        )
    }

    /// Applies an in-call audio bitrate/processing profile.
    ///
    /// The applicator stores the profile. On throw, session + ADM + stored
    /// profile have already been rolled back there; this method does not
    /// keep a second copy to rewind.
    func setAudioBitrateProfile(_ profile: AudioBitrateProfile) async throws {
        try await applyAudioBitrateProfile(profile, context: .setProfile)
    }

    /// Applies an audio filter, or stashes it while music or screenshare
    /// is suppressing live processing.
    nonisolated func setAudioFilter(_ audioFilter: AudioFilter?) {
        audioBitrateProfileApplicator.setAudioFilter(audioFilter)
    }

    /// Filter last requested by `Call.setAudioFilter`, including while
    /// music or screenshare stash live output.
    nonisolated var requestedAudioFilter: AudioFilter? {
        audioBitrateProfileApplicator.requestedAudioFilter
    }

    /// Forwards the publisher's negotiation outcomes: `true` when the SFU
    /// accepts one and `false` when it rejects one.
    ///
    /// It outlives the peer connections, so a subscriber stays attached
    /// across rejoins.
    nonisolated var publisherNegotiationPublisher: AnyPublisher<Bool, Never> {
        publisherNegotiationSubject.eraseToAnyPublisher()
    }

    // MARK: - Client Capabilities

    func enableClientCapabilities(_ capabilities: Set<ClientCapability>) {
        self.clientCapabilities = self.clientCapabilities.union(capabilities)
    }

    func disableClientCapabilities(_ capabilities: Set<ClientCapability>) {
        self.clientCapabilities = self.clientCapabilities.subtracting(capabilities)
    }

    // MARK: - E2EE

    /// Stores the E2EE manager used on the next peer-connection setup.
    ///
    /// Must run before ``configurePeerConnections()``. That method attaches
    /// the manager to publisher and subscriber via
    /// ``RTCPeerConnectionCoordinator/attachE2EE(_:)``.
    ///
    /// Kept across ``cleanUpForReconnection()`` so rebuilt peer connections
    /// stay encrypted.
    ///
    /// - Parameter manager: The encryption manager to attach, or `nil`
    ///   to clear it before join.
    /// - Throws: If publisher or subscriber already exist. Those PCs were
    ///   built without an encryptor; adopting a manager now would leave the
    ///   live session half-encrypted.
    func setE2EEManager(_ manager: E2EEManager?) throws {
        if publisher != nil || subscriber != nil {
            throw ClientError("setE2EEManager must be called before join()")
        }
        e2eeManager = manager
    }

    // MARK: - Session Management

    /// Refreshes the session by setting a new session ID.
    func refreshSession() {
        set(sessionID: UUID().uuidString)
    }

    /// Creates the session's transports before audio capture starts.
    ///
    /// Transport creation is separate from media setup so joins can register
    /// audio callbacks before activation while media still waits for readiness.
    func makePeerConnections() throws -> (
        publisher: StreamRTCPeerConnection,
        subscriber: StreamRTCPeerConnection
    ) {
        (
            publisher: try StreamRTCPeerConnection(
                peerConnectionFactory,
                configuration: connectOptions.rtcConfiguration
            ),
            subscriber: try StreamRTCPeerConnection(
                peerConnectionFactory,
                configuration: connectOptions.rtcConfiguration
            )
        )
    }

    /// Configures media on prepared transports, creating them if needed.
    ///
    /// Joins reuse the prepared connections to avoid registering a replacement
    /// audio transport after capture starts.
    ///
    /// - Throws: An error if the SFU adapter or connection setup is unavailable.
    func configurePeerConnections(
        peerConnections: (
            publisher: StreamRTCPeerConnection,
            subscriber: StreamRTCPeerConnection
        )? = nil
    ) async throws {
        guard let sfuAdapter = sfuAdapter else {
            throw ClientError("SFUAdapter hasn't been created.")
        }
        let peerConnections = try peerConnections ?? makePeerConnections()

        log.debug(
            """
            Setting up PeerConnections with
            sessionId: \(sessionID)
            sfuAdapter: \(sfuAdapter.hostname)
            callSettings
                audioOn: \(callSettings.audioOn)
                videoOn: \(callSettings.videoOn)
                cameraPosition: \(callSettings.cameraPosition)
            """,
            subsystems: .webRTC
        )

        let publisher = rtcPeerConnectionCoordinatorFactory.buildCoordinator(
            sessionId: sessionID,
            peerType: .publisher,
            peerConnection: peerConnections.publisher,
            peerConnectionFactory: peerConnectionFactory,
            videoOptions: videoOptions,
            videoConfig: videoConfig,
            callSettings: callSettings,
            audioSettings: audioSettings,
            publishOptions: publishOptions,
            sfuAdapter: sfuAdapter,
            videoCaptureSessionProvider: videoCaptureSessionProvider,
            screenShareSessionProvider: screenShareSessionProvider,
            clientCapabilities: clientCapabilities,
            audioDeviceModule: peerConnectionFactory.audioDeviceModule
        )
        /// Encrypt local tracks added after `setUp`. Must run before
        /// ``RTCPeerConnectionCoordinator/setUp(with:ownCapabilities:)``.
        publisher.attachE2EE(e2eeManager)
        // Forward synchronously, so the order of the outcomes is kept.
        publisher
            .publisherNegotiationPublisher
            .sink { [weak self] in self?.publisherNegotiationSubject.send($0) }
            .store(in: peerConnectionsDisposableBag)

        trace(
            .init(
                peerType: .publisher,
                event: StreamRTCPeerConnection.CreatedEvent(
                    configuration: connectOptions.rtcConfiguration,
                    hostname: sfuAdapter.host
                )
            )
        )

        let subscriber = rtcPeerConnectionCoordinatorFactory.buildCoordinator(
            sessionId: sessionID,
            peerType: .subscriber,
            peerConnection: peerConnections.subscriber,
            peerConnectionFactory: peerConnectionFactory,
            videoOptions: videoOptions,
            videoConfig: videoConfig,
            callSettings: callSettings,
            audioSettings: audioSettings,
            publishOptions: publishOptions,
            sfuAdapter: sfuAdapter,
            videoCaptureSessionProvider: videoCaptureSessionProvider,
            screenShareSessionProvider: screenShareSessionProvider,
            clientCapabilities: clientCapabilities,
            audioDeviceModule: peerConnectionFactory.audioDeviceModule
        )
        /// Decrypt remote tracks as they arrive. Must run before `setUp`.
        subscriber.attachE2EE(e2eeManager)

        trace(
            .init(
                peerType: .subscriber,
                event: StreamRTCPeerConnection.CreatedEvent(
                    configuration: connectOptions.rtcConfiguration,
                    hostname: sfuAdapter.host
                )
            )
        )

        if let statsAdapter {
            statsAdapter.publisher = publisher
            statsAdapter.subscriber = subscriber
        } else {
            observePendingPeerConnectionTraces(
                for: .publisher,
                peerConnection: publisher
            )
            observePendingPeerConnectionTraces(
                for: .subscriber,
                peerConnection: subscriber
            )
        }

        publisher
            .trackPublisher
            .log(.debug, subsystems: .peerConnectionPublisher)
            .sinkTask(on: self, storeIn: disposableBag, handler: { executor, event in
                await executor.peerConnectionReceivedTrackEvent(.publisher, event: event)
            })
            .store(in: peerConnectionsDisposableBag)

        subscriber
            .trackPublisher
            .log(.debug, subsystems: .peerConnectionSubscriber)
            .sinkTask(on: self, storeIn: disposableBag, handler: { executor, event in
                await executor.peerConnectionReceivedTrackEvent(.subscriber, event: event)
            })
            .store(in: peerConnectionsDisposableBag)

        /// We setUp and restoreScreenSharing on  the publisher in order to prepare all required tracks
        /// for publication. In that way, negotiation will wait until ``completeSetUp`` has been called.
        /// Then, with all the tracks prepared, will continue the negotiation flow.
        try await publisher.setUp(
            with: callSettings,
            ownCapabilities: Array(
                ownCapabilities
            )
        )
        self.publisher = publisher
        try await restoreScreenSharing()
        publisher.setVideoFilter(videoFilter)
        publisher.completeSetUp()
        // Rebind: new senders need the live bitrate even if music is
        // already on. Session is re-asserted; VP no-ops if unchanged.
        // Do not skip subscriber setup if session/ADM rebind throws;
        // the applicator rolls the profile back.
        do {
            try await applyAudioBitrateProfile(
                audioBitrateProfile,
                context: .rebind
            )
        } catch {
            log.error(error, subsystems: .webRTC)
        }

        try await subscriber.setUp(
            with: callSettings,
            ownCapabilities: Array(
                ownCapabilities
            )
        )
        self.subscriber = subscriber
        subscriber.completeSetUp()
    }

    /// Cleans up the WebRTC session by closing connections and resetting
    /// states.
    ///
    /// Pending decryptors are dropped because their `RTCRtpReceiver`s die
    /// with the peer connections.
    func cleanUp() async {
        screenShareSessionProvider.activeSession = nil
        videoCaptureSessionProvider.activeSession = nil
        pendingPeerConnectionTracesDisposableBag.removeAll()
        peerConnectionsDisposableBag.removeAll()
        disposableBag.removeAll()
        // Restore VP/APM before deactivating so the next never-music
        // call does not inherit a music session.
        await resetAudioBitrateProfile()
        await audioSession.deactivate()
        await hlsAudioSession.deactivate()
        await publisher?.close()
        await subscriber?.close()
        self.publisher = nil
        self.subscriber = nil
        pendingDecryptors.removeAll()
        await sfuAdapter?.disconnect()
        enqueue { _ in [:] }
        set(sfuAdapter: nil)
        self.statsAdapter = nil
        set(token: "")
        set(sessionID: "")
        set(ownCapabilities: [])
        set(participantsCount: 0)
        set(anonymousCount: 0)
        set(participantPins: [])
        set(isSpeakingWhileMuted: false)
        await set(clientEventDetails: .init())
        trackStorage.removeAll()
        permissionsAdapter.cleanUp()
    }

    /// Cleans up the session for reconnection, clearing adapters and tracks.
    ///
    /// Pending decryptors are dropped with the old peer connections.
    /// ``e2eeManager`` is **kept** so the rebuilt PCs still encrypt/decrypt.
    func cleanUpForReconnection() async {
        set(
            participants: participants
                /// We remove the existing user in order to avoid showing a stale video tile
                /// in the Call.
                .filter { $0.key != sessionID }
                .reduce(into: ParticipantsStorage()) {
                    $0[$1.key] = $1
                        .value
                        .withUpdated(audioTrack: nil)
                        .withUpdated(track: nil)
                        .withUpdated(screensharingTrack: nil)
                }
        )

        peerConnectionsDisposableBag.removeAll()
        pendingPeerConnectionTracesDisposableBag.removeAll()
        disposableBag.removeAll()
        // Rejoin and migration replace peers within the same call. Keep its
        // audio ownership and activation: CallKit may not activate again.
        // configureAudioSession rebinds audio to the replacement peers and
        // respects actual CallKit deactivation. Only cleanUp releases audio
        // when the call ends.
        await publisher?.prepareForClosing()
        await subscriber?.prepareForClosing()
        publisher = nil
        subscriber = nil
        pendingDecryptors.removeAll()
        set(sfuAdapter: nil)
        set(statsAdapter: nil)
        set(token: "")
        set(isSpeakingWhileMuted: false)
        trackStorage.removeAll()
        await mediaFrameReporter.removeAllTracks()

        /// We set the initialCallSettings to the last activated CallSettings, in order to maintain the state
        /// during reconnects.
        initialCallSettings = callSettings
    }

    /// Restores screen sharing if an active session exists.
    ///
    /// Restores app audio capture when the active session requests it.
    ///
    /// - Throws: Throws an error if the screen sharing session cannot be
    ///   restored.
    func restoreScreenSharing() async throws {
        guard let activeSession = screenShareSessionProvider.activeSession else {
            return
        }
        try await publisher?.beginScreenSharing(
            of: activeSession.screenSharingType,
            ownCapabilities: Array(ownCapabilities),
            includeAudio: activeSession.includeAudio
        )
    }

    // MARK: - Track Management

    /// Adds a track for the given participant ID and observes remote frames.
    ///
    /// - Parameters:
    ///   - track: The media stream track to add.
    ///   - type: The type of track (audio, video, screenshare).
    ///   - id: The participant ID associated with the track.
    func didAddTrack(
        _ track: RTCMediaStreamTrack,
        type: TrackType,
        for id: String
    ) async {
        trackStorage.addTrack(track, type: type, for: id)
        if id != sessionID {
            await mediaFrameReporter.add(track, type: type)
        }
        enqueue { $0 }
    }

    /// Removes a track for the given participant ID and stops frame observation.
    ///
    /// - Parameters:
    ///   - id: The participant ID whose track should be removed.
    ///   - type: The type of track (audio, video, screenshare) or `nil` to remove all.
    func didRemoveTrack(for id: String, type: TrackType? = nil) async {
        let removedTracks = tracks(for: id, type: type)
        trackStorage.removeTrack(for: id, type: type)
        for removedTrack in removedTracks {
            await mediaFrameReporter.remove(removedTrack.track, type: removedTrack.type)
        }

        enqueue { $0 }
    }

    /// Retrieves a track by (trackLookUpPrefix or sessionId) and track type.
    ///
    /// - Parameters:
    ///   - participant: The participant for which we want to fetch the track.
    ///   - trackType: The type of track (audio, video, screenshare).
    /// - Returns: The associated media stream track, or `nil` if not found.
    func track(
        for participant: CallParticipant,
        of trackType: TrackType
    ) -> RTCMediaStreamTrack? {
        if let trackLookupPrefix = participant.trackLookupPrefix {
            return trackStorage.track(
                for: trackLookupPrefix,
                of: trackType
            ) ?? trackStorage.track(for: participant.sessionId, of: trackType)
        } else {
            return trackStorage.track(for: participant.sessionId, of: trackType)
        }
    }

    /// Retrieves a track by lookup and track type.
    ///
    /// - Parameters:
    ///   - lookup: The participant trackLookUpPrefix or sessionId for which we want to fetch the track.
    ///   - trackType: The type of track (audio, video, screenshare).
    /// - Returns: The associated media stream track, or `nil` if not found.
    func track(
        for lookup: String,
        of trackType: TrackType
    ) -> RTCMediaStreamTrack? {
        trackStorage.track(for: lookup, of: trackType)
    }

    /// Returns tracks that will be removed from storage.
    ///
    /// - Parameters:
    ///   - lookup: Participant lookup prefix or session ID.
    ///   - type: Specific media type to remove, or `nil` for all media.
    /// - Returns: Tracks currently stored for the requested lookup and type.
    private func tracks(
        for lookup: String,
        type: TrackType?
    ) -> [(type: TrackType, track: RTCMediaStreamTrack)] {
        let types = type.map { [$0] } ?? [.audio, .video, .screenshare]
        return types.compactMap { type in
            trackStorage.track(for: lookup, of: type).map { (type, $0) }
        }
    }

    // MARK: - Participant Operations

    /// Enqueues a participant operation to be executed asynchronously but in serial order for the actor.
    /// - Parameters:
    ///   - operation: The participant operation to perform.
    ///   - functionName: The name of the calling function. Defaults to the current function name.
    ///   - fileName: The name of the file where the function is called. Defaults to the current file name.
    ///   - lineNumber: The line number where the function is called. Defaults to the current line number.
    func enqueue(
        _ operation: @escaping ParticipantOperation,
        functionName: StaticString = #function,
        fileName: StaticString = #fileID,
        lineNumber: UInt = #line
    ) {
        processingQueue.addTaskOperation { [weak self] in
            await self?.processEnqueuedOperation(
                operation,
                functionName: functionName,
                fileName: fileName,
                lineNumber: lineNumber
            )
        }
    }

    func enqueueCallSettings(
        functionName: StaticString = #function,
        fileName: StaticString = #fileID,
        lineNumber: UInt = #line,
        _ operation: @Sendable @escaping (CallSettings) -> CallSettings
    ) {
        callSettingsProcessingQueue.addTaskOperation { [weak self] in
            guard
                let self
            else {
                return
            }

            let currentCallSettings = await callSettings
            let newCallSettings = operation(currentCallSettings)
            let updatedCallSettings = await permissionsAdapter
                .willSet(callSettings: newCallSettings)

            guard
                updatedCallSettings != currentCallSettings
            else {
                return
            }

            /// Prevents local media from being enabled when the user has already
            /// lost the relevant permissions. This keeps actor state aligned with
            /// server-side capabilities for audio-room moderation flows.
            let ownCapabilities = await self.ownCapabilities
            guard
                ownCapabilities.allows(callSettings: updatedCallSettings)
            else {
                log.warning(
                    "Unable to update callSettings:\(updatedCallSettings) due to missing capabilities:\(ownCapabilities)",
                    subsystems: .webRTC,
                    functionName: functionName,
                    fileName: fileName,
                    lineNumber: lineNumber
                )
                return
            }

            await set(callSettings: updatedCallSettings)
            log.debug(
                "CallSettings updated \(currentCallSettings) -> \(updatedCallSettings)",
                subsystems: .webRTC,
                functionName: functionName,
                fileName: fileName,
                lineNumber: lineNumber
            )

            guard
                let publisher = await self.publisher
            else {
                return
            }

            try await publisher.didUpdateCallSettings(updatedCallSettings)

            if updatedCallSettings.cameraPosition != currentCallSettings.cameraPosition {
                try await publisher.didUpdateCameraPosition(
                    updatedCallSettings.cameraPosition == .back ? .back : .front
                )
            }

            log.debug(
                "Publisher callSettings updated: \(updatedCallSettings).",
                subsystems: .webRTC,
                functionName: functionName,
                fileName: fileName,
                lineNumber: lineNumber
            )
        }
    }

    /// Enqueues an own capabilities update that is applied on the actor’s
    /// serial queue.
    ///
    /// The provided closure returns the new capability set. The updated set is
    /// propagated to media adapters, updates call settings when needed, and
    /// stops active screen sharing when the screenshare capability is removed.
    func enqueueOwnCapabilities(
        functionName: StaticString = #function,
        fileName: StaticString = #fileID,
        lineNumber: UInt = #line,
        _ operation: @Sendable @escaping () -> Set<OwnCapability>
    ) async {
        await apply(
            ownCapabilities: operation(),
            functionName: functionName,
            fileName: fileName,
            lineNumber: lineNumber
        )
    }

    /// Enqueues an own capabilities update derived from the current set.
    ///
    /// Use this variant when the new capabilities depend on the existing ones,
    /// such as when the SFU grants or revokes individual publishing rights. The
    /// current set is read and replaced without suspension, so concurrent
    /// updates cannot interleave.
    ///
    /// - Parameter operation: Receives the current capabilities and returns the
    ///   new ones.
    func enqueueOwnCapabilities(
        functionName: StaticString = #function,
        fileName: StaticString = #fileID,
        lineNumber: UInt = #line,
        _ operation: @Sendable @escaping (Set<OwnCapability>) -> Set<OwnCapability>
    ) async {
        await apply(
            ownCapabilities: operation(ownCapabilities),
            functionName: functionName,
            fileName: fileName,
            lineNumber: lineNumber
        )
    }

    /// Applies a new own capabilities set and propagates the side effects.
    ///
    /// The set is stored, forwarded to the publisher, used to turn off audio or
    /// video when the matching capability is missing and stops an active
    /// screen sharing session when the screenshare capability is removed.
    private func apply(
        ownCapabilities newValue: Set<OwnCapability>,
        functionName: StaticString,
        fileName: StaticString,
        lineNumber: UInt
    ) async {
        set(ownCapabilities: newValue)

        publisher?.didUpdateOwnCapabilities(newValue)

        enqueueCallSettings(
            functionName: functionName,
            fileName: fileName,
            lineNumber: lineNumber
        ) { [newValue] callSettings in
            var updatedCallSettings = callSettings

            if !newValue.contains(.sendAudio), callSettings.audioOn {
                updatedCallSettings = updatedCallSettings
                    .withUpdatedAudioState(false)
            }

            if !newValue.contains(.sendVideo), callSettings.videoOn {
                updatedCallSettings = updatedCallSettings
                    .withUpdatedVideoState(false)
            }

            return updatedCallSettings
        }

        if !newValue.contains(.screenshare), screenShareSessionProvider.activeSession != nil {
            do {
                try await publisher?.stopScreenSharing()
            } catch {
                log.error(error, subsystems: .webRTC)
            }
        }
    }

    func trace(_ trace: WebRTCTrace) {
        if let statsAdapter {
            statsAdapter.trace(trace)
        } else {
            queuedTraces.append(trace)
        }
    }

    /// Observes peer-connection events until the stats adapter is installed.
    ///
    /// This prevents early publisher/subscriber events, such as `createOffer`
    /// or ICE state changes, from being lost during join setup. The subscription
    /// is temporary and is cancelled as soon as a non-nil stats adapter is set.
    private func observePendingPeerConnectionTraces(
        for peerType: PeerConnectionType,
        peerConnection: RTCPeerConnectionCoordinator
    ) {
        let queuedTraces = self.queuedTraces
        peerConnection
            .eventPublisher
            .map { WebRTCTrace(peerType: peerType, event: $0) }
            .log(.debug, subsystems: .webRTC) {
                "Trace tag:\($0.tag) create for id:\($0.id) at timestamp:\($0.timestamp)."
            }
            .sink { queuedTraces.append($0) }
            .store(in: pendingPeerConnectionTracesDisposableBag)
    }

    private func processEnqueuedOperation(
        _ operation: @escaping ParticipantOperation,
        functionName: StaticString = #function,
        fileName: StaticString = #fileID,
        lineNumber: UInt = #line
    ) {
        /// Retrieves the current participants.
        let current = participants
        /// Applies the operation to get the next state of participants.
        let next = operation(current)
        /// Assigns media tracks to the participants.
        let updated = assignTracks(on: next)
        /// Sends the updated participants to observers while helping publishing streamlined updates.
        set(participants: updated)
        /// Participant ids may now resolve user ids for tracks that arrived
        /// earlier; attach any decryptors that were waiting.
        flushPendingDecryptors()

        /// Logs the completion of the participant operation.
        log.debug(
            "Participant operation completed. Participants count:\(updated.count).",
            functionName: functionName,
            fileName: fileName,
            lineNumber: lineNumber
        )
    }

    /// Assigns media tracks to participants based on their media type.
    /// - Parameter participants: The storage containing participant information.
    /// - Returns: An updated participants storage with assigned tracks.
    func assignTracks(
        on participants: ParticipantsStorage
    ) -> ParticipantsStorage {
        /// Reduces the participants to a new storage with updated tracks.
        participants.reduce(into: ParticipantsStorage()) { partialResult, entry in
            var newParticipant = entry
                .value
                /// Updates the participant with an audio track if available.
                .withUpdated(audioTrack: track(for: entry.value, of: .audio) as? RTCAudioTrack)
                /// Updates the participant with a video track if available.
                .withUpdated(track: track(for: entry.value, of: .video) as? RTCVideoTrack)
                /// Updates the participant with a screensharing track if available.
                .withUpdated(screensharingTrack: track(for: entry.value, of: .screenshare) as? RTCVideoTrack)

            /// For participants other than the local one, we check if the incomingVideoQualitySettings
            /// provide additional limits.
            if
                newParticipant.sessionId != sessionID,
                incomingVideoQualitySettings.isVideoDisabled(for: entry.value.sessionId) {
                newParticipant = newParticipant.withUpdated(track: nil)
            }

            partialResult[entry.key] = newParticipant
        }
    }

    func updateCallSettings(
        from event: Stream_Video_Sfu_Event_TrackUnpublished
    ) {
        guard
            event.participant.sessionID == sessionID,
            // The SFU also echoes our own mute. It can arrive after we turned
            // the track on again, so applying it would turn the track off.
            event.cause != .userMuted,
            event.type == .audio || event.type == .video
        else {
            return
        }

        enqueueCallSettings { currentCallSettings in
            let possibleNewCallSettings = {
                switch event.type {
                case .audio:
                    return currentCallSettings.withUpdatedAudioState(false)
                case .video:
                    return currentCallSettings.withUpdatedVideoState(false)
                default:
                    return currentCallSettings
                }
            }()
            return possibleNewCallSettings
        }
    }

    // MARK: - Private Helpers

    /// Handles track events when they are added or removed from peer connections.
    private func peerConnectionReceivedTrackEvent(
        _ peerConnectionType: PeerConnectionType,
        event: TrackEvent
    ) async {
        switch event {
        case let .added(id, trackType, track):
            await didAddTrack(track, type: trackType, for: id)
            if peerConnectionType == .subscriber {
                if let receiver = subscriber?.rtpReceiver(matching: track) {
                    attachDecryptor(
                        lookupId: id,
                        trackType: trackType,
                        receiver: receiver
                    )
                } else if e2eeManager != nil {
                    log.warning(
                        "E2EE decryptor skipped: no RTP receiver for trackId:\(track.trackId) lookupId:\(id) trackType:\(trackType).",
                        subsystems: .webRTC
                    )
                }
            }
        case let .removed(id, trackType, _):
            await didRemoveTrack(for: id, type: trackType)
        }
    }

    /// Attaches a decryptor to a subscriber receiver, or queues it until
    /// the remote participant is known.
    ///
    /// Decrypt needs the remote `userId` to select a key. If
    /// ``userId(for:)`` cannot resolve `lookupId` yet (the track arrived
    /// before the participant list), the receiver is stored in
    /// ``pendingDecryptors`` and retried from ``flushPendingDecryptors()``.
    ///
    /// - Parameters:
    ///   - lookupId: Session id or `trackLookupPrefix` for the remote track.
    ///   - trackType: Replay-window grouping for this track.
    ///   - receiver: The RTP receiver that owns the remote track.
    func attachDecryptor(
        lookupId: String,
        trackType: TrackType,
        receiver: RTCRtpReceiver
    ) {
        guard let manager = e2eeManager else { return }
        if let userId = userId(for: lookupId) {
            do {
                try manager.decrypt(receiver, userId: userId, trackType: trackType)
                log.debug(
                    "E2EE decryptor attached for userId:\(userId) trackType:\(trackType).",
                    subsystems: .webRTC
                )
            } catch {
                log.error(error, subsystems: .webRTC)
            }
        } else {
            pendingDecryptors.removeAll {
                $0.lookupId == lookupId && $0.trackType == trackType
            }
            pendingDecryptors.append(
                .init(lookupId: lookupId, trackType: trackType, receiver: receiver)
            )
        }
    }

    /// Retries decryptors that were waiting for a participant `userId`.
    ///
    /// Called after every participant-storage update. Items that still
    /// cannot resolve a user are re-queued by ``attachDecryptor(lookupId:trackType:receiver:)``.
    private func flushPendingDecryptors() {
        guard e2eeManager != nil, !pendingDecryptors.isEmpty else { return }
        let pending = pendingDecryptors
        pendingDecryptors.removeAll()
        for item in pending {
            attachDecryptor(
                lookupId: item.lookupId,
                trackType: item.trackType,
                receiver: item.receiver
            )
        }
    }

    /// Resolves a remote track lookup to the participant's user id.
    ///
    /// Matches `sessionId` first, then a non-empty `trackLookupPrefix`.
    private func userId(for lookupId: String) -> String? {
        participants.values.first { participant in
            if participant.sessionId == lookupId {
                return true
            }
            if let prefix = participant.trackLookupPrefix, !prefix.isEmpty, prefix == lookupId {
                return true
            }
            return false
        }?.user.id
    }

    /// Updates the video options and notifies the publisher and subscriber.
    private func didUpdate(videoOptions: VideoOptions) {
        publisher?.videoOptions = videoOptions
        subscriber?.videoOptions = videoOptions
    }

    /// Updates the publish options and notifies the publisher.
    private func didUpdate(publishOptions: PublishOptions) {
        publisher?.publishOptions = publishOptions
    }

    /// Restores voice processing and software NS/HPF after music. No-op
    /// when this session never left ``.voiceStandard``. Cannot restick
    /// music if ADM restore throws.
    private func resetAudioBitrateProfile() async {
        audioBitrateProfileApplicator.discardStashedAudioFilter()
        await audioBitrateProfileApplicator.resetToVoice(
            callSettings: callSettings,
            ownCapabilities: ownCapabilities
        )
    }

    private func applyAudioBitrateProfile(
        _ profile: AudioBitrateProfile,
        context: AudioBitrateApplyContext
    ) async throws {
        try await audioBitrateProfileApplicator.apply(
            profile: profile,
            callSettings: callSettings,
            ownCapabilities: ownCapabilities,
            publisher: publisher,
            context: context
        )
    }

    // MARK: Participant Operations

    /// Updates the current participants and logs those with video tracks.
    /// - Parameter participants: The storage containing participant information.
    private func set(participants: ParticipantsStorage) {
        /// Updates the local participants storage.
        self.participants = participants

        /// Filters participants who have audio tracks.
        let participantsWithAudioTracks = participants
            .filter { $0.value.audioTrack != nil }
            .map(\.value.name)
            .sorted()
            .joined(separator: ",")

        /// Filters participants who have video tracks.
        let participantsWithVideoTracks = participants
            .filter { $0.value.track != nil }
            .map(\.value.name)
            .sorted()
            .joined(separator: ",")

        var logMessage = "\(participants.count) total participants."

        switch (participantsWithAudioTracks.isEmpty, participantsWithVideoTracks.isEmpty) {
        case (true, true):
            logMessage += " No participant has video or audio tracks."

        case (true, false):
            logMessage += " \(participantsWithVideoTracks) have video track assigned."

        case (false, true):
            logMessage += " \(participantsWithAudioTracks) have audio track assigned."

        case (false, false):
            logMessage += " \(participantsWithAudioTracks) have audio track assigned."
            logMessage += " \(participantsWithVideoTracks) have video track assigned."
        }

        log.debug(logMessage, subsystems: .webRTC)
    }

    func configureAudioSession(source: JoinSource?) async throws {
        let sourceIsCallKit = {
            guard
                let source,
                case .callKit = source
            else {
                return false
            }
            return true
        }()

        // Rejoin can run only after this session has activated.
        // Owning an already active store is not activation.
        let activeIdentifier = audioStore.state.activeSessionIdentifier
        let callKitSessionAlreadyActive = sourceIsCallKit
            && audioSession.didPerformActivation
            && audioStore.state.isActive
            && activeIdentifier == audioSession.identifier
        // This session already activated, then another call took the
        // store. Leave that call's module in place.
        let otherCallOwnsActiveStore = sourceIsCallKit
            && audioSession.didPerformActivation
            && audioStore.state.isActive
            && !activeIdentifier.isEmpty
            && activeIdentifier != audioSession.identifier
        let isAudioEngineAvailable = peerConnectionFactory
            .audioEngineAvailabilityOverride
            ?? (!sourceIsCallKit || callKitSessionAlreadyActive)
        try peerConnectionFactory.audioDeviceModule
            .setEngineAvailability(isAudioEngineAvailable)

        if !otherCallOwnsActiveStore {
            // A call that starts while HLS plays needs the call category
            // before it takes the store, and before CallKit activates it.
            await audioSession.prepareToTakeOver()
            try await audioStore.dispatch(
                [
                    // Claim ownership before installing the ADM so any late
                    // teardown from a previous call becomes a no-op. Both
                    // actions run in the same batch on the store's serial
                    // processing queue, so no other dispatch can interleave
                    // between them. That makes the ADM install implicitly
                    // ownership-safe and removes the need to wrap it in a
                    // `.conditioned(...)` action.
                    .setActiveSessionIdentifier(audioSession.identifier),
                    .setAudioDeviceModule(peerConnectionFactory.audioDeviceModule)
                ]
            ).result()
        }

        audioSession.activate(
            callSettingsPublisher: $callSettings.removeDuplicates().eraseToAnyPublisher(),
            ownCapabilitiesPublisher: $ownCapabilities.removeDuplicates().eraseToAnyPublisher(),
            delegate: self,
            statsAdapter: statsAdapter,
            /// When joining from CallKit we configure the session here but
            /// never activate it ourselves. CallKit activates the session
            /// after the answer action is fulfilled, and that activation
            /// wakes the deferred `CallAudioSession` work. Activating
            /// locally as well would race CallKit's ownership of the session.
            shouldSetActive: !sourceIsCallKit
        )
    }

    private func configureBatteryObservation() {
        // Observe battery to attach traces when needed
        let battery = BatteryStore.currentValue
        Publishers
            .CombineLatest(
                battery.publisher(\.level).removeDuplicates().eraseToAnyPublisher(),
                battery.publisher(\.state).removeDuplicates().eraseToAnyPublisher()
            )
            .compactMap { [weak battery] _ in battery }
            .sinkTask(on: self, storeIn: disposableBag, handler: { actor, battery in
                await actor.trace(.init(battery))
            })
            .store(in: disposableBag)
    }

    // MARK: - AudioSessionDelegate

    nonisolated func audioSessionAdapterDidUpdateSpeakerOn(
        _ speakerOn: Bool,
        file: StaticString,
        function: StaticString,
        line: UInt

    ) {
        Task(disposableBag: disposableBag) { [weak self] in
            guard let self else {
                return
            }
            await self.enqueueCallSettings(
                functionName: function,
                fileName: file,
                lineNumber: line
            ) {
                $0.withUpdatedSpeakerState(speakerOn)
            }
        }
        log.debug(
            "AudioSession delegated updated speakerOn:\(speakerOn).",
            subsystems: .audioSession,
            functionName: function,
            fileName: file,
            lineNumber: line
        )
    }

    nonisolated func audioSessionAdapterDidUpdateSpeakingWhileMuted(
        _ isSpeakingWhileMuted: Bool
    ) {
        Task(disposableBag: disposableBag) { [weak self] in
            await self?.set(isSpeakingWhileMuted: isSpeakingWhileMuted)
        }
        log.debug(
            "AudioSession delegated updated isSpeakingWhileMuted:\(isSpeakingWhileMuted).",
            subsystems: .audioSession
        )
    }

    // MARK: - WebRTCPermissionsAdapterDelegate

    nonisolated func permissionsAdapter(
        _ permissionsAdapter: WebRTCPermissionsAdapter,
        audioOn: Bool
    ) {
        Task(disposableBag: disposableBag) { [weak self] in
            guard let self else {
                return
            }
            await self.enqueueCallSettings {
                $0.withUpdatedAudioState(audioOn)
            }
            log.debug(
                "PermissionsAdapter delegated updated audioOn:\(audioOn).",
                subsystems: .audioSession
            )
        }
    }

    nonisolated func permissionsAdapter(
        _ permissionsAdapter: WebRTCPermissionsAdapter,
        videoOn: Bool
    ) {
        Task(disposableBag: disposableBag) { [weak self] in
            guard let self else {
                return
            }
            await self.enqueueCallSettings {
                $0.withUpdatedVideoState(videoOn)
            }
            log.debug(
                "PermissionsAdapter delegated updated videoOn:\(videoOn).",
                subsystems: .audioSession
            )
        }
    }
}
