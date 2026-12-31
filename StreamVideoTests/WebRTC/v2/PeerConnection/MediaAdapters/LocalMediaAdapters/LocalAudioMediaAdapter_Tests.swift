//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
@testable import StreamVideo
@preconcurrency import StreamWebRTC
@preconcurrency import XCTest

final class LocalAudioMediaAdapter_Tests: XCTestCase, @unchecked Sendable {

    private var mockStreamVideo: MockStreamVideo! = .init()
    private var mockAudioRecorder: MockStreamCallAudioRecorder! = .init()
    private var disposableBag: DisposableBag! = .init()
    private lazy var sessionId: String! = .unique
    private lazy var publishOptions: [PublishOptions.AudioPublishOptions] = []
    private lazy var peerConnectionFactory: PeerConnectionFactory! = .mock()
    private lazy var mockPeerConnection: MockRTCPeerConnection! = .init()
    private lazy var peerConnection: StreamRTCPeerConnectionProtocol! = mockPeerConnection
    private lazy var mockSFUStack: MockSFUStack! = .init()
    private lazy var spySubject: PassthroughSubject<TrackEvent, Never>! = .init()
    private lazy var e2eeContext: E2EEAttachmentContext! = .init()
    private lazy var subject: LocalAudioMediaAdapter! = .init(
        sessionID: sessionId,
        peerConnection: peerConnection,
        peerConnectionFactory: peerConnectionFactory,
        sfuAdapter: mockSFUStack.adapter,
        publishOptions: publishOptions,
        subject: spySubject,
        e2ee: e2eeContext
    )

    private var temporaryPeerConnection: RTCPeerConnection?

    override func tearDown() {
        subject = nil
        mockStreamVideo = nil
        mockAudioRecorder = nil
        spySubject = nil
        e2eeContext = nil
        mockSFUStack = nil
        mockPeerConnection = nil
        peerConnection = nil
        peerConnectionFactory = nil
        temporaryPeerConnection = nil
        disposableBag = nil
        super.tearDown()
    }

    // MARK: - closed peer connection

    func test_publish_closedDuringAdd_tracksOffAndRecorderNotStarted() async throws {
        InjectedValues[\.callAudioRecorder] = mockAudioRecorder
        publishOptions = [.dummy(codec: .opus)]
        try closeDuringAddTransceiver()

        await XCTAssertThrowsErrorAsync { try await subject.publish() }

        XCTAssertFalse(subject.primaryTrack.isEnabled)
        XCTAssertEqual(mockAudioRecorder.timesCalled(.startRecording), 0)
    }

    func test_publish_closedWithExistingTransceiver_tracksOffAndRecorderNotStarted() async throws {
        InjectedValues[\.callAudioRecorder] = mockAudioRecorder
        publishOptions = [.dummy(codec: .opus)]
        let transceiver = try makeTransceiver(of: .audio, audioOptions: publishOptions[0])
        mockPeerConnection.stub(for: .addTransceiver, with: transceiver)
        try await subject.publish()
        try await subject.unpublish()
        mockPeerConnection.close()

        await XCTAssertThrowsErrorAsync { try await subject.publish() }

        XCTAssertFalse(subject.primaryTrack.isEnabled)
        XCTAssertEqual(transceiver.sender.track?.isEnabled, false)
        XCTAssertEqual(mockAudioRecorder.timesCalled(.startRecording), 1)
    }

    func test_publish_closedPeerConnection_tracksOffAndRecorderNotStarted() async throws {
        InjectedValues[\.callAudioRecorder] = mockAudioRecorder
        publishOptions = [.dummy(codec: .opus)]
        try await closePeerConnection()

        await XCTAssertThrowsErrorAsync { try await subject.publish() }

        XCTAssertFalse(subject.primaryTrack.isEnabled)
        XCTAssertEqual(mockAudioRecorder.timesCalled(.startRecording), 0)
    }

    // MARK: - setUp(with:ownCapabilities:)

    func test_setUp_hasAudioCapabilityAndAudioOn_addsTrack() async throws {
        try await assertTrackEvent(
            filter: {
                switch $0 {
                case let .added(id, trackType, track):
                    return (id, trackType, track)
                default:
                    return nil
                }
            },
            operation: { subject in
                try await subject.setUp(
                    with: .init(audioOn: true),
                    ownCapabilities: [.sendAudio]
                )
            }
        ) { [sessionId] id, trackType, track in
            XCTAssertEqual(id, sessionId)
            XCTAssertEqual(trackType, .audio)
            XCTAssertTrue(track is RTCAudioTrack)
        }

        XCTAssertFalse(subject.primaryTrack.isEnabled)
    }

    func test_setUp_hasAudioCapabilityAudioIsOff_doesNotAddTrack() async throws {
        try await assertTrackEvent(
            isInverted: true
        ) { subject in
            try await subject.setUp(
                with: .init(audioOn: false),
                ownCapabilities: [.sendAudio]
            )
        }

        XCTAssertNotNil(subject.primaryTrack)
        XCTAssertFalse(subject.primaryTrack.isEnabled)
    }

    func test_setUp_doesNotHaveAudioCapability_doesNotAddTrack() async throws {
        try await assertTrackEvent(
            isInverted: true
        ) { subject in
            try await subject.setUp(
                with: .init(audioOn: true),
                ownCapabilities: []
            )
        }
    }

    // MARK: - didUpdateCallSettings(_:)

    func test_didUpdateCallSettings_isEnabledSameAsCallSettings_noOperation() async throws {
        try await subject.setUp(
            with: .init(audioOn: true),
            ownCapabilities: [.sendAudio]
        )

        try await subject.didUpdateCallSettings(.init(audioOn: false))

        XCTAssertNil(mockSFUStack.service.updateSubscriptionsWasCalledWithRequest)
    }

    func test_didUpdateCallSettings_speakerOnlyChange_doesNotSendMuteState() async throws {
        try await subject.setUp(
            with: .init(audioOn: true, speakerOn: true),
            ownCapabilities: [.sendAudio]
        )
        try await subject.didUpdateCallSettings(
            .init(audioOn: true, speakerOn: true)
        )
        await fulfillment {
            self.mockSFUStack.service.updateMuteStatesWasCalledWithRequest != nil
        }
        mockSFUStack.service.updateMuteStatesWasCalledWithRequest = nil

        try await subject.didUpdateCallSettings(
            .init(audioOn: true, speakerOn: false)
        )

        XCTAssertNil(mockSFUStack.service.updateMuteStatesWasCalledWithRequest)
    }

    func test_didUpdateCallSettings_isEnabledFalseCallSettingsTrue_SFUWasCalled() async throws {
        try await subject.setUp(
            with: .init(audioOn: true),
            ownCapabilities: [.sendAudio]
        )

        try await subject.didUpdateCallSettings(.init(audioOn: true))
        await fulfillment { self.mockSFUStack.service.updateMuteStatesWasCalledWithRequest != nil }

        let request = try XCTUnwrap(mockSFUStack.service.updateMuteStatesWasCalledWithRequest)
        XCTAssertEqual(request.sessionID, sessionId)
        XCTAssertEqual(request.muteStates.count, 1)
        XCTAssertEqual(request.muteStates[0].trackType, .audio)
        XCTAssertFalse(request.muteStates[0].muted)
    }

    func test_didUpdateCallSettings_isEnabledFalseCallSettingsTrue_trackWasAdded() async throws {
        try await subject.setUp(
            with: .init(audioOn: false),
            ownCapabilities: [.sendAudio]
        )

        try await assertTrackEvent {
            switch $0 {
            case let .added(id, trackType, track):
                return (id, trackType, track)
            default:
                return nil
            }
        } operation: { subject in
            try await subject.didUpdateCallSettings(.init(audioOn: true))
        } validation: { [sessionId] id, trackType, track in
            XCTAssertEqual(id, sessionId)
            XCTAssertEqual(trackType, .audio)
            XCTAssertTrue(track is RTCAudioTrack)
        }
    }

    func test_didUpdateCallSettings_isEnabledTrueCallSettingsFalse_SFUWasCalled() async throws {
        try await subject.setUp(
            with: .init(audioOn: true),
            ownCapabilities: [.sendAudio]
        )
        subject.primaryTrack.isEnabled = true

        try await subject.didUpdateCallSettings(.init(audioOn: false))
        await fulfillment { self.mockSFUStack.service.updateMuteStatesWasCalledWithRequest != nil }

        let request = try XCTUnwrap(mockSFUStack.service.updateMuteStatesWasCalledWithRequest)
        XCTAssertEqual(request.sessionID, sessionId)
        XCTAssertEqual(request.muteStates.count, 1)
        XCTAssertEqual(request.muteStates[0].trackType, .audio)
        XCTAssertTrue(request.muteStates[0].muted)
    }

    func test_didUpdateCallSettings_muteRequestFails_localTracksAreDisabled(
    ) async throws {
        publishOptions = [.dummy(codec: .opus)]
        let transceiver = try makeTransceiver(
            of: .audio,
            audioOptions: publishOptions[0]
        )
        mockPeerConnection.stub(for: .addTransceiver, with: transceiver)
        try await subject.setUp(
            with: .init(audioOn: true),
            ownCapabilities: [.sendAudio]
        )
        try await subject.didUpdateCallSettings(.init(audioOn: true))
        let senderTrack = try XCTUnwrap(transceiver.sender.track)
        XCTAssertTrue(subject.primaryTrack.isEnabled)
        XCTAssertTrue(senderTrack.isEnabled)

        var response = Stream_Video_Sfu_Signal_UpdateMuteStatesResponse()
        response.error.code = .requestValidationFailed
        response.error.message = "Mute request failed"
        mockSFUStack.service.stub(for: .updateTrackMuteState, with: response)

        let error = await XCTAssertThrowsErrorAsync {
            try await subject.didUpdateCallSettings(.init(audioOn: false))
        }

        XCTAssertEqual(error as? Stream_Video_Sfu_Models_Error, response.error)
        XCTAssertFalse(subject.primaryTrack.isEnabled)
        XCTAssertFalse(senderTrack.isEnabled)
        XCTAssertFalse(mockAudioRecorder.isRecording)
        XCTAssertEqual(
            mockSFUStack.service.updateMuteStatesWasCalledWithRequest?
                .muteStates.first?.muted,
            true
        )

        mockSFUStack.service.stub(
            for: .updateTrackMuteState,
            with: Stream_Video_Sfu_Signal_UpdateMuteStatesResponse()
        )
        try await subject.didUpdateCallSettings(.init(audioOn: true))

        XCTAssertTrue(subject.primaryTrack.isEnabled)
        XCTAssertTrue(senderTrack.isEnabled)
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
                with: .init(audioOn: true),
                ownCapabilities: [.sendAudio]
            )
        } validation: { [sessionId] id, trackType, track in
            XCTAssertEqual(id, sessionId)
            XCTAssertEqual(trackType, .audio)
            XCTAssertTrue(track is RTCAudioTrack)
        }
        try await subject.didUpdateCallSettings(.init(audioOn: false))
        await fulfillment { self.subject.primaryTrack.isEnabled == false }

        try await assertTrackEvent(isInverted: true) {
            switch $0 {
            case let .added(id, trackType, track):
                return (id, trackType, track)
            default:
                return nil
            }
        } operation: { subject in
            try await subject.didUpdateCallSettings(.init(audioOn: true))
        }

        await fulfillment { self.subject.primaryTrack.isEnabled == true }
    }

    func test_didUpdateCallSettings_musicMuteUnmute_unpublishesAndRepublishes(
    ) async throws {
        try await subject.setUp(
            with: .init(audioOn: true),
            ownCapabilities: [.sendAudio]
        )
        try await subject.didUpdateCallSettings(.init(audioOn: true))
        await fulfillment { self.subject.primaryTrack.isEnabled }
        await subject.setMaxBitrate(for: .musicHighQuality)
        mockSFUStack.service.updateMuteStatesWasCalledWithRequest = nil

        try await subject.didUpdateCallSettings(.init(audioOn: false))
        await fulfillment { self.subject.primaryTrack.isEnabled == false }

        let muteRequest = try XCTUnwrap(
            mockSFUStack.service.updateMuteStatesWasCalledWithRequest
        )
        XCTAssertTrue(muteRequest.muteStates[0].muted)

        mockSFUStack.service.updateMuteStatesWasCalledWithRequest = nil
        try await subject.didUpdateCallSettings(.init(audioOn: true))
        await fulfillment { self.subject.primaryTrack.isEnabled }

        let unmuteRequest = try XCTUnwrap(
            mockSFUStack.service.updateMuteStatesWasCalledWithRequest
        )
        XCTAssertFalse(unmuteRequest.muteStates[0].muted)
    }

    func test_didUpdateCallSettings_musicUnmute_publishesIfTrackDisabled(
    ) async throws {
        try await subject.setUp(
            with: .init(audioOn: false),
            ownCapabilities: [.sendAudio]
        )
        await subject.setMaxBitrate(for: .musicHighQuality)

        try await subject.didUpdateCallSettings(.init(audioOn: true))

        await fulfillment { self.subject.primaryTrack.isEnabled }
        let request = try XCTUnwrap(
            mockSFUStack.service.updateMuteStatesWasCalledWithRequest
        )
        XCTAssertFalse(request.muteStates[0].muted)
    }

    // MARK: - didUpdateOwnCapabilities

    func test_didUpdateOwnCapabilities_addsAudioCapability_trackCanBeRegistered() async throws {
        try await assertTrackEvent(
            isInverted: true
        ) { subject in
            try await subject.setUp(
                with: .init(audioOn: true),
                ownCapabilities: []
            )
        }

        subject.didUpdateOwnCapabilities([.sendAudio])

        try await assertTrackEvent {
            switch $0 {
            case let .added(id, trackType, track):
                return (id, trackType, track)
            default:
                return nil
            }
        } operation: { subject in
            try await subject.didUpdateCallSettings(.init(audioOn: true))
        } validation: { id, trackType, track in
            XCTAssertEqual(id, self.sessionId)
            XCTAssertEqual(trackType, .audio)
            XCTAssertTrue(track is RTCAudioTrack)
        }

        await fulfillment { self.subject.primaryTrack.isEnabled }
        await fulfillment {
            self.mockSFUStack.service.updateMuteStatesWasCalledWithRequest != nil
        }
        let request = try XCTUnwrap(
            mockSFUStack.service.updateMuteStatesWasCalledWithRequest
        )
        XCTAssertEqual(request.sessionID, sessionId)
        XCTAssertFalse(request.muteStates[0].muted)
    }

    func test_didUpdateOwnCapabilities_sendAudioRevoked_localTrackIsDisabled(
    ) async throws {
        try await subject.setUp(
            with: .init(audioOn: true),
            ownCapabilities: [.sendAudio]
        )
        try await subject.didUpdateCallSettings(.init(audioOn: true))
        await fulfillment { self.subject.primaryTrack.isEnabled }

        mockSFUStack.service.updateMuteStatesWasCalledWithRequest = nil
        subject.didUpdateOwnCapabilities([])
        try await subject.didUpdateCallSettings(.init(audioOn: false))

        await fulfillment { self.mockSFUStack.service.updateMuteStatesWasCalledWithRequest == nil }
        XCTAssertNil(mockSFUStack.service.updateMuteStatesWasCalledWithRequest)
        XCTAssertFalse(subject.primaryTrack.isEnabled)

        try await subject.didUpdateCallSettings(.init(audioOn: true))

        XCTAssertFalse(subject.primaryTrack.isEnabled)
        XCTAssertNil(mockSFUStack.service.updateMuteStatesWasCalledWithRequest)
    }

    // MARK: - didUpdatePublishOptions

    func test_didUpdatePublishOptions_primaryTrackIsNotEnabled_nothingHappens() async throws {
        subject.primaryTrack.isEnabled = false
        try await subject.didUpdatePublishOptions(
            .dummy(
                audio: [.dummy(codec: .opus)]
            )
        )

        XCTAssertEqual(mockPeerConnection.timesCalled(.addTransceiver), 0)
    }

    func test_didUpdatePublishOptions_primaryTrackIsEnabled_currentlyPublishedTransceiveExists_noTransceiverWasAdded() async throws {
        publishOptions = [.dummy(codec: .opus)]
        try publishOptions.forEach { publishOption in
            mockPeerConnection.stub(
                for: .addTransceiver,
                with: try makeTransceiver(of: .audio, audioOptions: publishOption)
            )
        }
        subject.primaryTrack.isEnabled = true

        try await subject.didUpdatePublishOptions(.init(audio: publishOptions))

        await wait(for: 2)
        XCTAssertEqual(mockPeerConnection.timesCalled(.addTransceiver), 1)
    }

    func test_didUpdatePublishOptions_primaryTrackIsEnabled_currentlyPublishedTransceiverDoesNotExist_transceiverWasAdded(
    ) async throws {
        publishOptions = [.dummy(codec: .opus)]
        subject.primaryTrack.isEnabled = true

        try await subject.didUpdatePublishOptions(.init(audio: publishOptions))

        await fulfillment { self.mockPeerConnection.timesCalled(.addTransceiver) == 1 }
    }

    func test_publish_withE2EEManager_encryptsSender() async throws {
        let mockE2EE = MockE2EEManager()
        e2eeContext.manager = mockE2EE
        publishOptions = [.dummy(codec: .opus)]
        try publishOptions.forEach { publishOption in
            mockPeerConnection.stub(
                for: .addTransceiver,
                with: try makeTransceiver(of: .audio, audioOptions: publishOption)
            )
        }

        try await subject.publish()

        await fulfillment { mockE2EE.encryptCalls.count == 1 }
        XCTAssertEqual(mockE2EE.encryptCalls.first?.codec, "opus")
        XCTAssertEqual(mockE2EE.encryptCalls.first?.trackType, .audio)
    }

    func test_publish_encryptThrows_doesNotAnnounceTrack() async throws {
        let mockE2EE = MockE2EEManager()
        mockE2EE.encryptError = ClientError("E2EE encrypt attach failed.")
        e2eeContext.manager = mockE2EE
        publishOptions = [.dummy(codec: .opus)]
        let transceiver = try makeTransceiver(
            of: .audio,
            audioOptions: .dummy(codec: .opus)
        )
        mockPeerConnection.stub(for: .addTransceiver, with: transceiver)

        _ = await XCTAssertThrowsErrorAsync {
            try await subject.publish()
        }

        XCTAssertEqual(mockE2EE.encryptCalls.count, 1)
        XCTAssertFalse(subject.primaryTrack.isEnabled)
        XCTAssertTrue(subject.trackInfo(for: .allAvailable).isEmpty)
        XCTAssertTrue(subject.trackInfo(for: .lastPublishOptions).isEmpty)
        XCTAssertNil(transceiver.sender.track)
    }

    func test_didUpdatePublishOptions_primaryTrackIsEnabled_newTransceiverAddedForNewPublishOption() async throws {
        publishOptions = [.dummy(id: 0, codec: .opus)]
        try publishOptions.forEach { publishOption in
            mockPeerConnection.stub(
                for: .addTransceiver,
                with: try makeTransceiver(of: .audio, audioOptions: publishOption)
            )
        }
        // We call publish to simulate the publishing flow that will create
        // all necessary transceveivers on the PeerConnection
        try await subject.publish()
        await fulfillment { self.mockPeerConnection.timesCalled(.addTransceiver) == 1 }

        try await subject.didUpdatePublishOptions(
            .dummy(
                audio: [.dummy(id: 1, codec: .red)]
            )
        )

        await fulfillment { self.mockPeerConnection.timesCalled(.addTransceiver) == 2 }
    }

    func test_didUpdatePublishOptions_primaryTrackIsEnabled_existingTransceiverNotInPublishOptionsGetsTrackNullified() async throws {
        publishOptions = [.dummy(codec: .opus)]
        let opusTransceiver = try makeTransceiver(of: .audio, audioOptions: .dummy(codec: .opus))
        let redTransceiver = try makeTransceiver(of: .audio, audioOptions: .dummy(codec: .red))
        mockPeerConnection.stub(for: .addTransceiver, with: opusTransceiver)
        try await subject.publish()
        await fulfillment { opusTransceiver.sender.track != nil }
        mockPeerConnection.stub(for: .addTransceiver, with: redTransceiver)

        try await subject.didUpdatePublishOptions(
            .dummy(
                audio: [.dummy(codec: .red)]
            )
        )

        await fulfillment { opusTransceiver.sender.track == nil }
    }

    // MARK: - trackInfo

    func test_trackInfo_noPublishedTransceivers_returnsEmptyArray() {
        XCTAssertTrue(subject.trackInfo(for: .allAvailable).isEmpty)
    }

    func test_trackInfo_allAvailable_twoPublishedTransceivers_returnsCorrectArray() async throws {
        // Note: Any call to the addTransceiver method will return the same
        // object reference. However, for this test case's needs the mock
        // below is sufficient.
        mockPeerConnection.stub(
            for: .addTransceiver,
            with: StubVariantResultProvider {
                try! self.makeTransceiver(of: .audio, audioOptions: .dummy(codec: $0 == 0 ? .opus : .red))
            }
        )
        publishOptions = [
            .dummy(codec: .opus),
            .dummy(codec: .red)
        ]
        try await subject.publish()
        await fulfillment { self.mockPeerConnection.timesCalled(.addTransceiver) == 2 }

        let trackInfo = subject.trackInfo(for: .allAvailable)
        let opusTrackInfo = try XCTUnwrap(trackInfo.first { $0.codec.name == "opus" })
        let redTrackInfo = try XCTUnwrap(trackInfo.first { $0.codec.name == "red" })

        XCTAssertEqual(trackInfo.count, 2)
        XCTAssertEqual(opusTrackInfo.trackType, .audio)
        XCTAssertFalse(opusTrackInfo.muted)
        XCTAssertEqual(opusTrackInfo.codec.name, "opus")
        XCTAssertEqual(redTrackInfo.trackType, .audio)
        XCTAssertFalse(redTrackInfo.muted)
        XCTAssertEqual(redTrackInfo.codec.name, "red")
    }

    func test_trackInfo_allAvailable_onePublishedAndOneUnpublishedTransceivers_returnsCorrectArray() async throws {
        let opusTransceiver = try makeTransceiver(of: .audio, audioOptions: .dummy(codec: .opus))
        let redTransceiver = try makeTransceiver(of: .audio, audioOptions: .dummy(codec: .red))
        mockPeerConnection.stub(for: .addTransceiver, with: StubVariantResultProvider {
            $0 == 1 ? opusTransceiver : redTransceiver
        })
        publishOptions = [.dummy(codec: .opus)]
        try await subject.publish()
        await fulfillment { self.mockPeerConnection.timesCalled(.addTransceiver) == 1 }
        let opusTrackId = try XCTUnwrap(opusTransceiver.sender.track?.trackId)

        try await subject.didUpdatePublishOptions(
            .dummy(audio: [.dummy(codec: .red)])
        )

        await fulfillment { self.mockPeerConnection.timesCalled(.addTransceiver) == 2 }
        let trackInfo = subject.trackInfo(for: .allAvailable)
        XCTAssertEqual(trackInfo.count, 2)
        let opusTrackInfo = try XCTUnwrap(trackInfo.first(where: { $0.trackID == opusTrackId }))
        let redTrackInfo = try XCTUnwrap(trackInfo.first(where: { $0.trackID == redTransceiver.sender.track?.trackId }))
        XCTAssertEqual(opusTrackInfo.trackType, .audio)
        XCTAssertEqual(redTrackInfo.trackType, .audio)
    }

    func test_trackInfo_lastPublishOpions_onePublishedAndOneUnpublishedTransceivers_returnsCorrectArray() async throws {
        let opusTransceiver = try makeTransceiver(of: .audio, audioOptions: .dummy(codec: .opus))
        let redTransceiver = try makeTransceiver(of: .audio, audioOptions: .dummy(codec: .red))
        mockPeerConnection.stub(for: .addTransceiver, with: StubVariantResultProvider {
            $0 == 1 ? opusTransceiver : redTransceiver
        })
        publishOptions = [.dummy(codec: .opus)]
        try await subject.publish()
        await fulfillment { self.mockPeerConnection.timesCalled(.addTransceiver) == 1 }
        try await subject.didUpdatePublishOptions(
            .dummy(audio: [.dummy(codec: .red)])
        )

        await fulfillment { self.mockPeerConnection.timesCalled(.addTransceiver) == 2 }
        let trackInfo = subject.trackInfo(for: .lastPublishOptions)
        XCTAssertEqual(trackInfo.count, 1)
        XCTAssertEqual(trackInfo.first?.trackType, .audio)
        XCTAssertEqual(trackInfo.first?.trackID, redTransceiver.sender.track?.trackId)
        XCTAssertEqual(trackInfo.first?.codec.name, "red")
    }

    // MARK: - publish

    func test_publish_disabledLocalTrack_withOnePublishOption_enablesAndAddsTrackAndTransceiver() async throws {
        publishOptions = [.dummy(codec: .opus)]

        try publishOptions.forEach { publishOption in
            mockPeerConnection.stub(
                for: .addTransceiver,
                with: try makeTransceiver(of: .audio, audioOptions: publishOption)
            )
        }

        try await subject.setUp(
            with: .init(audioOn: false),
            ownCapabilities: [.sendAudio]
        )

        try await subject.publish()

        await fulfillment { self.subject.primaryTrack.isEnabled == true }
        XCTAssertEqual(mockPeerConnection.stubbedFunctionInput[.addTransceiver]?.count, 1)
        let addTransceiverPayloadType = (
            trackType: TrackType,
            track: RTCMediaStreamTrack,
            transceiverInit: RTCRtpTransceiverInit
        ).self
        let transceiverCall = try XCTUnwrap(
            mockPeerConnection.recordedInputPayload(addTransceiverPayloadType, for: .addTransceiver)?.first
        )
        XCTAssertNotEqual(transceiverCall.track.trackId, subject.primaryTrack.trackId)
        XCTAssertEqual(transceiverCall.track.kind, subject.primaryTrack.kind)
        XCTAssertEqual(transceiverCall.trackType, .audio)
        XCTAssertFalse(mockAudioRecorder.isRecording)
    }

    // MARK: - unpublish

    func test_unpublish_enabledLocalTrack_enablesAndAddsTrackAndTransceiver() async throws {
        publishOptions = [.dummy(codec: .opus)]
        try publishOptions.forEach { publishOption in
            mockPeerConnection.stub(
                for: .addTransceiver,
                with: try makeTransceiver(of: .audio, audioOptions: publishOption)
            )
        }
        try await subject.setUp(
            with: .init(audioOn: true),
            ownCapabilities: [.sendAudio]
        )
        try await subject.publish()
        await fulfilmentInMainActor { self.subject.primaryTrack.isEnabled == true }

        try await subject.unpublish()

        await fulfilmentInMainActor { self.subject.primaryTrack.isEnabled == false }
        let transceiver = try XCTUnwrap(
            mockPeerConnection.stubbedFunction[.addTransceiver] as? RTCRtpTransceiver
        )
        XCTAssertNotEqual(transceiver.sender.track?.trackId, subject.primaryTrack.trackId)
        XCTAssertEqual(transceiver.sender.track?.kind, subject.primaryTrack.kind)
        XCTAssertFalse(transceiver.sender.track?.isEnabled ?? true)
        XCTAssertFalse(mockAudioRecorder.isRecording)
    }

    // MARK: - setMaxBitrate

    func test_publish_defaultProfile_doesNotSetSenderBitrate() async throws {
        publishOptions = [
            .init(
                id: 0,
                codec: .opus,
                bitrate: 64000,
                bitrateProfiles: [.musicHighQuality: 128_000]
            )
        ]
        let transceiver = try makeTransceiver(
            of: .audio,
            audioOptions: publishOptions[0]
        )
        mockPeerConnection.stub(for: .addTransceiver, with: transceiver)

        try await subject.publish()
        await fulfillment {
            self.mockPeerConnection.timesCalled(.addTransceiver) == 1
        }

        XCTAssertNil(
            transceiver.sender.parameters.encodings.first?.maxBitrateBps
        )
    }

    func test_setMaxBitrate_updatesSenderEncodings() async throws {
        publishOptions = [
            .init(
                id: 0,
                codec: .opus,
                bitrate: 64000,
                bitrateProfiles: [.musicHighQuality: 128_000]
            )
        ]
        let transceiver = try makeTransceiver(of: .audio, audioOptions: publishOptions[0])
        mockPeerConnection.stub(for: .addTransceiver, with: transceiver)
        try await subject.publish()
        await fulfillment { self.mockPeerConnection.timesCalled(.addTransceiver) == 1 }

        await subject.setMaxBitrate(for: .musicHighQuality)

        XCTAssertEqual(transceiver.sender.parameters.encodings.first?.maxBitrateBps, 128_000)
    }

    func test_setMaxBitrate_appliesEachCodecProfileAndRestoresItsCap() async throws {
        publishOptions = [
            .init(
                id: 0,
                codec: .opus,
                bitrate: 64000,
                bitrateProfiles: [
                    .voiceStandard: 56000,
                    .musicHighQuality: 128_000
                ]
            ),
            .init(
                id: 1,
                codec: .red,
                bitrate: 48000,
                bitrateProfiles: [.musicHighQuality: 96000]
            )
        ]
        let transceivers = try publishOptions.map {
            try makeTransceiver(of: .audio, audioOptions: $0)
        }
        mockPeerConnection.stub(
            for: .addTransceiver,
            with: StubVariantResultProvider { transceivers[$0 - 1] }
        )
        try await subject.publish()
        await fulfillment {
            self.mockPeerConnection.timesCalled(.addTransceiver) == 2
        }

        await subject.setMaxBitrate(for: .musicHighQuality)

        XCTAssertEqual(
            transceivers[0].sender.parameters.encodings.first?.maxBitrateBps,
            128_000
        )
        XCTAssertEqual(
            transceivers[1].sender.parameters.encodings.first?.maxBitrateBps,
            96000
        )

        await subject.setMaxBitrate(for: .voiceStandard)

        XCTAssertEqual(
            transceivers[0].sender.parameters.encodings.first?.maxBitrateBps,
            56000
        )
        XCTAssertEqual(
            transceivers[1].sender.parameters.encodings.first?.maxBitrateBps,
            48000
        )
    }

    func test_setMaxBitrate_zeroClearsMaxBitrateBps() async throws {
        publishOptions = [
            .init(
                id: 0,
                codec: .opus,
                bitrate: 0,
                bitrateProfiles: [.musicHighQuality: 128_000]
            )
        ]
        let transceiver = try makeTransceiver(of: .audio, audioOptions: publishOptions[0])
        mockPeerConnection.stub(for: .addTransceiver, with: transceiver)
        try await subject.publish()
        await fulfillment { self.mockPeerConnection.timesCalled(.addTransceiver) == 1 }

        await subject.setMaxBitrate(for: .musicHighQuality)
        await subject.setMaxBitrate(for: .voiceStandard)

        XCTAssertNil(transceiver.sender.parameters.encodings.first?.maxBitrateBps)
    }

    func test_setMaxBitrate_beforePublish_appliesCapToNewTransceiver(
    ) async throws {
        publishOptions = [
            .init(
                id: 0,
                codec: .opus,
                bitrate: 64000,
                bitrateProfiles: [.musicHighQuality: 128_000]
            )
        ]
        let transceiver = try makeTransceiver(
            of: .audio,
            audioOptions: publishOptions[0]
        )
        mockPeerConnection.stub(for: .addTransceiver, with: transceiver)

        await subject.setMaxBitrate(for: .musicHighQuality)
        try await subject.publish()
        await fulfillment {
            self.mockPeerConnection.timesCalled(.addTransceiver) == 1
        }

        XCTAssertEqual(
            transceiver.sender.parameters.encodings.first?.maxBitrateBps,
            128_000
        )
    }

    func test_setMaxBitrate_beforeDidUpdatePublishOptions_appliesCapToNewTransceiver(
    ) async throws {
        publishOptions = [
            .init(
                id: 0,
                codec: .opus,
                bitrate: 64000,
                bitrateProfiles: [.musicHighQuality: 128_000]
            )
        ]
        let opusTransceiver = try makeTransceiver(
            of: .audio,
            audioOptions: publishOptions[0]
        )
        mockPeerConnection.stub(for: .addTransceiver, with: opusTransceiver)
        try await subject.publish()
        await fulfillment {
            self.mockPeerConnection.timesCalled(.addTransceiver) == 1
        }

        await subject.setMaxBitrate(for: .musicHighQuality)

        let redOptions = PublishOptions.AudioPublishOptions(
            id: 1,
            codec: .red,
            bitrate: 48000,
            bitrateProfiles: [.musicHighQuality: 96000]
        )
        let redTransceiver = try makeTransceiver(
            of: .audio,
            audioOptions: redOptions
        )
        mockPeerConnection.stub(for: .addTransceiver, with: redTransceiver)
        try await subject.didUpdatePublishOptions(
            .dummy(audio: [publishOptions[0], redOptions])
        )
        await fulfillment {
            self.mockPeerConnection.timesCalled(.addTransceiver) == 2
        }

        XCTAssertEqual(
            redTransceiver.sender.parameters.encodings.first?.maxBitrateBps,
            96000
        )
    }

    func test_setMaxBitrate_publishOptionsProfileMapChange_usesCurrentBitrate(
    ) async throws {
        let initial = PublishOptions.AudioPublishOptions(
            id: 0,
            codec: .opus,
            bitrate: 64000,
            bitrateProfiles: [.musicHighQuality: 128_000]
        )
        publishOptions = [initial]
        let transceiver = try makeTransceiver(
            of: .audio,
            audioOptions: initial
        )
        mockPeerConnection.stub(for: .addTransceiver, with: transceiver)
        try await subject.publish()
        await fulfillment {
            self.mockPeerConnection.timesCalled(.addTransceiver) == 1
        }
        await subject.setMaxBitrate(for: .musicHighQuality)
        XCTAssertEqual(
            transceiver.sender.parameters.encodings.first?.maxBitrateBps,
            128_000
        )

        let updated = PublishOptions.AudioPublishOptions(
            id: 0,
            codec: .opus,
            bitrate: 64000,
            bitrateProfiles: [.musicHighQuality: 192_000]
        )
        try await subject.didUpdatePublishOptions(.dummy(audio: [updated]))

        await fulfillment {
            transceiver.sender.parameters.encodings.first?.maxBitrateBps
                == 192_000
        }
    }

    func test_setMaxBitrate_musicHighQuality_whilePublished_replacesSenderTrack(
    ) async throws {
        publishOptions = [
            .init(id: 0, codec: .opus, bitrate: 64000)
        ]
        let transceiver = try makeTransceiver(
            of: .audio,
            audioOptions: publishOptions[0]
        )
        mockPeerConnection.stub(for: .addTransceiver, with: transceiver)
        try await subject.publish()
        await fulfillment {
            self.mockPeerConnection.timesCalled(.addTransceiver) == 1
        }
        let publishedTrackId = try XCTUnwrap(transceiver.sender.track?.trackId)
        let publishedPrimaryId = subject.primaryTrack.trackId

        await subject.setMaxBitrate(for: .musicHighQuality)

        XCTAssertNotEqual(subject.primaryTrack.trackId, publishedPrimaryId)
        XCTAssertNotEqual(
            transceiver.sender.track?.trackId,
            publishedTrackId
        )
        XCTAssertTrue(subject.primaryTrack.isEnabled)
        XCTAssertEqual(transceiver.sender.track?.isEnabled, true)
    }

    func test_setMaxBitrate_voiceHighQuality_doesNotReplaceTrack() async throws {
        publishOptions = [
            .init(id: 0, codec: .opus, bitrate: 64000)
        ]
        let transceiver = try makeTransceiver(
            of: .audio,
            audioOptions: publishOptions[0]
        )
        mockPeerConnection.stub(for: .addTransceiver, with: transceiver)
        try await subject.publish()
        await fulfillment {
            self.mockPeerConnection.timesCalled(.addTransceiver) == 1
        }
        let publishedPrimaryId = subject.primaryTrack.trackId
        let publishedTrackId = try XCTUnwrap(transceiver.sender.track?.trackId)

        await subject.setMaxBitrate(for: .voiceHighQuality)

        XCTAssertEqual(subject.primaryTrack.trackId, publishedPrimaryId)
        XCTAssertEqual(transceiver.sender.track?.trackId, publishedTrackId)
    }

    func test_setMaxBitrate_voiceStandard_afterMusic_replacesSenderTrack(
    ) async throws {
        publishOptions = [
            .init(id: 0, codec: .opus, bitrate: 64000)
        ]
        let transceiver = try makeTransceiver(
            of: .audio,
            audioOptions: publishOptions[0]
        )
        mockPeerConnection.stub(for: .addTransceiver, with: transceiver)
        try await subject.publish()
        await fulfillment {
            self.mockPeerConnection.timesCalled(.addTransceiver) == 1
        }
        await subject.setMaxBitrate(for: .musicHighQuality)
        let musicPrimaryId = subject.primaryTrack.trackId
        let musicTrackId = try XCTUnwrap(transceiver.sender.track?.trackId)

        await subject.setMaxBitrate(for: .voiceStandard)

        XCTAssertNotEqual(subject.primaryTrack.trackId, musicPrimaryId)
        XCTAssertNotEqual(transceiver.sender.track?.trackId, musicTrackId)
        XCTAssertTrue(subject.primaryTrack.isEnabled)
    }

    // MARK: - Private

    private func assertTrackEvent(
        isInverted: Bool = false,
        filter: @escaping @Sendable (TrackEvent) -> (String, TrackType, RTCMediaStreamTrack)? = { _ in nil },
        operation: @Sendable @escaping (LocalAudioMediaAdapter) async throws -> Void,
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
                await self?.fulfillment(
                    of: [eventReceivedExpectation],
                    timeout: isInverted ? 1 : defaultTimeout
                )
            }

            try await group.waitForAll()
        }
    }

    private func assertEqualAsync<T: Equatable>(
        _ expression: @autoclosure () async throws -> T,
        _ expected: @autoclosure () async throws -> T,
        file: StaticString = #file,
        line: UInt = #line
    ) async rethrows {
        let value = try await expression()
        let expectedValue = try await expected()
        XCTAssertEqual(value, expectedValue, file: file, line: line)
    }

    private func makeTransceiver(
        of type: TrackType,
        direction: RTCRtpTransceiverDirection = .sendOnly,
        streamIds: [String] = [.unique],
        audioOptions: PublishOptions.AudioPublishOptions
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
                direction: direction,
                streamIds: streamIds,
                audioOptions: audioOptions
            )
        )!
    }

    private func closeDuringAddTransceiver() throws {
        let transceiver = try makeTransceiver(of: .audio, audioOptions: publishOptions[0])
        mockPeerConnection.stub(
            for: .addTransceiver,
            with: StubVariantResultProvider { [mockPeerConnection] _ in
                mockPeerConnection?.close()
                return transceiver
            }
        )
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
