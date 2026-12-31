//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
import Foundation
import StreamWebRTC

/// A class that adapts local screen sharing media for use in a streaming context.
///
/// This class manages the lifecycle of local screen sharing, including its
/// publication, unpublication, and interaction with the WebRTC peer connection.
/// It integrates with WebRTC components and handles screen sharing sessions
/// dynamically based on user actions.
final class LocalScreenShareMediaAdapter: LocalMediaAdapting, @unchecked Sendable {

    /// The unique identifier for the current session.
    private let sessionID: String

    /// The peer connection used for WebRTC communication.
    private let peerConnection: StreamRTCPeerConnectionProtocol

    /// Factory for creating WebRTC-related objects such as tracks and sources.
    private let peerConnectionFactory: PeerConnectionFactory

    /// Adapter for interacting with the Selective Forwarding Unit (SFU).
    private var sfuAdapter: SFUAdapter

    /// The publishing options for video tracks, including dimensions and frame rate.
    private var publishOptions: [PublishOptions.VideoPublishOptions]

    /// Factory for creating video capturers.
    private let capturerFactory: VideoCapturerProviding

    /// Provider for managing screen sharing sessions.
    private let screenShareSessionProvider: ScreenShareSessionProvider

    /// The screen sharing capturer for capturing screen frames.
    private var capturer: StreamVideoCapturing?

    /// Storage for managing transceivers associated with the screen sharing session.
    private let transceiverStorage = MediaTransceiverStorage<PublishOptions.VideoPublishOptions>(for: .screenshare)

    private let processingQueue = OperationQueue(maxConcurrentOperationCount: 1)

    private let audioDeviceModule: AudioDeviceModule

    /// The primary video track used for screen sharing.
    let primaryTrack: RTCVideoTrack

    /// A publisher that emits events related to the screen sharing track.
    let subject: PassthroughSubject<TrackEvent, Never>

    /// Shared box used to attach an encryptor after `addTransceiver`.
    private let e2ee: E2EEAttachmentContext

    /// We only want to register (send our primary track to the subject) only when we are about to publish
    /// for the first time. The property help us keep track of that.
    private var hasRegisteredPrimaryTrack: Bool = false

    /// Initializes a new instance of the LocalScreenShareMediaAdapter.
    ///
    /// - Parameters:
    ///   - sessionID: The unique identifier for the current session.
    ///   - peerConnection: The peer connection used for WebRTC communication.
    ///   - peerConnectionFactory: Factory for creating WebRTC-related objects.
    ///   - sfuAdapter: Adapter for interacting with the SFU.
    ///   - publishOptions: Initial publishing options for video tracks.
    ///   - subject: A subject for publishing track-related events.
    ///   - screenShareSessionProvider: Provider for managing screen sharing sessions.
    ///   - capturerFactory: Factory for creating video capturers. Defaults to
    ///     `StreamVideoCapturerFactory`.
    ///   - audioDeviceModule: The audio device module used for screen share audio.
    ///   - e2ee: Shared box used to encrypt the local screenshare sender.
    init(
        sessionID: String,
        peerConnection: StreamRTCPeerConnectionProtocol,
        peerConnectionFactory: PeerConnectionFactory,
        sfuAdapter: SFUAdapter,
        publishOptions: [PublishOptions.VideoPublishOptions],
        subject: PassthroughSubject<TrackEvent, Never>,
        screenShareSessionProvider: ScreenShareSessionProvider,
        capturerFactory: VideoCapturerProviding = StreamVideoCapturerFactory(),
        audioDeviceModule: AudioDeviceModule,
        e2ee: E2EEAttachmentContext = .init()
    ) {
        self.sessionID = sessionID
        self.peerConnection = peerConnection
        self.peerConnectionFactory = peerConnectionFactory
        self.sfuAdapter = sfuAdapter
        self.publishOptions = publishOptions
        self.subject = subject
        self.screenShareSessionProvider = screenShareSessionProvider
        self.capturerFactory = capturerFactory
        self.audioDeviceModule = audioDeviceModule
        self.e2ee = e2ee

        // Initialize the primary track, using the existing session's local track if available.
        primaryTrack = {
            let source = screenShareSessionProvider
                .activeSession?
                .localTrack
                .source ?? peerConnectionFactory.makeVideoSource(forScreenShare: true)
            return peerConnectionFactory.makeVideoTrack(source: source)
        }()
        primaryTrack.isEnabled = false
        screenShareSessionProvider
            .activeSession?
            .localTrack = primaryTrack
    }

    /// Cleans up resources when the instance is being deallocated.
    ///
    /// This method removes all transceivers from storage and logs deallocation details.
    deinit {
        transceiverStorage.removeAll()
        log.debug(
            """
            Local screenShareTracks will be deallocated
                primary: \(primaryTrack.trackId) isEnabled:\(primaryTrack.isEnabled)
                clones: \(transceiverStorage.map(\.value.track.trackId).joined(separator: ","))
            """,
            subsystems: .webRTC
        )
    }

    // MARK: - LocalMediaManaging

    /// Sets up the local media with the given settings and capabilities.
    ///
    /// - Parameters:
    ///   - settings: The call settings to apply.
    ///   - ownCapabilities: The capabilities of the local participant.
    func setUp(
        with settings: CallSettings,
        ownCapabilities: [OwnCapability]
    ) async throws {
        /* No-op */
    }

    /// Publishes the local screen sharing track to the peer connection.
    ///
    /// This method enables the primary screen sharing track and creates
    /// transceivers based on the specified publish options.
    ///
    /// This method is intended to be triggered by local adapter flow (for example,
    /// through call settings updates) and not called directly by external
    /// consumers.
    func publish() async throws {
        try await processingQueue.addSynchronousTaskOperation { @MainActor [weak self] in
            guard
                let self,
                !primaryTrack.isEnabled,
                let activeSession = screenShareSessionProvider.activeSession
            else {
                return
            }

            primaryTrack.isEnabled = true
            do {
                for options in publishOptions {
                    try addTransceiverIfRequired(
                        for: options,
                        with: primaryTrack.clone(from: peerConnectionFactory),
                        screenSharingType: activeSession.screenSharingType
                    )
                }

                // The connection can close while this runs, or before it.
                guard !peerConnection.isClosed else { throw CancellationError() }

                let activePublishOptions = Set(self.publishOptions)

                transceiverStorage
                    .forEach {
                        if activePublishOptions.contains($0.key) {
                            $0.value.track.isEnabled = true
                            $0.value.transceiver.sender.track = $0.value.track
                        } else {
                            $0.value.track.isEnabled = false
                            $0.value.transceiver.sender.track = nil
                        }
                    }

                log.debug(
                    """
                    Local screenShareTracks are now published
                        primary: \(primaryTrack.trackId) isEnabled:\(primaryTrack.isEnabled)
                        clones: \(transceiverStorage.map(\.value.track.trackId).joined(separator: ","))
                    """,
                    subsystems: .webRTC
                )
            } catch {
                primaryTrack.isEnabled = false
                _ = try? await stopScreenShareCapturingSession()
                throw error
            }
        }
    }

    /// Unpublishes the local screen sharing track from the peer connection.
    ///
    /// This method disables the primary screen sharing track and all associated
    /// transceivers, and stops the screen sharing capturing session.
    ///
    /// This method is intended to be triggered by local adapter flow (for example,
    /// through call settings updates) and not called directly by external
    /// consumers.
    func unpublish() async throws {
        try await processingQueue.addSynchronousTaskOperation { @MainActor [weak self] in
            guard
                let self,
                primaryTrack.isEnabled,
                screenShareSessionProvider.activeSession != nil
            else {
                return
            }

            primaryTrack.isEnabled = false

            transceiverStorage.forEach { $0.value.track.isEnabled = false }

            try await stopScreenShareCapturingSession()

            log.debug(
                """
                Local screenShareTracks are now unpublished:
                    primary: \(primaryTrack.trackId) isEnabled:\(primaryTrack.isEnabled)
                    clones: \(transceiverStorage.map(\.value.track.trackId).joined(separator: ","))
                """,
                subsystems: .webRTC
            )
        }
    }

    /// Updates the call settings.
    ///
    /// - Parameter settings: The new call settings to apply.
    func didUpdateCallSettings(
        _ settings: CallSettings
    ) async throws {
        /* No-op */
    }

    /// Updates local capabilities for screen sharing operations.
    ///
    /// Screen-sharing capabilities are currently checked when starting
    /// screen sharing, so no adapter state is cached here.
    func didUpdateOwnCapabilities(
        _ ownCapabilities: Set<OwnCapability>
    ) {
        /* No-op */
    }

    /// Updates the publishing options for the screen sharing track.
    ///
    /// - Parameter publishOptions: The new publishing options to apply.
    func didUpdatePublishOptions(
        _ publishOptions: PublishOptions
    ) async throws {
        try await processingQueue.addSynchronousTaskOperation { [weak self] in
            guard let self else { return }

            self.publishOptions = publishOptions.screenShare

            guard
                primaryTrack.isEnabled,
                let activeSession = screenShareSessionProvider.activeSession
            else { return }

            for publishOption in self.publishOptions {
                try addTransceiverIfRequired(
                    for: publishOption,
                    with: primaryTrack.clone(from: peerConnectionFactory),
                    screenSharingType: activeSession.screenSharingType
                )
            }

            let activePublishOptions = Set(self.publishOptions)

            transceiverStorage
                .forEach {
                    if activePublishOptions.contains($0.key) {
                        $0.value.track.isEnabled = true
                        $0.value.transceiver.sender.track = $0.value.track
                    } else {
                        $0.value.track.isEnabled = false
                        $0.value.transceiver.sender.track = nil
                    }
                }

            log.debug(
                """
                Local screenShareTracks updated with:
                    PublishOptions:
                        \(self.publishOptions.map { "\($0)" }.joined(separator: "\n"))
                    TransceiverStorage:
                        \(transceiverStorage)
                """,
                subsystems: .webRTC
            )
        }
    }

    /// Adjusts the publishing quality of the screen sharing track.
    ///
    /// - Parameter layerSettings: The new quality settings for video layers.
    func changePublishQuality(
        with layerSettings: [Stream_Video_Sfu_Event_VideoSender]
    ) {
        processingQueue.addTaskOperation { [weak self] in
            guard let self else { return }

            for videoSender in layerSettings {
                let key = PublishOptions.VideoPublishOptions(
                    id: Int(videoSender.publishOptionID),
                    codec: VideoCodec(videoSender.codec)
                )
                guard
                    let transceiver = transceiverStorage.get(for: key)?.transceiver
                else {
                    log.debug(
                        """
                        We didn't apply publish quality change because transceiver
                        not found for publishOptionID:\(videoSender.publishOptionID) and codec:\(VideoCodec(videoSender.codec)).
                        Available transceivers: \(transceiverStorage.map { "publishOptionID:\($0.key.id), codec:\($0.key.codec)" })
                        """,
                        subsystems: .webRTC
                    )
                    continue
                }

                let params = transceiver.sender.parameters
                guard params.setDegradationPreference(videoSender.degradationPreference) else {
                    log.info(
                        "Update publish quality, degradation preference unchanged",
                        subsystems: .webRTC
                    )
                    continue
                }

                log.info(
                    "Update publish quality degradation preference for publishOptionID:\(videoSender.publishOptionID) codec:\(VideoCodec(videoSender.codec))",
                    subsystems: .webRTC
                )
                transceiver.sender.parameters = params
            }
        }
    }

    /// Retrieves information about the active screen sharing tracks.
    ///
    /// - Returns: An array of track information including track ID, layers,
    ///   and mute state.
    func trackInfo(
        for collectionType: RTCPeerConnectionTrackInfoCollectionType
    ) -> [Stream_Video_Sfu_Models_TrackInfo] {
        let transceivers = {
            switch collectionType {
            case .allAvailable:
                return transceiverStorage
                    .map { ($0, $1.transceiver, $1.track) }
            case .lastPublishOptions:
                return publishOptions
                    .compactMap {
                        if
                            let entry = transceiverStorage.get(for: $0),
                            entry.transceiver.sender.track != nil {
                            return ($0, entry.transceiver, entry.track)
                        } else {
                            return nil
                        }
                    }
            }
        }()

        return transceivers
            .compactMap { publishOptions, transceiver, track in
                var trackInfo = Stream_Video_Sfu_Models_TrackInfo()
                trackInfo.trackType = .screenShare
                trackInfo.trackID = track.trackId
                trackInfo.layers = publishOptions.buildLayers(for: .screenshare)
                trackInfo.mid = transceiver.mid
                trackInfo.muted = !track.isEnabled
                trackInfo.codec = .init(publishOptions.codec)
                trackInfo.codec.fmtp = publishOptions.fmtp
                trackInfo.publishOptionID = Int32(publishOptions.id)
                return trackInfo
            }
    }

    // MARK: - Screensharing

    /// Begins a screen sharing session of the specified type.
    ///
    /// - Parameters:
    ///   - type: The type of screen sharing to begin.
    ///   - ownCapabilities: The capabilities of the local participant.
    ///   - includeAudio: Whether to capture app audio during screen sharing.
    ///     Only valid for `.inApp`; ignored otherwise.
    func beginScreenSharing(
        of type: ScreensharingType,
        ownCapabilities: [OwnCapability],
        includeAudio: Bool
    ) async throws {
        guard ownCapabilities.contains(.screenshare) else {
            try await stopScreenShareCapturingSession()
            return
        }

        // A closed connection must not start capture. It also must not stop a
        // session a new publisher may now use.
        guard !peerConnection.isClosed else { throw CancellationError() }

        try await configureActiveScreenShareSession(
            screenSharingType: type,
            track: primaryTrack,
            includeAudio: includeAudio
        )

        // In case of failure (e.g. the user denied the prompt to capture screen)
        // we stop screensharing and propagate higher the initial error.
        do {
            try await startScreenShareCapturingSession()
        } catch {
            let startError = error
            do {
                try await stopScreenShareCapturingSession()
            } catch {
                screenShareSessionProvider.activeSession = nil
                log.error(
                    "Failed to stop screenShare capturing session after startCapturing failure.",
                    subsystems: .webRTC
                )
            }
            throw startError
        }

        guard screenShareSessionProvider.activeSession != nil else {
            return
        }

        registerPrimaryTrackIfPossible()
        
        try await sfuAdapter.updateTrackMuteState(
            .screenShare,
            isMuted: false,
            for: sessionID
        )

        try await publish()
    }

    /// Stops the current screen sharing session.
    func stopScreenSharing() async throws {
        try await sfuAdapter.updateTrackMuteState(
            .screenShare,
            isMuted: true,
            for: sessionID
        )

        try await unpublish()
    }

    // MARK: - Private Helpers

    /// Adds or updates a transceiver for a given track and publishing option.
    ///
    /// When E2EE is enabled, the encryptor is attached before the transceiver
    /// is stored. Attach failure clears the sender track and throws so
    /// the track is not announced.
    ///
    /// - Parameters:
    ///   - options: The publishing options for the track.
    ///   - track: The video track to add or update.
    ///   - screenSharingType: The type of screen sharing.
    private func addTransceiverIfRequired(
        for options: PublishOptions.VideoPublishOptions,
        with track: RTCVideoTrack,
        screenSharingType: ScreensharingType
    ) throws {
        guard !transceiverStorage.contains(key: options) else {
            return
        }

        guard
            let transceiver = try peerConnection.addTransceiver(
                trackType: .screenshare,
                with: track,
                init: .init(
                    trackType: .screenshare,
                    direction: .sendOnly,
                    streamIds: ["\(sessionID)-screenshare-\(screenSharingType)"],
                    videoOptions: options
                )
            )
        else {
            log.warning("Unable to create transceiver for options:\(options).", subsystems: .webRTC)
            return
        }

        let params = transceiver.sender.parameters
        if params.setDegradationPreference(options.degradationPreference) {
            transceiver.sender.parameters = params
        }
        try e2ee.encryptIfNeeded(
            sender: transceiver.sender,
            codec: options.codec.e2eeCodecPin,
            trackType: .screenshare
        )
        transceiverStorage.set(transceiver, track: track, for: options)
    }

    /// Configures the active screen sharing session with the given type and track.
    ///
    /// - Parameters:
    ///   - screenSharingType: The type of screen sharing.
    ///   - track: The video track to use for the session.
    ///   - includeAudio: Whether to capture app audio during screen sharing.
    ///     Only valid for `.inApp`; ignored otherwise.
    private func configureActiveScreenShareSession(
        screenSharingType: ScreensharingType,
        track: RTCVideoTrack,
        includeAudio: Bool
    ) async throws {
        if screenShareSessionProvider.activeSession == nil {
            let videoCapturer = capturerFactory.buildScreenCapturer(
                screenSharingType,
                source: track.source,
                audioDeviceModule: audioDeviceModule,
                includeAudio: includeAudio
            )
            attachAudioFilterGate(to: videoCapturer)
            capturer = videoCapturer

            screenShareSessionProvider.activeSession = .init(
                localTrack: track,
                screenSharingType: screenSharingType,
                capturer: videoCapturer,
                includeAudio: includeAudio
            )
        } else if
            let activeSession = screenShareSessionProvider.activeSession,
            activeSession.screenSharingType != screenSharingType {
            try await stopScreenShareCapturingSession()

            let videoCapturer = capturerFactory.buildScreenCapturer(
                screenSharingType,
                source: track.source,
                audioDeviceModule: audioDeviceModule,
                includeAudio: includeAudio
            )
            attachAudioFilterGate(to: videoCapturer)
            capturer = videoCapturer

            screenShareSessionProvider.activeSession = .init(
                localTrack: track,
                screenSharingType: screenSharingType,
                capturer: videoCapturer,
                includeAudio: includeAudio
            )
        }
    }

    /// Wires the session provider's gate onto in-app capture only.
    /// Broadcast capturers have no ``ScreenShareCaptureHandler``.
    private func attachAudioFilterGate(
        to videoCapturer: StreamVideoCapturing
    ) {
        (videoCapturer as? StreamVideoCapturer)?
            .setAudioFilterGate(
                screenShareSessionProvider.audioFilterGate
            )
    }

    /// Starts the screen sharing capturing session.
    ///
    /// Configures the session with the highest specified dimensions and frame rate.
    private func startScreenShareCapturingSession() async throws {
        let capturingDimension = publishOptions
            .map(\.dimensions)
            .max(by: { $0.width < $1.width && $0.height < $1.height })
        let frameRate = publishOptions.map(\.frameRate).max()

        guard
            let activeSession = screenShareSessionProvider.activeSession,
            let capturingDimension,
            let frameRate
        else {
            log.debug(
                """
                Active screenShare capture session hasn't been configured for capturing.
                    isActiveSessionAlive: \(screenShareSessionProvider.activeSession != nil) 
                    CapturingDimensions: \(capturingDimension ?? .zero)
                    FrameRate: \(frameRate ?? 0)
                """,
                subsystems: .webRTC
            )
            return
        }

        try await activeSession.capturer.startCapture(
            position: .front, // It doesn't matter
            dimensions: capturingDimension,
            frameRate: frameRate
        )

        log.debug(
            """
            Active screenShare capture session started
                capturingDimension: \(capturingDimension)
                frameRate: \(frameRate)
                track: \(activeSession.localTrack.trackId)
                capturer: \(activeSession.capturer)
            """,
            subsystems: .webRTC
        )
    }

    /// Stops the current screen sharing capturing session.
    ///
    /// Cleans up the active session and stops the associated capturer.
    private func stopScreenShareCapturingSession() async throws {
        guard
            let activeSession = screenShareSessionProvider.activeSession
        else {
            log.debug(
                """
                Active screenShare capture session hasn't been configured for capturing.
                    isActiveSessionAlive: \(screenShareSessionProvider.activeSession != nil) 
                """,
                subsystems: .webRTC
            )
            return
        }
        try await activeSession.capturer.stopCapture()
        screenShareSessionProvider.activeSession = nil

        log.debug(
            """
            Active screenShare capture session stopped
                track: \(activeSession.localTrack.trackId)
                capturer: \(activeSession.capturer)
            """,
            subsystems: .webRTC
        )
    }

    /// We only want to register the primaryTrack only when we are about to publish for the first time.
    private func registerPrimaryTrackIfPossible() {
        guard !hasRegisteredPrimaryTrack else {
            return
        }

        subject.send(
            .added(
                id: sessionID,
                trackType: .screenshare,
                track: primaryTrack
            )
        )
        hasRegisteredPrimaryTrack = true
    }
}
