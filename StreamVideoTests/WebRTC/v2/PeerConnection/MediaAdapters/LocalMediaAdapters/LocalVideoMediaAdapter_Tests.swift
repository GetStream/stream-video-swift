//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Combine
@testable import StreamVideo
@preconcurrency import StreamWebRTC
@preconcurrency import XCTest

final class LocalVideoMediaAdapter_Tests: XCTestCase, @unchecked Sendable {
    private lazy var sessionId: String! = .unique
    private lazy var publishOptions: [PublishOptions.VideoPublishOptions]! = [.dummy(codec: .h264)]
    private lazy var peerConnectionFactory: PeerConnectionFactory! = .mock()
    private lazy var mockPeerConnection: MockRTCPeerConnection! = .init()
    private lazy var peerConnection: StreamRTCPeerConnectionProtocol! = mockPeerConnection
    private lazy var mockSFUStack: MockSFUStack! = MockSFUStack()
    private lazy var mockCapturerFactory: MockVideoCapturerFactory! = .init()
    private lazy var spySubject: PassthroughSubject<TrackEvent, Never>! = .init()
    private lazy var videoCaptureSessionProvider: VideoCaptureSessionProvider! = {
        let provider = VideoCaptureSessionProvider()
        provider.captureSession = .init()
        return provider
    }()

    private lazy var mockVideoCapturer: MockStreamVideoCapturer! = .init()
    private lazy var mockCaptureDeviceProvider: MockCaptureDeviceProvider! = .init()
    private lazy var mockAudioDeviceModule: MockRTCAudioDeviceModule! = .init()
    private lazy var subject: LocalVideoMediaAdapter! = .init(
        sessionID: sessionId,
        peerConnection: peerConnection,
        peerConnectionFactory: peerConnectionFactory,
        sfuAdapter: mockSFUStack.adapter,
        videoOptions: .init(),
        videoConfig: .dummy(),
        publishOptions: publishOptions,
        subject: spySubject,
        capturerFactory: mockCapturerFactory,
        videoCaptureSessionProvider: videoCaptureSessionProvider,
        audioDeviceModule: .init(mockAudioDeviceModule)
    )
    private lazy var appStateAdapter: MockAppStateAdapter! = .init()
    private var temporaryPeerConnection: RTCPeerConnection?
    private var disposableBag: DisposableBag! = .init()

    // MARK: - Lifecycle

    override func setUp() {
        super.setUp()
        InjectedValues[\.simulatorStreamFile] = .init(fileURLWithPath: .unique)
        InjectedValues[\.captureDeviceProvider] = mockCaptureDeviceProvider
        mockCapturerFactory.stub(for: .buildCameraCapturer, with: mockVideoCapturer)

        RTCSetMinDebugLogLevel(.verbose)
        RTCEnableMetrics()
    }

    override func tearDown() {
        subject = nil
        appStateAdapter.dismante()
        appStateAdapter = nil
        publishOptions = nil
        spySubject = nil
        mockCapturerFactory = nil
        mockSFUStack = nil
        mockPeerConnection = nil
        peerConnection = nil
        peerConnectionFactory = nil
        temporaryPeerConnection = nil
        disposableBag = nil
        videoCaptureSessionProvider = nil
        mockVideoCapturer = nil
        mockCaptureDeviceProvider = nil
        mockAudioDeviceModule = nil
        super.tearDown()
    }

    // MARK: - closed peer connection

    func test_didUpdateCallSettings_closedDuringAdd_stopsCapture() async throws {
        mockCaptureDeviceProvider.stub(for: .deviceForAVPosition, with: MockCaptureDevice())
        let transceiver = try makeTransceiver(of: .video, videoOptions: publishOptions[0])
        mockPeerConnection.stub(
            for: .addTransceiver,
            with: StubVariantResultProvider { [mockPeerConnection] _ in
                mockPeerConnection?.close()
                return transceiver
            }
        )
        try await subject.setUp(with: .init(videoOn: true), ownCapabilities: [.sendVideo])

        await XCTAssertThrowsErrorAsync {
            try await subject.didUpdateCallSettings(.init(videoOn: true))
        }

        XCTAssertFalse(subject.primaryTrack.isEnabled)
        XCTAssertEqual(mockVideoCapturer.timesCalled(.stopCapture), 1)
        XCTAssertNil(videoCaptureSessionProvider.activeSession?.device)
    }

    func test_didUpdateCallSettings_closedWithExistingTransceiver_startsNoCapture() async throws {
        mockCaptureDeviceProvider.stub(for: .deviceForAVPosition, with: MockCaptureDevice())
        try mockPeerConnection.stub(
            for: .addTransceiver,
            with: makeTransceiver(of: .video, videoOptions: publishOptions[0])
        )
        try await subject.setUp(with: .init(videoOn: true), ownCapabilities: [.sendVideo])
        try await subject.didUpdateCallSettings(.init(videoOn: true))
        try await subject.didUpdateCallSettings(.init(videoOn: false))
        mockPeerConnection.close()

        await XCTAssertThrowsErrorAsync {
            try await subject.didUpdateCallSettings(.init(videoOn: true))
        }

        XCTAssertFalse(subject.primaryTrack.isEnabled)
        XCTAssertEqual(mockVideoCapturer.timesCalled(.startCapture), 1)
        XCTAssertEqual(mockVideoCapturer.timesCalled(.stopCapture), 1)
        XCTAssertNil(videoCaptureSessionProvider.activeSession?.device)
    }

    func test_publish_closedPeerConnection_leavesRunningCaptureSession() async throws {
        // The session that a new publisher runs after a rejoin.
        videoCaptureSessionProvider.activeSession = .init(
            position: .front,
            device: MockCaptureDevice(),
            localTrack: peerConnectionFactory.mockVideoTrack(forScreenShare: false),
            capturer: mockVideoCapturer
        )
        try await closePeerConnection()

        await XCTAssertThrowsErrorAsync { try await subject.publish() }

        XCTAssertEqual(mockVideoCapturer.timesCalled(.stopCapture), 0)
        XCTAssertNotNil(videoCaptureSessionProvider.activeSession?.device)
    }

    func test_didUpdateCallSettings_closedPeerConnection_startsNoCapture() async throws {
        mockCaptureDeviceProvider.stub(for: .deviceForAVPosition, with: MockCaptureDevice())
        try await closePeerConnection()
        try await subject.setUp(
            with: .init(videoOn: true),
            ownCapabilities: [.sendVideo]
        )

        await XCTAssertThrowsErrorAsync {
            try await subject.didUpdateCallSettings(.init(videoOn: true))
        }

        XCTAssertFalse(subject.primaryTrack.isEnabled)
        XCTAssertEqual(mockVideoCapturer.timesCalled(.startCapture), 0)
        XCTAssertNil(videoCaptureSessionProvider.activeSession?.device)
    }

    // MARK: - init

    func test_init_videoCaptureShareSessionExists_primaryTrackSourceSameAsActiveSession() {
        let track = peerConnectionFactory.mockVideoTrack(forScreenShare: false)
        videoCaptureSessionProvider.activeSession = .init(
            position: .front,
            localTrack: track,
            capturer: mockVideoCapturer
        )

        XCTAssertTrue(subject.primaryTrack.source === track.source)
    }

    // MARK: - setUp(with:ownCapabilities:)

    func test_setUp_hasVideoCapabilityAndVideoOn_addsTrack() async throws {
        try await assertTrackEvent {
            switch $0 {
            case let .added(id, trackType, track):
                return (id, trackType, track)
            default:
                return nil
            }
        } operation: { subject in
            try await subject.setUp(
                with: .init(videoOn: true),
                ownCapabilities: [.sendVideo]
            )
        } validation: { [sessionId] id, trackType, track in
            XCTAssertEqual(id, sessionId)
            XCTAssertEqual(trackType, .video)
            XCTAssertTrue(track is RTCVideoTrack)
        }

        XCTAssertFalse(subject.primaryTrack.isEnabled)
    }

    func test_setUp_hasVideoCapabilityVideoIsOff_doesNotAddTrack() async throws {
        try await assertTrackEvent(
            isInverted: true
        ) { subject in
            try await subject.setUp(
                with: .init(videoOn: false),
                ownCapabilities: [.sendVideo]
            )
        }
    }

    func test_setUp_hasVideoCapabilityCameraPositionIsFrontVideoIsOf_videoCaptureSessionIsNil() async throws {
        try await subject.setUp(
            with: .init(videoOn: false, cameraPosition: .front),
            ownCapabilities: [.sendVideo]
        )

        XCTAssertEqual(mockCapturerFactory.timesCalled(.buildCameraCapturer), 0)
        XCTAssertNil(videoCaptureSessionProvider.activeSession)
    }

    func test_setUp_hasVideoCapabilityCameraPositionIsFrontVideoIsOn_configuresVideoCaptureSessionCorrectly() async throws {
        try await subject.setUp(
            with: .init(videoOn: true, cameraPosition: .front),
            ownCapabilities: [.sendVideo]
        )

        XCTAssertEqual(mockCapturerFactory.timesCalled(.buildCameraCapturer), 1)
        XCTAssertTrue(videoCaptureSessionProvider.activeSession?.capturer === mockVideoCapturer)
        XCTAssertEqual(videoCaptureSessionProvider.activeSession?.localTrack.trackId, subject.primaryTrack.trackId)
        XCTAssertEqual(videoCaptureSessionProvider.activeSession?.position, .front)
    }

    func test_setUp_hasVideoCapabilityCameraPositionIsBackVideoIsOn_configuresVideoCaptureSessionCorrectly() async throws {
        try await subject.setUp(
            with: .init(videoOn: true, cameraPosition: .back),
            ownCapabilities: [.sendVideo]
        )

        XCTAssertEqual(mockCapturerFactory.timesCalled(.buildCameraCapturer), 1)
        XCTAssertTrue(videoCaptureSessionProvider.activeSession?.capturer === mockVideoCapturer)
        XCTAssertEqual(videoCaptureSessionProvider.activeSession?.localTrack.trackId, subject.primaryTrack.trackId)
        XCTAssertEqual(videoCaptureSessionProvider.activeSession?.position, .back)
    }

    func test_setUp_videoCaptureSessionWasSet_buildsCameraCapturerWithThatSession() async throws {
        try await subject.setUp(
            with: .init(videoOn: true, cameraPosition: .front),
            ownCapabilities: [.sendVideo]
        )

        let input = try XCTUnwrap(
            mockCapturerFactory.recordedInputPayload(
                (RTCVideoSource, AVCaptureSession, AudioDeviceModule, Bool, Bool).self,
                for: .buildCameraCapturer
            )?.first
        )
        XCTAssertTrue(input.1 === videoCaptureSessionProvider.captureSession)
    }

    func test_setUp_doesNotHaveVideoCapability_doesNotAddTrack() async throws {
        try await assertTrackEvent(
            isInverted: true
        ) { subject in
            try await subject.setUp(
                with: .init(videoOn: true),
                ownCapabilities: []
            )
        }
    }

    func test_setUp_doesNotHaveVideoCapability_stopsCaptureSession() async throws {
        let captureSession = StopCountingCaptureSession()
        videoCaptureSessionProvider.captureSession = captureSession

        try await subject.setUp(
            with: .init(videoOn: true),
            ownCapabilities: []
        )

        XCTAssertEqual(captureSession.stopRunningCount, 1)
    }

    func test_setUp_videoIsOff_stopsCaptureSession() async throws {
        let captureSession = StopCountingCaptureSession()
        videoCaptureSessionProvider.captureSession = captureSession

        try await subject.setUp(
            with: .init(videoOn: false),
            ownCapabilities: [.sendVideo]
        )

        XCTAssertEqual(captureSession.stopRunningCount, 1)
    }

    func test_setUp_hasVideoCapabilityAndVideoOn_doesNotStopCaptureSession() async throws {
        let captureSession = StopCountingCaptureSession()
        videoCaptureSessionProvider.captureSession = captureSession

        try await subject.setUp(
            with: .init(videoOn: true),
            ownCapabilities: [.sendVideo]
        )

        XCTAssertEqual(captureSession.stopRunningCount, 0)
    }

    func test_setUp_doesNotHaveVideoCapability_stopsCaptureOnActiveSession() async throws {
        videoCaptureSessionProvider.activeSession = .init(
            position: .front,
            localTrack: peerConnectionFactory.mockVideoTrack(forScreenShare: false),
            capturer: mockVideoCapturer
        )

        try await subject.setUp(
            with: .init(videoOn: true),
            ownCapabilities: []
        )

        // A second stop would run in its own task.
        await wait(for: 0.5)
        XCTAssertEqual(mockVideoCapturer.timesCalled(.stopCapture), 1)
        XCTAssertNil(videoCaptureSessionProvider.activeSession)
    }

    // MARK: - didUpdateCallSettings(_:)

    func test_didUpdateCallSettings_isEnabledSameAsCallSettings_noOperation() async throws {
        try await subject.setUp(
            with: .init(videoOn: true),
            ownCapabilities: [.sendVideo]
        )

        try await subject.didUpdateCallSettings(.init(videoOn: false))

        XCTAssertNil(mockSFUStack.service.updateSubscriptionsWasCalledWithRequest)
    }

    func test_didUpdateCallSettings_isEnabledFalseCallSettingsTrue_SFUWasCalled() async throws {
        try await subject.setUp(
            with: .init(videoOn: true),
            ownCapabilities: [.sendVideo]
        )

        try await subject.didUpdateCallSettings(.init(videoOn: true))

        await fulfillment { self.mockSFUStack.service.updateMuteStatesWasCalledWithRequest != nil }
        let request = try XCTUnwrap(mockSFUStack.service.updateMuteStatesWasCalledWithRequest)
        XCTAssertEqual(request.sessionID, sessionId)
        XCTAssertEqual(request.muteStates.count, 1)
        XCTAssertEqual(request.muteStates[0].trackType, .video)
        XCTAssertFalse(request.muteStates[0].muted)
    }

    func test_didUpdateCallSettings_isEnabledFalseCallSettingsTrueTrackNotAdded_trackWasAdded() async throws {
        try await subject.setUp(
            with: .init(videoOn: false),
            ownCapabilities: [.sendVideo]
        )

        try await assertTrackEvent {
            switch $0 {
            case let .added(id, trackType, track):
                return (id, trackType, track)
            default:
                return nil
            }
        } operation: { subject in
            try await subject.didUpdateCallSettings(.init(videoOn: true))
        } validation: { [sessionId] id, trackType, track in
            XCTAssertEqual(id, sessionId)
            XCTAssertEqual(trackType, .video)
            XCTAssertTrue(track is RTCVideoTrack)
        }
    }

    func test_didUpdateCallSettings_isEnabledTrueCallSettingsFalse_SFUWasCalled() async throws {
        try await subject.setUp(
            with: .init(videoOn: true),
            ownCapabilities: [.sendVideo]
        )
        try await subject.publish()

        try await subject.didUpdateCallSettings(.init(videoOn: false))

        await fulfillment { self.mockSFUStack.service.updateMuteStatesWasCalledWithRequest != nil }
        let request = try XCTUnwrap(mockSFUStack.service.updateMuteStatesWasCalledWithRequest)
        XCTAssertEqual(request.sessionID, sessionId)
        XCTAssertEqual(request.muteStates.count, 1)
        XCTAssertEqual(request.muteStates[0].trackType, .video)
        XCTAssertTrue(request.muteStates[0].muted)
    }

    func test_didUpdateCallSettings_isEnabledTrueCallSettingsFalseAndThenCallSettingsTrue_trackWasNotAddedAgain() async throws {
        try await assertTrackEvent {
            switch $0 {
            case let .added(id, trackType, track):
                return (id, trackType, track)
            default:
                return nil
            }
        } operation: { subject in
            try await subject.setUp(
                with: .init(videoOn: true),
                ownCapabilities: [.sendVideo]
            )
        } validation: { [sessionId] id, trackType, track in
            XCTAssertEqual(id, sessionId)
            XCTAssertEqual(trackType, .video)
            XCTAssertTrue(track is RTCVideoTrack)
        }
        try await subject.didUpdateCallSettings(.init(videoOn: false))
        await fulfillment { self.subject.primaryTrack.isEnabled == false }

        try await assertTrackEvent(isInverted: true) {
            switch $0 {
            case let .added(id, trackType, track):
                return (id, trackType, track)
            default:
                return nil
            }
        } operation: { subject in
            try await subject.didUpdateCallSettings(.init(videoOn: true))
        }

        await fulfillment { self.subject.primaryTrack.isEnabled == true }
    }

    func test_didUpdateCallSettings_muteRequestFails_localTracksAreDisabled(
    ) async throws {
        let captureDevice = MockCaptureDevice()
        captureDevice.stub(for: \.position, with: .front)
        mockCaptureDeviceProvider.stubbedFunction[.deviceForAVPosition] = captureDevice
        let transceiver = try makeTransceiver(
            of: .video,
            videoOptions: publishOptions[0]
        )
        mockPeerConnection.stub(for: .addTransceiver, with: transceiver)
        try await subject.setUp(
            with: .init(videoOn: true),
            ownCapabilities: [.sendVideo]
        )
        try await subject.didUpdateCallSettings(.init(videoOn: true))
        let senderTrack = try XCTUnwrap(transceiver.sender.track)
        XCTAssertTrue(subject.primaryTrack.isEnabled)
        XCTAssertTrue(senderTrack.isEnabled)

        var response = Stream_Video_Sfu_Signal_UpdateMuteStatesResponse()
        response.error.code = .requestValidationFailed
        response.error.message = "Mute request failed"
        mockSFUStack.service.stub(for: .updateTrackMuteState, with: response)

        let error = await XCTAssertThrowsErrorAsync {
            try await subject.didUpdateCallSettings(.init(videoOn: false))
        }

        XCTAssertEqual(error as? Stream_Video_Sfu_Models_Error, response.error)
        XCTAssertFalse(subject.primaryTrack.isEnabled)
        XCTAssertFalse(senderTrack.isEnabled)
        XCTAssertEqual(mockVideoCapturer.timesCalled(.stopCapture), 1)
        XCTAssertEqual(
            mockSFUStack.service.updateMuteStatesWasCalledWithRequest?
                .muteStates.first?.muted,
            true
        )
    }

    func test_didUpdateCallSettings_muteRequestFails_foregroundDoesNotUnmute(
    ) async throws {
        appStateAdapter.makeShared()
        // Starting in background makes activation report only muted states.
        appStateAdapter.stubbedState = .background
        mockVideoCapturer.stub(for: .supportsBackgrounding, with: false)
        let captureDevice = MockCaptureDevice()
        captureDevice.stub(for: \.position, with: .front)
        mockCaptureDeviceProvider.stubbedFunction[.deviceForAVPosition] = captureDevice
        try await subject.setUp(
            with: .init(videoOn: true),
            ownCapabilities: [.sendVideo]
        )
        try await subject.didUpdateCallSettings(.init(videoOn: true))
        var response = Stream_Video_Sfu_Signal_UpdateMuteStatesResponse()
        response.error.code = .requestValidationFailed
        response.error.message = "Mute request failed"
        mockSFUStack.service.stub(for: .updateTrackMuteState, with: response)
        _ = await XCTAssertThrowsErrorAsync {
            try await subject.didUpdateCallSettings(.init(videoOn: false))
        }

        appStateAdapter.stubbedState = .foreground
        await wait(for: 0.5)

        XCTAssertEqual(
            mockSFUStack.service.updateMuteStatesWasCalledWithRequest?
                .muteStates.first?.muted,
            true
        )
    }

    func test_primaryTrackEnabledBeforeFirstPublish_applyVideoOn_startsCaptureAndPublishes(
    ) async throws {
        appStateAdapter.makeShared()
        mockVideoCapturer.stub(for: .supportsBackgrounding, with: true)
        let captureDevice = MockCaptureDevice()
        captureDevice.stub(for: \.position, with: .front)
        mockCaptureDeviceProvider.stubbedFunction[.deviceForAVPosition] = captureDevice
        let transceiver = try makeTransceiver(
            of: .video,
            videoOptions: publishOptions[0]
        )
        mockPeerConnection.stub(for: .addTransceiver, with: transceiver)
        try await subject.setUp(
            with: .init(videoOn: true),
            ownCapabilities: [.sendVideo]
        )
        // Something other than the adapter enables the track before the
        // first publish, for example the Picture-in-Picture track adapter.
        subject.primaryTrack.isEnabled = true

        try await subject.didUpdateCallSettings(.init(videoOn: true))
        try await subject.didUpdateCallSettings(.init(videoOn: true))

        let unmuteRequests = mockSFUStack.service.updateMuteStatesCompletedRequests
            .filter { $0.sessionID == sessionId && $0.muteStates.first?.muted == false }
        XCTAssertEqual(unmuteRequests.count, 1)
        XCTAssertEqual(mockVideoCapturer.timesCalled(.startCapture), 1)
        XCTAssertEqual(mockPeerConnection.timesCalled(.addTransceiver), 1)
        XCTAssertEqual(transceiver.sender.track?.isEnabled, true)
    }

    func test_primaryTrackDisabledAfterPublish_applyVideoOff_stopsCaptureAndMutesSender(
    ) async throws {
        let captureDevice = MockCaptureDevice()
        captureDevice.stub(for: \.position, with: .front)
        mockCaptureDeviceProvider.stubbedFunction[.deviceForAVPosition] = captureDevice
        let transceiver = try makeTransceiver(
            of: .video,
            videoOptions: publishOptions[0]
        )
        mockPeerConnection.stub(for: .addTransceiver, with: transceiver)
        try await subject.setUp(
            with: .init(videoOn: true),
            ownCapabilities: [.sendVideo]
        )
        try await subject.didUpdateCallSettings(.init(videoOn: true))
        let senderTrack = try XCTUnwrap(transceiver.sender.track)
        XCTAssertTrue(senderTrack.isEnabled)
        // Something other than the adapter disables only the primary track.
        subject.primaryTrack.isEnabled = false

        try await subject.didUpdateCallSettings(.init(videoOn: false))

        XCTAssertEqual(mockVideoCapturer.timesCalled(.stopCapture), 1)
        XCTAssertFalse(senderTrack.isEnabled)
        let muteRequests = mockSFUStack.service.updateMuteStatesCompletedRequests
            .filter { $0.sessionID == sessionId && $0.muteStates.first?.muted == true }
        XCTAssertEqual(muteRequests.count, 1)
    }

    // MARK: - didUpdateOwnCapabilities

    func test_didUpdateOwnCapabilities_addsVideoCapability_trackCanBeRegistered() async throws {
        let expectedSessionID = sessionId
        try await assertTrackEvent(
            isInverted: true
        ) { subject in
            try await subject.setUp(
                with: .init(videoOn: true),
                ownCapabilities: []
            )
        }

        subject.didUpdateOwnCapabilities([.sendVideo])

        try await assertTrackEvent {
            switch $0 {
            case let .added(id, trackType, track):
                return (id, trackType, track)
            default:
                return nil
            }
        } operation: { subject in
            try await subject.didUpdateCallSettings(.init(videoOn: true))
        } validation: { id, trackType, track in
            XCTAssertEqual(id, expectedSessionID)
            XCTAssertEqual(trackType, .video)
            XCTAssertTrue(track is RTCVideoTrack)
        }

        await fulfillment { self.subject.primaryTrack.isEnabled }
        await fulfillment {
            self.mockSFUStack.service.updateMuteStatesWasCalledWithRequest != nil
        }
        let request = try XCTUnwrap(
            mockSFUStack.service.updateMuteStatesWasCalledWithRequest
        )
        XCTAssertEqual(request.sessionID, self.sessionId)
        XCTAssertFalse(request.muteStates[0].muted)
    }

    func test_didUpdateOwnCapabilities_sendVideoRevoked_localTrackIsDisabled(
    ) async throws {
        let captureDevice = MockCaptureDevice()
        captureDevice.stub(for: \.position, with: .front)
        mockCaptureDeviceProvider.stubbedFunction[.deviceForAVPosition] = captureDevice
        try await subject.setUp(
            with: .init(videoOn: true),
            ownCapabilities: [.sendVideo]
        )
        try await subject.didUpdateCallSettings(.init(videoOn: true))
        await fulfillment { self.subject.primaryTrack.isEnabled }

        mockSFUStack.service.updateMuteStatesWasCalledWithRequest = nil
        subject.didUpdateOwnCapabilities([])
        try await subject.didUpdateCallSettings(.init(videoOn: false))

        await fulfillment {
            self.mockSFUStack.service.updateMuteStatesWasCalledWithRequest == nil
        }
        XCTAssertNil(mockSFUStack.service.updateMuteStatesWasCalledWithRequest)
        XCTAssertFalse(subject.primaryTrack.isEnabled)
        XCTAssertEqual(mockVideoCapturer.timesCalled(.stopCapture), 1)

        try await subject.didUpdateCallSettings(.init(videoOn: true))

        XCTAssertFalse(subject.primaryTrack.isEnabled)
        XCTAssertNil(mockSFUStack.service.updateMuteStatesWasCalledWithRequest)
    }

    // MARK: - didUpdatePublishOptions

    func test_didUpdatePublishOptions_notPublished_nothingHappens() async throws {
        try await subject.didUpdatePublishOptions(
            .dummy(
                video: [.dummy(codec: .av1)]
            )
        )

        XCTAssertEqual(mockPeerConnection.timesCalled(.addTransceiver), 0)
    }

    func test_didUpdatePublishOptions_published_currentlyPublishedTransceiveExists_noTransceiverWasAdded() async throws {
        publishOptions = [.dummy(codec: .h264)]
        try publishOptions.forEach { publishOption in
            mockPeerConnection.stub(
                for: .addTransceiver,
                with: try makeTransceiver(of: .video, videoOptions: publishOption)
            )
        }
        try await subject.publish()

        try await subject.didUpdatePublishOptions(.init(video: publishOptions))

        await wait(for: 2)
        XCTAssertEqual(mockPeerConnection.timesCalled(.addTransceiver), 1)
    }

    func test_didUpdatePublishOptions_published_currentlyPublishedTransceiverDoesNotExist_transceiverWasAdded(
    ) async throws {
        publishOptions = []
        try await subject.publish()

        try await subject.didUpdatePublishOptions(.init(video: [.dummy(codec: .h264)]))

        await fulfillment { self.mockPeerConnection.timesCalled(.addTransceiver) == 1 }
    }

    func test_didUpdatePublishOptions_published_newTransceiverAddedForNewPublishOption() async throws {
        publishOptions = [.dummy(id: 0, codec: .h264)]
        try publishOptions.forEach { publishOption in
            mockPeerConnection.stub(
                for: .addTransceiver,
                with: try makeTransceiver(of: .video, videoOptions: publishOption)
            )
        }
        // We call publish to simulate the publishing flow that will create
        // all necessary transceveivers on the PeerConnection
        try await subject.publish()
        await fulfillment { self.mockPeerConnection.timesCalled(.addTransceiver) == 1 }

        try await subject.didUpdatePublishOptions(
            .dummy(
                video: [.dummy(id: 1, codec: .av1)]
            )
        )

        await fulfillment { self.mockPeerConnection.timesCalled(.addTransceiver) == 2 }
    }

    func test_didUpdatePublishOptions_published_existingTransceiverNotInPublishOptionsGetsTrackNullified() async throws {
        publishOptions = [.dummy(codec: .h264)]
        let h264Transceiver = try makeTransceiver(of: .video, videoOptions: .dummy(codec: .h264))
        let av1Transceiver = try makeTransceiver(of: .video, videoOptions: .dummy(codec: .av1))
        mockPeerConnection.stub(for: .addTransceiver, with: h264Transceiver)
        try await subject.publish()
        await fulfillment { h264Transceiver.sender.track != nil }
        mockPeerConnection.stub(for: .addTransceiver, with: av1Transceiver)

        try await subject.didUpdatePublishOptions(
            .dummy(
                video: [.dummy(codec: .av1)]
            )
        )

        await fulfillment { h264Transceiver.sender.track == nil }
    }

    func test_publicationStateDiffersFromPrimary_updatePublishOptions_usesPublicationState(
    ) async throws {
        publishOptions = [.dummy(id: 0, codec: .h264)]
        let h264Transceiver = try makeTransceiver(of: .video, videoOptions: .dummy(id: 0, codec: .h264))
        let av1Options = PublishOptions.VideoPublishOptions.dummy(id: 1, codec: .av1)
        let av1Transceiver = try makeTransceiver(of: .video, videoOptions: av1Options)
        mockPeerConnection.stub(for: .addTransceiver, with: h264Transceiver)
        subject.primaryTrack.isEnabled = true

        try await subject.didUpdatePublishOptions(.init(video: publishOptions))

        XCTAssertEqual(mockPeerConnection.timesCalled(.addTransceiver), 0)

        try await subject.publish()
        XCTAssertEqual(mockPeerConnection.timesCalled(.addTransceiver), 1)
        subject.primaryTrack.isEnabled = false
        mockPeerConnection.stub(for: .addTransceiver, with: av1Transceiver)

        try await subject.didUpdatePublishOptions(.init(video: [av1Options]))

        XCTAssertEqual(mockPeerConnection.timesCalled(.addTransceiver), 2)
        XCTAssertEqual(av1Transceiver.sender.track?.isEnabled, true)
    }

    // MARK: - trackInfo

    func test_trackInfo_noPublishedTransceivers_returnsEmptyArray() {
        XCTAssertTrue(subject.trackInfo(for: .allAvailable).isEmpty)
    }

    func test_trackInfo_allAvailable_twoPublishedTransceivers_returnsCorrectArray() async throws {
        mockPeerConnection.stub(
            for: .addTransceiver,
            with: StubVariantResultProvider {
                try! self.makeTransceiver(of: .video, videoOptions: .dummy(codec: $0 == 0 ? .h264 : .av1))
            }
        )
        publishOptions = [
            .dummy(codec: .h264, fmtp: "a"),
            .dummy(codec: .av1, fmtp: "b")
        ]
        try await subject.publish()
        await fulfillment { self.mockPeerConnection.timesCalled(.addTransceiver) == 2 }

        let trackInfo = subject.trackInfo(for: .allAvailable)
        let h264TrackInfo = try XCTUnwrap(trackInfo.first { $0.codec.name == "h264" })
        let av1TrackInfo = try XCTUnwrap(trackInfo.first { $0.codec.name == "av1" })

        XCTAssertEqual(trackInfo.count, 2)
        XCTAssertEqual(h264TrackInfo.trackType, .video)
        XCTAssertFalse(h264TrackInfo.muted)
        XCTAssertEqual(h264TrackInfo.codec.name, "h264")
        XCTAssertEqual(h264TrackInfo.codec.fmtp, "a")
        XCTAssertEqual(av1TrackInfo.trackType, .video)
        XCTAssertFalse(av1TrackInfo.muted)
        XCTAssertEqual(av1TrackInfo.codec.name, "av1")
        XCTAssertEqual(av1TrackInfo.codec.fmtp, "b")
        XCTAssertNotEqual(h264TrackInfo.trackID, av1TrackInfo.trackID)
    }

    func test_trackInfo_captureStartedInBackgroundWithBackgroundingSupport_reportsMuted() async throws {
        appStateAdapter.makeShared()
        appStateAdapter.stubbedState = .background
        mockVideoCapturer.stub(for: .supportsBackgrounding, with: true)
        try await startCapturingAndPublish()

        let trackInfo = subject.trackInfo(for: .allAvailable)

        XCTAssertEqual(trackInfo.count, 1)
        XCTAssertEqual(trackInfo.first?.muted, true)
        XCTAssertTrue(subject.primaryTrack.isEnabled)
    }

    func test_trackInfo_captureStartedInForegroundWithBackgroundingSupport_reportsUnmuted() async throws {
        appStateAdapter.makeShared()
        mockVideoCapturer.stub(for: .supportsBackgrounding, with: true)
        try await startCapturingAndPublish()

        let trackInfo = subject.trackInfo(for: .allAvailable)

        XCTAssertEqual(trackInfo.count, 1)
        XCTAssertEqual(trackInfo.first?.muted, false)
    }

    func test_trackInfo_allAvailable_onePublishedAndOneUnpublishedTransceivers_returnsCorrectArray() async throws {
        let h264Transceiver = try makeTransceiver(of: .video, videoOptions: .dummy(codec: .h264))
        let av1Transceiver = try makeTransceiver(of: .video, videoOptions: .dummy(codec: .av1))
        mockPeerConnection.stub(for: .addTransceiver, with: StubVariantResultProvider {
            $0 == 1 ? h264Transceiver : av1Transceiver
        })
        publishOptions = [.dummy(codec: .h264)]
        try await subject.publish()
        await fulfillment { self.mockPeerConnection.timesCalled(.addTransceiver) == 1 }
        let h264TrackId = try XCTUnwrap(h264Transceiver.sender.track?.trackId)

        try await subject.didUpdatePublishOptions(
            .dummy(video: [.dummy(codec: .av1)])
        )

        await fulfillment { self.mockPeerConnection.timesCalled(.addTransceiver) == 2 }
        let trackInfo = subject.trackInfo(for: .allAvailable)
        XCTAssertEqual(trackInfo.count, 2)
        let h264TrackInfo = try XCTUnwrap(trackInfo.first(where: { $0.trackID == h264TrackId }))
        let av1TrackInfo = try XCTUnwrap(trackInfo.first(where: { $0.trackID == av1Transceiver.sender.track?.trackId }))
        XCTAssertEqual(h264TrackInfo.trackType, .video)
        XCTAssertEqual(av1TrackInfo.trackType, .video)
    }

    func test_trackInfo_lastPublishOpions_onePublishedAndOneUnpublishedTransceivers_returnsCorrectArray() async throws {
        let h264Transceiver = try makeTransceiver(of: .video, videoOptions: .dummy(codec: .h264))
        let av1Transceiver = try makeTransceiver(of: .video, videoOptions: .dummy(codec: .av1))
        mockPeerConnection.stub(for: .addTransceiver, with: StubVariantResultProvider {
            $0 == 1 ? h264Transceiver : av1Transceiver
        })
        publishOptions = [.dummy(codec: .h264)]
        try await subject.publish()
        await fulfillment { self.mockPeerConnection.timesCalled(.addTransceiver) == 1 }
        try await subject.didUpdatePublishOptions(
            .dummy(video: [.dummy(codec: .av1)])
        )

        await fulfillment { self.mockPeerConnection.timesCalled(.addTransceiver) == 2 }
        let trackInfo = subject.trackInfo(for: .lastPublishOptions)
        XCTAssertEqual(trackInfo.count, 1)
        XCTAssertEqual(trackInfo.first?.trackType, .video)
        XCTAssertEqual(trackInfo.first?.trackID, av1Transceiver.sender.track?.trackId)
        XCTAssertEqual(trackInfo.first?.codec.name, "av1")
    }

    // MARK: - publish

    func test_publish_disabledLocalTrack_enablesAndAddsTrackAndTransceiver() async throws {
        mockPeerConnection.stub(
            for: .addTransceiver,
            with: try makeTransceiver(
                of: .video,
                videoOptions: .dummy(codec: .h264)
            )
        )
        try await subject.setUp(
            with: .init(videoOn: false),
            ownCapabilities: [.sendVideo]
        )

        try await subject.publish()

        await fulfillment { self.subject.primaryTrack.isEnabled == true }
        XCTAssertEqual(mockPeerConnection.stubbedFunctionInput[.addTransceiver]?.count, 1)
    }

    func test_publish_disabledLocalTrack_transceiverHasBeenCreated_enablesAndAddsTrack() async throws {
        let mockTransceiver = try makeTransceiver(of: .video, videoOptions: .dummy(codec: .h264))
        mockPeerConnection.stub(for: .addTransceiver, with: mockTransceiver)
        try await subject.setUp(
            with: .init(videoOn: true),
            ownCapabilities: [.sendVideo]
        )

        try await subject.publish()

        await fulfillment { self.subject.primaryTrack.isEnabled == true }
        XCTAssertTrue(subject.primaryTrack.isEnabled)
        XCTAssertTrue(mockTransceiver.sender.track?.isEnabled ?? false)
        XCTAssertEqual(mockPeerConnection.timesCalled(.addTransceiver), 1)
    }

    func test_publish_disabledLocalTrack_whenCaptureStartThrows_propagatesError() async {
        mockCaptureDeviceProvider.stub(for: .deviceForPosition, with: MockCaptureDevice())
        mockCaptureDeviceProvider.stub(for: .deviceForAVPosition, with: MockCaptureDevice())
        videoCaptureSessionProvider.activeSession = .init(
            position: .front,
            device: nil,
            localTrack: subject.primaryTrack,
            capturer: MockThrowingStreamVideoCapturer(shouldThrowOnStartCapture: true)
        )

        do {
            try await subject.publish()
            XCTFail("Expected publish() to throw when capture start fails.")
        } catch let error as MockThrowingStreamVideoCapturerError {
            XCTAssertEqual(error, .startCaptureFailed)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertEqual(mockPeerConnection.timesCalled(.addTransceiver), 0)
    }

    // MARK: - unpublish

    func test_unpublish_enabledLocalTrack_enablesAndAddsTrackAndTransceiver() async throws {
        let mockTransceiver = try makeTransceiver(of: .video, videoOptions: .dummy(codec: .h264))
        mockPeerConnection.stub(for: .addTransceiver, with: mockTransceiver)
        try await subject.setUp(
            with: .init(videoOn: true),
            ownCapabilities: [.sendVideo]
        )
        try await subject.didUpdateCallSettings(.init(videoOn: true))
        await fulfillment { mockTransceiver.sender.track?.isEnabled == true }
        XCTAssertTrue(subject.primaryTrack.isEnabled)

        try await subject.unpublish()

        await fulfillment {
            self.subject.primaryTrack.isEnabled == false && mockTransceiver.sender.track?.isEnabled == false
        }
    }

    func test_unpublish_enabledLocalTrack_stopsCapturingOnActiveSession() async throws {
        let mockCaptureDevice = MockCaptureDevice()
        mockCaptureDevice.stub(for: \.position, with: .front)
        mockCaptureDeviceProvider.stubbedFunction[.deviceForAVPosition] = mockCaptureDevice
        mockPeerConnection.stub(
            for: .addTransceiver,
            with: try makeTransceiver(of: .video, videoOptions: .dummy(codec: .h264))
        )
        try await subject.setUp(
            with: .init(videoOn: true),
            ownCapabilities: [.sendVideo]
        )
        try await subject.didUpdateCallSettings(.init(videoOn: true))
        await fulfillment { self.videoCaptureSessionProvider.activeSession?.device != nil }

        try await subject.unpublish()

        await fulfillment { self.mockVideoCapturer.timesCalled(.stopCapture) == 1 }
    }

    func test_unpublish_published_whenCaptureStopThrows_propagatesError() async throws {
        videoCaptureSessionProvider.activeSession = .init(
            position: .front,
            device: MockCaptureDevice(),
            localTrack: subject.primaryTrack,
            capturer: MockThrowingStreamVideoCapturer(shouldThrowOnStopCapture: true)
        )
        try await subject.publish()

        do {
            try await subject.unpublish()
            XCTFail("Expected unpublish() to throw when capture stop fails.")
        } catch let error as MockThrowingStreamVideoCapturerError {
            XCTAssertEqual(error, .stopCaptureFailed)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - didUpdateCameraPosition(_:)

    func test_didUpdateCameraPosition_videoCapturerWasCalledWithExpectedInput() async throws {
        try await subject.setUp(
            with: .init(videoOn: true, cameraPosition: .back),
            ownCapabilities: [.sendVideo]
        )
        try await subject.didUpdateCallSettings(.init(videoOn: true, cameraPosition: .back))
        await fulfillment { self.videoCaptureSessionProvider.activeSession?.position == .back }

        try await subject.didUpdateCameraPosition(.front)

        await fulfillment { self.videoCaptureSessionProvider.activeSession?.position == .front }
    }

    // MARK: - setVideoFilter(_:)

    func test_setVideoFilter_videoCapturerWasCalledWithExpectedInput() async throws {
        try await subject.setUp(
            with: .init(videoOn: true),
            ownCapabilities: [.sendVideo]
        )
        try await subject.didUpdateCallSettings(.init(videoOn: true))

        subject.setVideoFilter(
            .init(id: "test", name: "test", filter: { _ in fatalError() })
        )

        await fulfillment { self.mockVideoCapturer.timesCalled(.setVideoFilter) == 1 }
        XCTAssertEqual(
            mockVideoCapturer.recordedInputPayload(VideoFilter.self, for: .setVideoFilter)?.first?.id,
            "test"
        )
    }

    /// A rejoin keeps the live capture session and builds a new adapter.
    func test_setUp_captureSessionKeptAfterReconnectionInBackground_sfuWasCalledWithMuteTrue() async throws {
        simulateRejoinInBackground()

        try await subject.setUp(
            with: .init(videoOn: true),
            ownCapabilities: [.sendVideo]
        )

        await fulfillment { self.mockSFUStack.service.updateMuteStatesWasCalledWithRequest != nil }
        XCTAssertEqual(
            mockSFUStack.service.updateMuteStatesWasCalledWithRequest?
                .muteStates.first?.muted,
            true
        )
    }

    func test_publish_captureSessionKeptAfterReconnectionInBackground_muteAdapterIsActivatedOnce() async throws {
        let survivingCapturer = simulateRejoinInBackground()
        // Only the live-session guard may stop `publish()` from capturing.
        mockCaptureDeviceProvider.stubbedFunction[.deviceForAVPosition] = MockCaptureDevice()
        mockPeerConnection.stub(
            for: .addTransceiver,
            with: try makeTransceiver(of: .video, videoOptions: publishOptions[0])
        )
        try await subject.setUp(
            with: .init(videoOn: true),
            ownCapabilities: [.sendVideo]
        )
        await fulfillment { self.mockSFUStack.service.updateMuteStatesCompletedRequests.count == 1 }

        try await subject.publish()

        XCTAssertEqual(survivingCapturer.timesCalled(.supportsBackgrounding), 1)
    }

    func test_setVideoFilter_captureSessionKeptAfterReconnection_appliesFilterToSurvivingCapturer() async throws {
        let survivingCapturer = MockStreamVideoCapturer()
        let track = peerConnectionFactory.mockVideoTrack(forScreenShare: false)
        videoCaptureSessionProvider.activeSession = .init(
            position: .front,
            localTrack: track,
            capturer: survivingCapturer
        )

        try await subject.setUp(
            with: .init(videoOn: true),
            ownCapabilities: [.sendVideo]
        )

        subject.setVideoFilter(
            .init(id: "blur-background", name: "blur", filter: { _ in fatalError() })
        )

        await fulfillment { survivingCapturer.timesCalled(.setVideoFilter) == 1 }
        XCTAssertEqual(
            survivingCapturer.recordedInputPayload(VideoFilter.self, for: .setVideoFilter)?.first?.id,
            "blur-background"
        )
    }

    /// The capturer that stays open receives `nil` when the filter is cleared.
    func test_setVideoFilter_nil_captureSessionKeptAfterReconnection_clearsSurvivingCapturer() async throws {
        let survivingCapturer = MockStreamVideoCapturer()
        let track = peerConnectionFactory.mockVideoTrack(forScreenShare: false)
        videoCaptureSessionProvider.activeSession = .init(
            position: .front,
            localTrack: track,
            capturer: survivingCapturer
        )

        try await subject.setUp(
            with: .init(videoOn: true),
            ownCapabilities: [.sendVideo]
        )

        subject.setVideoFilter(nil)

        await fulfillment { survivingCapturer.timesCalled(.setVideoFilter) == 1 }
        let input = try XCTUnwrap(
            survivingCapturer.stubbedFunctionInput[.setVideoFilter]?.first
        )
        guard case .setVideoFilter(videoFilter: let videoFilter) = input else {
            XCTFail("Expected a setVideoFilter recording")
            return
        }
        XCTAssertNil(videoFilter)
    }

    // MARK: - zoom(by:)

    func test_zoom_videoCapturerWasCalledWithExpectedInput() async throws {
        try await subject.setUp(
            with: .init(videoOn: true, cameraPosition: .back),
            ownCapabilities: [.sendVideo]
        )
        try await subject.didUpdateCallSettings(.init(videoOn: true))

        try await subject.zoom(by: 10)

        XCTAssertEqual(
            mockVideoCapturer.recordedInputPayload(CGFloat.self, for: .zoom)?.last,
            10
        )
    }

    // MARK: - focus(at:)

    func test_focus_videoCapturerWasCalledWithExpectedInput() async throws {
        try await subject.setUp(
            with: .init(videoOn: true, cameraPosition: .back),
            ownCapabilities: [.sendVideo]
        )
        try await subject.didUpdateCallSettings(.init(videoOn: true))

        try await subject.focus(at: .init(x: 10, y: 30))

        XCTAssertEqual(
            mockVideoCapturer.recordedInputPayload(CGPoint.self, for: .focus)?.last,
            .init(x: 10, y: 30)
        )
    }

    // MARK: - addVideoOutput(_:)

    func test_addVideoOutput_videoCapturerWasCalledWithExpectedInput() async throws {
        try await subject.setUp(
            with: .init(videoOn: true, cameraPosition: .back),
            ownCapabilities: [.sendVideo]
        )
        try await subject.didUpdateCallSettings(.init(videoOn: true))
        let videoOutput = AVCaptureVideoDataOutput()

        try await subject.addVideoOutput(videoOutput)

        XCTAssertTrue(
            mockVideoCapturer.recordedInputPayload(AVCaptureVideoDataOutput.self, for: .addVideoOutput)?.last === videoOutput
        )
    }

    // MARK: - removeVideoOutput(_:)

    func test_removeVideoOutput_videoCapturerWasCalledWithExpectedInput() async throws {
        try await subject.setUp(
            with: .init(videoOn: true, cameraPosition: .back),
            ownCapabilities: [.sendVideo]
        )
        try await subject.didUpdateCallSettings(.init(videoOn: true))
        let videoOutput = AVCaptureVideoDataOutput()

        try await subject.removeVideoOutput(videoOutput)

        XCTAssertTrue(
            mockVideoCapturer.recordedInputPayload(AVCaptureVideoDataOutput.self, for: .removeVideoOutput)?.last === videoOutput
        )
    }

    // MARK: - addCapturePhotoOutput(_:)

    func test_addCapturePhotoOutput_videoCapturerWasCalledWithExpectedInput() async throws {
        try await subject.setUp(
            with: .init(videoOn: true, cameraPosition: .back),
            ownCapabilities: [.sendVideo]
        )
        try await subject.didUpdateCallSettings(.init(videoOn: true))
        let videoOutput = AVCapturePhotoOutput()

        try await subject.addCapturePhotoOutput(videoOutput)

        XCTAssertTrue(
            mockVideoCapturer.recordedInputPayload(AVCapturePhotoOutput.self, for: .addCapturePhotoOutput)?.last === videoOutput
        )
    }

    // MARK: - removeCapturePhotoOutput(_:)

    func test_removeCapturePhotoOutput_videoCapturerWasCalledWithExpectedInput() async throws {
        try await subject.setUp(
            with: .init(videoOn: true, cameraPosition: .back),
            ownCapabilities: [.sendVideo]
        )
        try await subject.didUpdateCallSettings(.init(videoOn: true))
        let videoOutput = AVCapturePhotoOutput()

        try await subject.removeCapturePhotoOutput(videoOutput)

        XCTAssertTrue(
            mockVideoCapturer.recordedInputPayload(AVCapturePhotoOutput.self, for: .removeCapturePhotoOutput)?.last === videoOutput
        )
    }

    // MARK: - changePublishQuality(_:)

    func test_changePublishQuality_forActiveTransceiver_transceiverWasUpdatedCorrectly() async throws {
        let transceiver = try makeTransceiver(of: .video, videoOptions: .dummy(codec: .h264))
        mockPeerConnection.stub(for: .addTransceiver, with: transceiver)
        try await subject.setUp(
            with: .init(videoOn: true, cameraPosition: .back),
            ownCapabilities: [.sendVideo]
        )
        try await subject.didUpdateCallSettings(.init(videoOn: true))
        await fulfillment { self.mockPeerConnection.timesCalled(.addTransceiver) == 1 }

        let scalabilityMode = "L2T1"

        subject.changePublishQuality(
            with: [
                .dummy(
                    codec: .dummy(name: "h264"),
                    layers: [
                        .dummy(
                            name: "q",
                            isActive: true,
                            scalabilityMode: scalabilityMode,
                            maxFramerate: 30,
                            maxBitrate: 120,
                            scaleResolutionDownBy: 2
                        )
                    ],
                    trackType: .video
                )
            ]
        )

        await fulfillment {
            transceiver
                .sender
                .parameters
                .encodings
                .filter { $0.isActive }
                .first?.rid == "q"
        }

        let activeEncoding = try XCTUnwrap(
            transceiver
                .sender
                .parameters
                .encodings
                .filter { $0.isActive }
                .first
        )
        XCTAssertEqual(activeEncoding.rid, "q")
        XCTAssertTrue(activeEncoding.isActive)
        XCTAssertEqual(activeEncoding.maxBitrateBps, 120)
        XCTAssertEqual(activeEncoding.maxFramerate, 30)
        XCTAssertEqual(activeEncoding.scaleResolutionDownBy, 2)
        XCTAssertEqual(activeEncoding.scalabilityMode, scalabilityMode)
    }

    func test_changePublishQuality_forActiveTransceiver_videoCapturerWasCalledWithCorrectDimensions() async throws {
        let transceiver = try makeTransceiver(of: .video, videoOptions: .dummy(codec: .h264))
        mockPeerConnection.stub(for: .addTransceiver, with: transceiver)
        try await subject.setUp(
            with: .init(videoOn: true, cameraPosition: .back),
            ownCapabilities: [.sendVideo]
        )
        try await subject.didUpdateCallSettings(.init(videoOn: true))
        await fulfillment { self.mockPeerConnection.timesCalled(.addTransceiver) == 1 }

        let scalabilityMode = "L2T1"

        subject.changePublishQuality(
            with: [
                .dummy(
                    codec: .dummy(name: "h264"),
                    layers: [
                        .dummy(
                            name: "q",
                            isActive: true,
                            scalabilityMode: scalabilityMode,
                            maxFramerate: 30,
                            maxBitrate: 120,
                            scaleResolutionDownBy: 2
                        )
                    ],
                    trackType: .video
                )
            ]
        )

        await fulfillment {
            self.mockVideoCapturer.timesCalled(.updateCaptureQuality) == 1
        }
    }

    func test_changePublishQuality_forInactiveTransceiver_transceiverWasUpdatedCorrectly() async throws {
        let transceiver = try makeTransceiver(of: .video, videoOptions: .dummy(codec: .h264))
        let av1Transceiver = try makeTransceiver(of: .video, videoOptions: .dummy(codec: .av1))
        mockPeerConnection.stub(for: .addTransceiver, with: StubVariantResultProvider {
            $0 == 1 ? transceiver : av1Transceiver
        })
        try await subject.setUp(
            with: .init(videoOn: true, cameraPosition: .back),
            ownCapabilities: [.sendVideo]
        )
        try await subject.didUpdateCallSettings(.init(videoOn: true))
        await fulfillment { self.mockPeerConnection.timesCalled(.addTransceiver) == 1 }
        try await subject.didUpdatePublishOptions(.dummy(video: [.dummy(codec: .av1)]))
        await fulfillment { self.mockPeerConnection.timesCalled(.addTransceiver) == 2 }

        let scalabilityMode = "L2T4"

        subject.changePublishQuality(
            with: [
                .dummy(
                    codec: .dummy(name: "av1"),
                    layers: [
                        .dummy(
                            name: "q",
                            isActive: true,
                            scalabilityMode: scalabilityMode,
                            maxFramerate: 30,
                            maxBitrate: 120,
                            scaleResolutionDownBy: 2
                        )
                    ],
                    trackType: .video
                )
            ]
        )

        await wait(for: 1)
        XCTAssertTrue(
            transceiver
                .sender
                .parameters
                .encodings
                .filter { $0.scalabilityMode == scalabilityMode }
                .isEmpty
        )
    }

    func test_publish_withDefaultDegradationPreference_senderWasUpdated() async throws {
        let videoOptions = PublishOptions.VideoPublishOptions.dummy(codec: .h264)
        publishOptions = [videoOptions]
        let transceiver = try makeTransceiver(of: .video, videoOptions: videoOptions)
        mockPeerConnection.stub(for: .addTransceiver, with: transceiver)

        try await subject.setUp(
            with: .init(videoOn: true, cameraPosition: .back),
            ownCapabilities: [.sendVideo]
        )
        try await subject.didUpdateCallSettings(.init(videoOn: true))

        await fulfillment {
            transceiver.sender.parameters.degradationPreference ==
                NSNumber(value: RTCDegradationPreference.maintainFramerate.rawValue)
        }
    }

    func test_publish_withExplicitDegradationPreference_senderWasUpdated() async throws {
        let videoOptions = PublishOptions.VideoPublishOptions.dummy(
            codec: .h264,
            degradationPreference: .balanced
        )
        publishOptions = [videoOptions]
        let transceiver = try makeTransceiver(of: .video, videoOptions: videoOptions)
        mockPeerConnection.stub(for: .addTransceiver, with: transceiver)

        try await subject.setUp(
            with: .init(videoOn: true, cameraPosition: .back),
            ownCapabilities: [.sendVideo]
        )
        try await subject.didUpdateCallSettings(.init(videoOn: true))

        await fulfillment {
            transceiver.sender.parameters.degradationPreference ==
                NSNumber(value: RTCDegradationPreference.balanced.rawValue)
        }
    }

    func test_changePublishQuality_withDegradationPreference_senderWasUpdated() async throws {
        let transceiver = try makeTransceiver(of: .video, videoOptions: .dummy(codec: .h264))
        mockPeerConnection.stub(for: .addTransceiver, with: transceiver)
        try await subject.setUp(
            with: .init(videoOn: true, cameraPosition: .back),
            ownCapabilities: [.sendVideo]
        )
        try await subject.didUpdateCallSettings(.init(videoOn: true))
        await fulfillment { self.mockPeerConnection.timesCalled(.addTransceiver) == 1 }

        subject.changePublishQuality(
            with: [
                .dummy(
                    codec: .dummy(name: "h264"),
                    layers: [
                        .dummy(
                            name: "q",
                            isActive: true,
                            maxFramerate: 30,
                            maxBitrate: 120,
                            scaleResolutionDownBy: 2
                        )
                    ],
                    trackType: .video,
                    degradationPreference: .maintainResolution
                )
            ]
        )

        await fulfillment {
            transceiver.sender.parameters.degradationPreference ==
                NSNumber(value: RTCDegradationPreference.maintainResolution.rawValue)
        }
    }

    func test_changePublishQuality_withUnspecifiedDegradationPreference_keepsSenderPreference() async throws {
        let transceiver = try makeTransceiver(of: .video, videoOptions: .dummy(codec: .h264))
        mockPeerConnection.stub(for: .addTransceiver, with: transceiver)
        try await subject.setUp(
            with: .init(videoOn: true, cameraPosition: .back),
            ownCapabilities: [.sendVideo]
        )
        try await subject.didUpdateCallSettings(.init(videoOn: true))
        await fulfillment { self.mockPeerConnection.timesCalled(.addTransceiver) == 1 }

        subject.changePublishQuality(
            with: [
                .dummy(
                    codec: .dummy(name: "h264"),
                    layers: [
                        .dummy(
                            name: "q",
                            isActive: true,
                            maxFramerate: 30,
                            maxBitrate: 120,
                            scaleResolutionDownBy: 2
                        )
                    ],
                    trackType: .video,
                    degradationPreference: .unspecified
                )
            ]
        )

        await wait(for: 1)
        XCTAssertEqual(
            transceiver.sender.parameters.degradationPreference,
            NSNumber(value: RTCDegradationPreference.maintainFramerate.rawValue)
        )
    }

    // MARK: - Private

    private func startCapturingAndPublish() async throws {
        let captureDevice = MockCaptureDevice()
        captureDevice.stub(for: \.position, with: .front)
        mockCaptureDeviceProvider.stubbedFunction[.deviceForAVPosition] = captureDevice
        let transceiver = try makeTransceiver(
            of: .video,
            videoOptions: publishOptions[0]
        )
        mockPeerConnection.stub(for: .addTransceiver, with: transceiver)
        try await subject.setUp(
            with: .init(videoOn: true),
            ownCapabilities: [.sendVideo]
        )
        try await subject.didUpdateCallSettings(.init(videoOn: true))
    }

    /// Keeps a live capture session as a rejoin does, while the app is in
    /// the background.
    @discardableResult
    private func simulateRejoinInBackground() -> MockStreamVideoCapturer {
        appStateAdapter.makeShared()
        appStateAdapter.stubbedState = .background
        let survivingCapturer = MockStreamVideoCapturer()
        survivingCapturer.stub(for: .supportsBackgrounding, with: true)
        videoCaptureSessionProvider.activeSession = .init(
            position: .front,
            device: MockCaptureDevice(),
            localTrack: peerConnectionFactory.mockVideoTrack(forScreenShare: false),
            capturer: survivingCapturer
        )
        return survivingCapturer
    }

    private func assertTrackEvent(
        isInverted: Bool = false,
        filter: @escaping @Sendable (TrackEvent) -> (String, TrackType, RTCMediaStreamTrack)? = { _ in nil },
        operation: @Sendable @escaping (LocalVideoMediaAdapter) async throws -> Void,
        validation: @Sendable @escaping (String, TrackType, RTCMediaStreamTrack) -> Void = { _, _, _ in XCTFail() }
    ) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { [weak subject] in
                try await Task.sleep(nanoseconds: 250_000_000)
                let subject = try XCTUnwrap(subject)
                try await operation(subject)
            }

            let eventReceivedExpectation = expectation(description: "")
            eventReceivedExpectation.isInverted = isInverted
            group.addTask { [spySubject, disposableBag] in
                let spySubject = try XCTUnwrap(spySubject)
                let disposableBag = try XCTUnwrap(disposableBag)
                spySubject
                    .compactMap { filter($0) }
                    .sink { id, trackType, track in
                        validation(id, trackType, track)
                        eventReceivedExpectation.fulfill()
                    }
                    .store(in: disposableBag)
            }

            group.addTask { [weak self] in
                await self?.fulfillment(of: [eventReceivedExpectation], timeout: isInverted ? 1 : defaultTimeout)
            }

            try await group.waitForAll()
        }
    }

    private func makeTransceiver(
        of type: TrackType,
        direction: RTCRtpTransceiverDirection = .sendOnly,
        streamIds: [String] = [.unique],
        videoOptions: PublishOptions.VideoPublishOptions
    ) throws -> RTCRtpTransceiver {
        if temporaryPeerConnection == nil {
            temporaryPeerConnection = try peerConnectionFactory.makePeerConnection(
                configuration: .init(),
                constraints: .defaultConstraints,
                delegate: nil
            )
        }

        return temporaryPeerConnection!.addTransceiver(
            of: type == .audio ? .audio : .video,
            init: RTCRtpTransceiverInit(
                trackType: type,
                direction: direction,
                streamIds: streamIds,
                videoOptions: videoOptions
            )
        )!
    }

    private func closePeerConnection() async throws {
        let connection = try StreamRTCPeerConnection(
            peerConnectionFactory,
            configuration: .init()
        )
        await connection.close()
        peerConnection = connection
    }
}
