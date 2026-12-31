//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Combine
import Foundation
import StreamWebRTC

/// A class that manages local video media for a call session.
///
/// `LocalVideoMediaAdapter` handles the configuration, lifecycle, and
/// publication of local video tracks in a WebRTC session. It supports dynamic
/// video settings such as camera switching, zoom, and focus, and integrates
/// seamlessly with the WebRTC framework.
final class LocalVideoMediaAdapter: LocalMediaAdapting, @unchecked Sendable {

    @Injected(\.captureDeviceProvider) private var captureDeviceProvider

    /// A unique identifier representing the current call session.
    private let sessionID: String

    /// The WebRTC peer connection used for handling media streams.
    private let peerConnection: StreamRTCPeerConnectionProtocol

    /// A factory for creating WebRTC components such as video sources and tracks.
    private let peerConnectionFactory: PeerConnectionFactory

    /// An adapter for communicating with the Selective Forwarding Unit (SFU).
    private var sfuAdapter: SFUAdapter

    /// Options that define the video settings for the current call.
    private let videoOptions: VideoOptions

    /// Configuration details for video, such as resolution and frame rate.
    private let videoConfig: VideoConfig

    /// The current publish options for the video track, defining encodings and layers.
    private var publishOptions: [PublishOptions.VideoPublishOptions]

    private var callSettings: CallSettings?

    /// A factory for creating video capturers based on the current settings.
    private let capturerFactory: VideoCapturerProviding

    /// Stream identifiers associated with this adapter, used for tracking.
    private let streamIds: [String]

    /// A storage container for managing video transceivers.
    private let transceiverStorage = MediaTransceiverStorage<PublishOptions.VideoPublishOptions>(for: .video)

    /// The primary video track used in the current session.
    let primaryTrack: RTCVideoTrack

    /// A provider for managing the video capture session.
    private let videoCaptureSessionProvider: VideoCaptureSessionProvider

    /// The capturer responsible for capturing video frames.
    private var capturer: StreamVideoCapturing?

    private let audioDeviceModule: AudioDeviceModule

    /// A publisher that emits events related to video track changes.
    let subject: PassthroughSubject<TrackEvent, Never>

    /// Shared box used to attach an encryptor after `addTransceiver`.
    private let e2ee: E2EEAttachmentContext

    /// A container for managing cancellable tasks to ensure proper cleanup.
    private let disposableBag = DisposableBag()

    private let processingQueue = OperationQueue(maxConcurrentOperationCount: 1)
    private let backgroundMuteAdapter: ApplicationLifecycleVideoMuteAdapter
    private var hasRegisteredPrimaryTrack: Bool = false
    /// Whether this adapter published the track. Other components can enable
    /// or disable `primaryTrack`, so its state does not show publication.
    private var isPublished = false
    private var ownCapabilities: [OwnCapability] = []

    /// Initializes a new instance of the `LocalVideoMediaAdapter`.
    ///
    /// - Parameters:
    ///   - sessionID: A unique identifier for the call session.
    ///   - peerConnection: The WebRTC peer connection for handling media.
    ///   - peerConnectionFactory: A factory for creating WebRTC components.
    ///   - sfuAdapter: An adapter for communicating with the SFU.
    ///   - videoOptions: The video settings for the call.
    ///   - videoConfig: Configuration for video, such as resolution and frame rate.
    ///   - publishOptions: Initial publish options for the video track.
    ///   - subject: A publisher for track-related events.
    ///   - capturerFactory: A factory for creating video capturers. Defaults to `StreamVideoCapturerFactory`.
    ///   - videoCaptureSessionProvider: A provider for managing video capture
    ///     sessions.
    ///   - audioDeviceModule: The audio device module used by video capture.
    ///   - e2ee: Shared box used to encrypt the local video sender.
    init(
        sessionID: String,
        peerConnection: StreamRTCPeerConnectionProtocol,
        peerConnectionFactory: PeerConnectionFactory,
        sfuAdapter: SFUAdapter,
        videoOptions: VideoOptions,
        videoConfig: VideoConfig,
        publishOptions: [PublishOptions.VideoPublishOptions],
        subject: PassthroughSubject<TrackEvent, Never>,
        capturerFactory: VideoCapturerProviding = StreamVideoCapturerFactory(),
        videoCaptureSessionProvider: VideoCaptureSessionProvider,
        audioDeviceModule: AudioDeviceModule,
        e2ee: E2EEAttachmentContext = .init()
    ) {
        self.sessionID = sessionID
        self.peerConnection = peerConnection
        self.peerConnectionFactory = peerConnectionFactory
        self.sfuAdapter = sfuAdapter
        self.videoOptions = videoOptions
        self.videoConfig = videoConfig
        self.publishOptions = publishOptions
        self.subject = subject
        self.capturerFactory = capturerFactory
        self.videoCaptureSessionProvider = videoCaptureSessionProvider
        self.audioDeviceModule = audioDeviceModule
        self.e2ee = e2ee
        backgroundMuteAdapter = .init(sessionID: sessionID, sfuAdapter: sfuAdapter)

        // Initialize the primary video track, either from the active session or a new source.
        primaryTrack = {
            let source = videoCaptureSessionProvider
                .activeSession?
                .localTrack
                .source ?? peerConnectionFactory.makeVideoSource(forScreenShare: false)
            return peerConnectionFactory.makeVideoTrack(source: source)
        }()
        primaryTrack.isEnabled = false
        videoCaptureSessionProvider.activeSession?.localTrack = primaryTrack
        streamIds = ["\(sessionID):video"]
    }

    /// Cleans up resources when the instance is deallocated.
    ///
    /// Removes all transceivers from storage and logs details about the
    /// deallocation process.
    deinit {
        transceiverStorage.removeAll()
        log.debug(
            """
            Local video tracks will be deallocated:
                primary: \(primaryTrack.trackId) isEnabled:\(primaryTrack.isEnabled)
                clones: \(transceiverStorage.map(\.value.track.trackId).joined(separator: ","))
            """,
            subsystems: .webRTC
        )
    }

    // MARK: - LocalMediaManaging

    /// Sets up the local video media with the given settings and capabilities.
    ///
    /// - Parameters:
    ///   - settings: The call settings to configure the video.
    ///   - ownCapabilities: The capabilities of the local participant.
    func setUp(
        with settings: CallSettings,
        ownCapabilities: [OwnCapability]
    ) async throws {
        callSettings = settings
        self.ownCapabilities = ownCapabilities

        guard ownCapabilities.contains(.sendVideo), settings.videoOn else {
            await videoCaptureSessionProvider.stopCamera()
            log.debug("Active video capture session stopped because user has no capabilities for video.")
            return
        }

        registerPrimaryTrackIfPossible(settings)

        try await configureActiveVideoCaptureSession(
            position: settings.cameraPosition == .back ? .back : .front,
            track: primaryTrack
        )
    }

    /// Updates the local video media based on new call settings.
    ///
    /// Muting stops capture and disables local tracks before notifying the
    /// SFU, even after publishing permission is revoked. Signaling failures
    /// are reported without re-enabling local video.
    ///
    /// - Parameter settings: The updated call settings.
    func didUpdateCallSettings(
        _ settings: CallSettings
    ) async throws {
        try await processingQueue.addSynchronousTaskOperation { [weak self] in
            guard let self else { return }

            let isMuted = !settings.videoOn
            let isLocalMuted = !isPublished

            if isMuted, !isLocalMuted {
                try await unpublish()
            }
            // Stop app-state observers before the SFU request can fail, so
            // returning to the foreground does not report video as unmuted.
            backgroundMuteAdapter.didUpdateCallSettings(settings)

            guard ownCapabilities.contains(.sendVideo) else { return }
            callSettings = settings
            registerPrimaryTrackIfPossible(settings)

            if isMuted != isLocalMuted {
                try await sfuAdapter.updateTrackMuteState(
                    .video,
                    isMuted: isMuted,
                    for: sessionID
                )
            }

            try await configureActiveVideoCaptureSession(
                position: settings.cameraPosition == .back ? .back : .front,
                track: primaryTrack
            )

            if !isMuted {
                try await publish()
            }
        }
    }

    /// Updates cached local participant capabilities for the local video adapter.
    ///
    /// The adapter uses this cache in call-setting updates to gate video
    /// registration and publishing when `.sendVideo` is not present.
    func didUpdateOwnCapabilities(
        _ ownCapabilities: Set<OwnCapability>
    ) {
        processingQueue.addOperation { [weak self] in
            self?.ownCapabilities = Array(ownCapabilities)
        }
    }

    /// Starts publishing the local video track.
    ///
    /// This method is intended to be triggered by local adapter flow (for example,
    /// through call settings updates) and not called directly by external
    /// consumers.
    func publish() async throws {
        guard
            !isPublished
        else {
            return
        }
        // A publish queued before a leave must not start capture. Outside the
        // `catch`, which would stop a session a new publisher may now use.
        guard !peerConnection.isClosed else { throw CancellationError() }
        try await startVideoCapturingSession()

        primaryTrack.isEnabled = true
        do {
            for options in publishOptions {
                try addTransceiverIfRequired(
                    for: options,
                    with: primaryTrack.clone(from: peerConnectionFactory)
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

            isPublished = true

            log.debug(
                """
                Local videoTracks are now published
                    primary: \(primaryTrack.trackId) isEnabled:\(primaryTrack.isEnabled)
                    clones: \(transceiverStorage.map(\.value.track.trackId).joined(separator: ","))
                """,
                subsystems: .webRTC
            )
        } catch {
            primaryTrack.isEnabled = false
            _ = try? await stopVideoCapturingSession()
            throw error
        }
    }

    /// Stops publishing the local video track.
    ///
    /// This method is intended to be triggered by local adapter flow (for example,
    /// through call settings updates) and not called directly by external
    /// consumers.
    func unpublish() async throws {
        guard
            isPublished
        else {
            return
        }

        try await stopVideoCapturingSession()

        primaryTrack.isEnabled = false

        transceiverStorage
            .forEach { $0.value.track.isEnabled = false }
        isPublished = false

        log.debug(
            """
            Local videoTracks are now unpublished:
                primary: \(primaryTrack.trackId) isEnabled:\(primaryTrack.isEnabled)
                clones: \(transceiverStorage.map(\.value.track.trackId).joined(separator: ","))
            """,
            subsystems: .webRTC
        )
    }

    /// Updates the publish options for the video track.
    ///
    /// - Parameter publishOptions: The updated publish options.
    func didUpdatePublishOptions(
        _ publishOptions: PublishOptions
    ) async throws {
        try await processingQueue.addSynchronousTaskOperation { [weak self] in
            guard let self else { return }

            self.publishOptions = publishOptions.video

            guard
                isPublished
            else {
                return
            }

            for publishOption in self.publishOptions {
                try addTransceiverIfRequired(
                    for: publishOption,
                    with: primaryTrack.clone(from: peerConnectionFactory)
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
                Local videoTracks updated with:
                    PublishOptions:
                        \(self.publishOptions.map { "\($0)" }.joined(separator: "\n"))
                
                    TransceiverStorage:
                        \(transceiverStorage)
                """,
                subsystems: .webRTC
            )
        }
    }

    /// Retrieves track information for the local video tracks.
    ///
    /// - Returns: An array of track information, including ID and layers.
    func trackInfo(
        for collectionType: RTCPeerConnectionTrackInfoCollectionType
    ) -> [Stream_Video_Sfu_Models_TrackInfo] {
        let entries: [(PublishOptions.VideoPublishOptions, RTCRtpTransceiver, RTCMediaStreamTrack)] = {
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

        return entries
            .compactMap { publishOptions, transceiver, track in
                var trackInfo = Stream_Video_Sfu_Models_TrackInfo()
                trackInfo.trackType = .video
                trackInfo.trackID = track.trackId
                trackInfo.layers = publishOptions.buildLayers(for: .video)
                trackInfo.mid = transceiver.mid
                // The adapter can mute the track in the background without
                // disabling it.
                trackInfo.muted = !track.isEnabled || backgroundMuteAdapter.isMuted
                trackInfo.codec = .init(publishOptions.codec)
                trackInfo.codec.fmtp = publishOptions.fmtp
                trackInfo.publishOptionID = Int32(publishOptions.id)
                return trackInfo
            }
    }

    /// Changes the publishing quality based on active encodings.
    ///
    /// - Parameter activeEncodings: The set of active encoding identifiers.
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

                var hasChanges = false
                let params = transceiver
                    .sender
                    .parameters
                if params.setDegradationPreference(videoSender.degradationPreference) {
                    hasChanges = true
                }

                guard
                    !params.encodings.isEmpty
                else {
                    if hasChanges {
                        transceiver.sender.parameters = params
                    }
                    log.warning("Update publish quality, No suitable video encoding quality found", subsystems: .webRTC)
                    return
                }

                let isUsingSVCCodec = {
                    if let preferredCodec = params.codecs.first {
                        return VideoCodec(preferredCodec).isSVC
                    } else {
                        return false
                    }
                }()
                var updatedEncodings = [RTCRtpEncodingParameters]()

                for encoding in params.encodings {
                    let layerSettings = isUsingSVCCodec
                        // for SVC, we only have one layer (q) and often rid is omitted
                        ? videoSender.layers.first
                        // for non-SVC, we need to find the layer by rid (simulcast)
                        : videoSender.layers.first(where: { $0.name == encoding.rid })

                    // flip 'active' flag only when necessary
                    if layerSettings?.active != encoding.isActive {
                        encoding.isActive = layerSettings?.active ?? false
                        hasChanges = true
                    }

                    // skip the rest of the settings if the layer is disabled or not found
                    guard let layerSettings else {
                        updatedEncodings.append(encoding)
                        continue
                    }

                    if
                        layerSettings.scaleResolutionDownBy >= 1,
                        layerSettings.scaleResolutionDownBy != Float(truncating: encoding.scaleResolutionDownBy ?? 0) {
                        encoding.scaleResolutionDownBy = .init(value: layerSettings.scaleResolutionDownBy)
                        hasChanges = true
                    }

                    if
                        layerSettings.maxBitrate > 0,
                        layerSettings.maxBitrate != Int32(truncating: encoding.maxBitrateBps ?? 0) {
                        encoding.maxBitrateBps = .init(value: layerSettings.maxBitrate)
                        hasChanges = true
                    }

                    if
                        layerSettings.maxFramerate > 0,
                        layerSettings.maxFramerate != Int32(truncating: encoding.maxFramerate ?? 0) {
                        encoding.maxFramerate = .init(value: layerSettings.maxFramerate)
                        hasChanges = true
                    }

                    if
                        !layerSettings.scalabilityMode.isEmpty,
                        layerSettings.scalabilityMode != encoding.scalabilityMode {
                        encoding.scalabilityMode = layerSettings.scalabilityMode
                        hasChanges = true
                    }

                    updatedEncodings.append(encoding)
                }

                let activeLayers = videoSender
                    .layers
                    .filter { $0.active }
                    .map {
                        let value = [
                            "name:\($0.name)",
                            "scaleResolutionDownBy:\($0.scaleResolutionDownBy)",
                            "maxBitrate:\($0.maxBitrate)",
                            "maxFramerate:\($0.maxFramerate)",
                            "scalabilityMode:\($0.scalabilityMode)"
                        ]
                        return "[\(value.joined(separator: ","))]"
                    }

                guard hasChanges else {
                    log.info(
                        "Update publish quality, no change: \(activeLayers.joined(separator: ","))",
                        subsystems: .webRTC
                    )
                    return
                }
                log.info(
                    "Update publish quality for publishOptionID:\(videoSender.publishOptionID) codec:\(VideoCodec(videoSender.codec)), enabled rids: \(activeLayers.joined(separator: ","))",
                    subsystems: .webRTC
                )
                params.encodings = updatedEncodings
                transceiver.sender.parameters = params
            }

            await adaptCaptureDimensions(for: layerSettings)
        }
    }

    private func adaptCaptureDimensions(
        for layerSettings: [Stream_Video_Sfu_Event_VideoSender]
    ) async {
        guard
            let capturer = videoCaptureSessionProvider.activeSession?.capturer
        else {
            return
        }

        let dimensions = layerSettings
            .map { PublishOptions.VideoPublishOptions(id: Int($0.publishOptionID), codec: VideoCodec($0.codec)) }
            .filter { transceiverStorage.get(for: $0)?.transceiver.sender.track != nil }
            .map(\.dimensions)

        guard
            let preferredDimensions = dimensions.max(by: { $0.width * $0.height < $1.width * $1.height })
        else {
            return
        }

        do {
            try await capturer.updateCaptureQuality(preferredDimensions)
        } catch {
            log.error(error, subsystems: .sfu)
        }
    }

    // MARK: - Camera Video

    /// Updates the camera position.
    ///
    /// - Parameter position: The new camera position.
    func didUpdateCameraPosition(
        _ position: AVCaptureDevice.Position
    ) async throws {
        try await configureActiveVideoCaptureSession(
            position: position,
            track: primaryTrack
        )
    }

    /// Sets a video filter.
    ///
    /// - Parameter videoFilter: The video filter to apply.
    func setVideoFilter(_ videoFilter: VideoFilter?) {
        Task(disposableBag: disposableBag) { [weak self] in
            await self?.capturer?.setVideoFilter(videoFilter)
        }
    }

    /// Zooms the camera by a given factor.
    ///
    /// - Parameter factor: The zoom factor.
    func zoom(by factor: CGFloat) async throws {
        try await capturer?.zoom(by: factor)
    }

    /// Focuses the camera at a given point.
    ///
    /// - Parameter point: The point to focus on.
    func focus(at point: CGPoint) async throws {
        try await capturer?.focus(at: point)
    }

    /// Adds a video output to the capture session.
    ///
    /// - Parameter videoOutput: The video output to add.
    func addVideoOutput(
        _ videoOutput: AVCaptureVideoDataOutput
    ) async throws {
        try await capturer?.addVideoOutput(videoOutput)
    }

    /// Removes a video output from the capture session.
    ///
    /// - Parameter videoOutput: The video output to remove.
    func removeVideoOutput(
        _ videoOutput: AVCaptureVideoDataOutput
    ) async throws {
        try await capturer?.removeVideoOutput(videoOutput)
    }

    /// Adds a photo output to the capture session.
    ///
    /// - Parameter capturePhotoOutput: The photo output to add.
    func addCapturePhotoOutput(
        _ capturePhotoOutput: AVCapturePhotoOutput
    ) async throws {
        try await capturer?
            .addCapturePhotoOutput(capturePhotoOutput)
    }

    /// Removes a photo output from the capture session.
    ///
    /// - Parameter capturePhotoOutput: The photo output to remove.
    func removeCapturePhotoOutput(
        _ capturePhotoOutput: AVCapturePhotoOutput
    ) async throws {
        try await capturer?
            .removeCapturePhotoOutput(capturePhotoOutput)
    }

    // MARK: - Private helpers

    /// Configures the active video capture session.
    ///
    /// - Parameters:
    ///   - position: The desired camera position.
    ///   - track: The video track to configure.
    private func configureActiveVideoCaptureSession(
        position: AVCaptureDevice.Position,
        track: RTCVideoTrack
    ) async throws {
        if videoCaptureSessionProvider.activeSession == nil {
            guard let captureSession = videoCaptureSessionProvider.captureSession else {
                throw ClientError("The call has no AVCaptureSession for its camera.")
            }
            // Create the capturer once and honor the configured processing pipeline flag.
            let cameraCapturer = capturerFactory.buildCameraCapturer(
                source: track.source,
                videoCaptureSession: captureSession,
                audioDeviceModule: audioDeviceModule,
                usesProcessingPipeline: videoConfig.usesProcessingPipeline,
                usesNewCapturingPipeline: videoConfig.usesNewCapturingPipeline
            )
            capturer = cameraCapturer

            videoCaptureSessionProvider.activeSession = .init(
                position: position,
                device: nil,
                localTrack: track,
                capturer: cameraCapturer
            )
        } else if
            let activeSession = videoCaptureSessionProvider.activeSession,
            activeSession.device == nil,
            activeSession.position != position {
            videoCaptureSessionProvider.activeSession = .init(
                position: position,
                device: nil,
                localTrack: activeSession.localTrack,
                capturer: activeSession.capturer
            )
        } else if
            let activeSession = videoCaptureSessionProvider.activeSession,
            activeSession.position != position {
            // We are currently capturing
            let device = captureDeviceProvider.device(for: position)
            videoCaptureSessionProvider.activeSession = .init(
                position: position,
                device: device,
                localTrack: activeSession.localTrack,
                capturer: activeSession.capturer
            )
            try await activeSession.capturer.setCameraPosition(position)
        }

        if capturer == nil {
            // Reconnect keeps this session and builds a new adapter.
            // Adopt the live capturer so set and clear still reach it.
            capturer = videoCaptureSessionProvider.activeSession?.capturer
            if let capturer, videoCaptureSessionProvider.activeSession?.device != nil {
                // The capture session is live, so `publish()` won't start it
                // again. Let the mute adapter observe the app state.
                await backgroundMuteAdapter.didStartCapturing(with: capturer)
            }
        }
    }

    /// Starts the video capturing session.
    ///
    /// Configures the session with the highest resolution and frame rate based on publish options.
    private func startVideoCapturingSession() async throws {
        let capturingDimension = publishOptions
            .map(\.dimensions)
            .max(by: { $0.width < $1.width && $0.height < $1.height })
        let frameRate = publishOptions.map(\.frameRate).max()

        guard
            let activeSession = videoCaptureSessionProvider.activeSession,
            activeSession.device == nil,
            let device = captureDeviceProvider.device(for: activeSession.position),
            let capturingDimension,
            let frameRate
        else {
            log.debug(
                """
                Active video capture session hasn't been configured for capturing.
                    isActiveSessionAlive: \(videoCaptureSessionProvider.activeSession != nil) 
                    isCapturingDeviceAlive: \(videoCaptureSessionProvider.activeSession?.device != nil)
                    CapturingDimensions: \(capturingDimension ?? .zero)
                    FrameRate: \(frameRate ?? 0)
                """,
                subsystems: .webRTC
            )
            return
        }

        try await activeSession.capturer.startCapture(
            position: activeSession.position,
            dimensions: capturingDimension,
            frameRate: frameRate
        )

        // We update the backgroundMuteAdapter so it can begin observing appState
        // if required.
        await backgroundMuteAdapter.didStartCapturing(with: activeSession.capturer)

        videoCaptureSessionProvider.activeSession = .init(
            position: activeSession.position,
            device: device,
            localTrack: activeSession.localTrack,
            capturer: activeSession.capturer
        )

        log.debug(
            """
            Active video capture session started
                position: \(activeSession.position)
                device: \(device)
                track: \(activeSession.localTrack.trackId)
                capturer: \(activeSession.capturer)
                dimensions: \(capturingDimension)
                frameRate: \(frameRate)
            """,
            subsystems: .webRTC
        )
    }

    /// Stops the video capturing session.
    ///
    /// Cleans up the active session and stops the capturer.
    private func stopVideoCapturingSession() async throws {
        guard
            let activeSession = videoCaptureSessionProvider.activeSession,
            activeSession.device != nil
        else {
            log.debug(
                """
                Active video capture session hasn't been configured for capturing.
                    isActiveSessionAlive: \(videoCaptureSessionProvider.activeSession != nil) 
                    isCapturingDeviceAlive: \(videoCaptureSessionProvider.activeSession?.device != nil)
                """,
                subsystems: .webRTC
            )
            return
        }
        try await activeSession.capturer.stopCapture()
        videoCaptureSessionProvider.activeSession = .init(
            position: activeSession.position,
            device: nil,
            localTrack: activeSession.localTrack,
            capturer: activeSession.capturer
        )

        log.debug(
            """
            Active video capture session stopped
                position: \(activeSession.position)
                track: \(activeSession.localTrack.trackId)
                capturer: \(activeSession.capturer)
            """,
            subsystems: .webRTC
        )
    }

    /// Adds or updates a transceiver for a video track.
    ///
    /// When E2EE is enabled, the encryptor is attached before the transceiver
    /// is stored. Attach failure clears the sender track and throws so
    /// the track is not announced.
    ///
    /// - Parameters:
    ///   - options: The publish options for the track.
    ///   - track: The video track to add or update.
    private func addTransceiverIfRequired(
        for options: PublishOptions.VideoPublishOptions,
        with track: RTCVideoTrack
    ) throws {
        guard !transceiverStorage.contains(key: options) else {
            return
        }

        guard
            let transceiver = try peerConnection.addTransceiver(
                trackType: .video,
                with: track,
                init: .init(
                    trackType: .video,
                    direction: .sendOnly,
                    streamIds: streamIds,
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
            trackType: .video
        )
        transceiverStorage.set(transceiver, track: track, for: options)
    }

    private func registerPrimaryTrackIfPossible(_ callSettings: CallSettings) {
        guard !hasRegisteredPrimaryTrack, callSettings.videoOn else {
            return
        }

        subject.send(
            .added(
                id: sessionID,
                trackType: .video,
                track: primaryTrack
            )
        )
        hasRegisteredPrimaryTrack = true
    }
}
