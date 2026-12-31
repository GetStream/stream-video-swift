//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Combine
@testable import StreamVideo
import StreamWebRTC
@preconcurrency import XCTest

final class WebRTCStateAdapter_Tests: XCTestCase, @unchecked Sendable {

    private nonisolated(unsafe) static var videoConfig: VideoConfig! = .dummy()

    private lazy var user: User! = .dummy()
    private lazy var apiKey: String! = .unique
    private lazy var callCid: String! = .unique
    private lazy var callSettings: CallSettings! = .default
    private lazy var mockAudioDeviceModuleSource: MockRTCAudioDeviceModule! = .init()
    private lazy var mockPeerConnectionFactory: PeerConnectionFactory! = .build(
        audioProcessingModule: Self.videoConfig.audioProcessingModule,
        audioDeviceModuleSource: mockAudioDeviceModuleSource
    )
    private lazy var rtcPeerConnectionCoordinatorFactory: MockRTCPeerConnectionCoordinatorFactory! =
        .init(peerConnectionFactory: mockPeerConnectionFactory)
    private lazy var mockPermissions: MockPermissionsStore! = .init()
    private lazy var mockAudioStore: MockRTCAudioStore! = .init()
    private lazy var mockClientEventReporter: MockClientEventReporter! = .init()
    private lazy var stageSubject: CurrentValueSubject<
        WebRTCCoordinator.StateMachine.Stage.ID,
        Never
    >! = .init(.idle)
    private lazy var subject: WebRTCStateAdapter! = .init(
        user: user,
        apiKey: apiKey,
        callCid: callCid,
        videoConfig: Self.videoConfig,
        callSettings: callSettings,
        peerConnectionFactory: mockPeerConnectionFactory,
        clientEventReporter: mockClientEventReporter,
        rtcPeerConnectionCoordinatorFactory: rtcPeerConnectionCoordinatorFactory,
        stagePublisher: stageSubject.eraseToAnyPublisher()
    )
    private var temporaryPeerConnection: RTCPeerConnection?

    // MARK: - Lifecycle

    override func setUp() {
        super.setUp()
        mockAudioStore.makeShared()
        _ = mockPermissions
    }

    override func tearDown() async throws {
        await subject.cleanUp()
        Self.videoConfig.audioProcessingModule.setAudioFilter(nil)
        try await mockAudioStore.dismantle()
        mockPermissions.dismantle()
        subject = nil
        callSettings = nil
        mockPermissions = nil
        mockClientEventReporter = nil
        stageSubject = nil
        callCid = nil
        apiKey = nil
        user = nil
        mockPeerConnectionFactory = nil
        mockAudioDeviceModuleSource = nil
        temporaryPeerConnection = nil
        try await super.tearDown()
    }

    override class func tearDown() {
        videoConfig = nil
        super.tearDown()
    }

    // MARK: - init

    func test_init_callSettingsWereSetCorrectly() async {
        let callSettings = CallSettings(
            audioOn: false,
            videoOn: false,
            cameraPosition: .back
        )
        self.callSettings = callSettings

        _ = subject

        await assertEqualAsync(
            await subject.callSettings,
            callSettings
        )
    }

    // MARK: - setSessionID

    func test_sessionID_shouldNotBeEmptyOnInit() async throws {
        await assertEqualAsync(await subject.sessionID.isEmpty, false)
    }

    func test_setSessionID_shouldUpdateSessionID() async throws {
        _ = subject
        _ = try await subject
            .$sessionID
            .filter { !$0.isEmpty }
            .nextValue()
        let expected = String.unique

        await subject.set(sessionID: expected)

        await assertEqualAsync(await subject.sessionID, expected)
    }

    func test_setSessionID_shouldUpdateLastSessionID() async throws {
        let expected = String.unique

        await subject.set(sessionID: expected)

        let lastSessionID = await subject.lastSessionID
        XCTAssertEqual(lastSessionID, expected)
    }

    func test_setSessionID_withEmptyValue_shouldNotUpdateLastSessionID() async throws {
        let expected = String.unique
        await subject.set(sessionID: expected)

        await subject.set(sessionID: "")

        await assertEqualAsync(await subject.sessionID, "")
        let lastSessionID = await subject.lastSessionID
        XCTAssertEqual(lastSessionID, expected)
    }

    // MARK: - setIsTracingEnabled

    func test_setIsTracingEnabled_shouldUpdateIsTracingEnabled() async throws {
        let expected = true

        await subject.set(isTracingEnabled: expected)

        await assertEqualAsync(await subject.isTracingEnabled, expected)
    }

    // MARK: - setCallSettings

    func test_setCallSettings_shouldUpdateCallSettings() async throws {
        let expected = CallSettings(cameraPosition: .back)
        await subject.enqueueOwnCapabilities { [.sendAudio, .sendVideo] }

        await subject.enqueueCallSettings { _ in expected }

        await fulfillment {
            let currentValue = await self.subject.callSettings
            return currentValue == expected
        }
    }

    // MARK: - setInitialCallSettings

    func test_setInitialCallSettings_shouldUpdateInitialCallSettings() async throws {
        let expected = CallSettings(cameraPosition: .back)

        await subject.set(initialCallSettings: expected)

        await assertEqualAsync(await subject.initialCallSettings, expected)
    }

    // MARK: - setAudioSettings

    func test_setAudioSettings_shouldUpdateAudioSettings() async throws {
        let expected = AudioSettings(
            accessRequestEnabled: false,
            defaultDevice: .speaker,
            micDefaultOn: true,
            opusDtxEnabled: true,
            redundantCodingEnabled: true,
            speakerDefaultOn: true
        )

        await subject.set(audioSettings: expected)

        await assertEqualAsync(await subject.audioSettings, expected)
    }

    // MARK: - setVideoOptions

    func test_setVideoOptions_shouldUpdateVideoOptions() async throws {
        let expected = VideoOptions(
            preferredCameraPosition: .back
        )

        await subject.set(videoOptions: expected)

        await assertEqualAsync(await subject.videoOptions.preferredCameraPosition, expected.preferredCameraPosition)
    }

    // MARK: - setPublishOptions

    func test_setPublishOptions_shouldUpdatePublishOptions() async throws {
        let expected = PublishOptions(
            video: [.dummy(codec: .av1)]
        )

        await subject.set(publishOptions: expected)

        await assertEqualAsync(await subject.publishOptions, expected)
    }

    // MARK: - setConnectOptions

    func test_setConnectOptions_shouldUpdateConnectOptions() async throws {
        let expected = ConnectOptions(
            iceServers: [
                .init(password: .unique, urls: [.unique], username: .unique)
            ]
        )

        await subject.set(connectOptions: expected)

        await assertEqualAsync(
            await subject.connectOptions.rtcConfiguration.iceServers.map {
                ICEServer(
                    password: $0.credential ?? .unique,
                    urls: $0.urlStrings,
                    username: $0.username ?? .unique
                )
            },
            expected.rtcConfiguration.iceServers.map {
                ICEServer(
                    password: $0.credential ?? .unique,
                    urls: $0.urlStrings,
                    username: $0.username ?? .unique
                )
            }
        )
    }

    // MARK: - enqueueOwnCapabilities

    func test_enqueueOwnCapabilities_shouldUpdateOwnCapabilities() async throws {
        let expected = Set<OwnCapability>([OwnCapability.blockUsers, .removeCallMember])

        await subject.enqueueOwnCapabilities { expected }

        await assertEqualAsync(await subject.ownCapabilities, expected)
    }

    func test_enqueueOwnCapabilities_withoutSendAudioCapability_turnsAudioOff() async throws {
        await subject.enqueueCallSettings { _ in CallSettings(audioOn: true, videoOn: true) }

        await fulfillment {
            let currentSettings = await self.subject.callSettings
            return currentSettings.audioOn && currentSettings.videoOn
        }

        await subject.enqueueOwnCapabilities { [.sendVideo] }

        await fulfillment {
            let currentSettings = await self.subject.callSettings
            return currentSettings.audioOn == false && currentSettings.videoOn
        }
    }

    func test_enqueueOwnCapabilities_derivedFromCurrentSet_revokesSendAudioCapability_turnsAudioOff() async throws {
        await subject.enqueueOwnCapabilities { [.sendAudio, .sendVideo] }
        await subject.enqueueCallSettings { _ in CallSettings(audioOn: true, videoOn: true) }

        await fulfillment {
            let currentSettings = await self.subject.callSettings
            return currentSettings.audioOn && currentSettings.videoOn
        }

        await subject.enqueueOwnCapabilities { $0.subtracting([.sendAudio]) }

        await fulfillment {
            let currentSettings = await self.subject.callSettings
            return currentSettings.audioOn == false && currentSettings.videoOn
        }
        let ownCapabilities = await subject.ownCapabilities
        XCTAssertEqual(ownCapabilities, [.sendVideo])
    }

    func test_enqueueOwnCapabilities_revokesSendAudioCapability_turnsAudioOff() async throws {
        await subject.enqueueOwnCapabilities { [.sendAudio, .sendVideo] }
        await subject.enqueueCallSettings { _ in CallSettings(audioOn: true, videoOn: true) }

        await fulfillment {
            let currentSettings = await self.subject.callSettings
            return currentSettings.audioOn && currentSettings.videoOn
        }

        await subject.enqueueOwnCapabilities { [.sendVideo] }

        await fulfillment {
            let currentSettings = await self.subject.callSettings
            return currentSettings.audioOn == false && currentSettings.videoOn
        }
    }

    func test_enqueueOwnCapabilities_withoutSendVideoCapability_turnsVideoOff() async throws {
        await subject.enqueueCallSettings { _ in CallSettings(audioOn: true, videoOn: true) }

        await fulfillment {
            let currentSettings = await self.subject.callSettings
            return currentSettings.audioOn && currentSettings.videoOn
        }

        await subject.enqueueOwnCapabilities { [.sendAudio] }

        await fulfillment {
            let currentSettings = await self.subject.callSettings
            return currentSettings.audioOn && currentSettings.videoOn == false
        }
    }

    func test_enqueueOwnCapabilities_revokesSendVideoCapability_turnsVideoOff() async throws {
        await subject.enqueueOwnCapabilities { [.sendAudio, .sendVideo] }
        await subject.enqueueCallSettings { _ in CallSettings(audioOn: true, videoOn: true) }

        await fulfillment {
            let currentSettings = await self.subject.callSettings
            return currentSettings.audioOn && currentSettings.videoOn
        }

        await subject.enqueueOwnCapabilities { [.sendAudio] }

        await fulfillment {
            let currentSettings = await self.subject.callSettings
            return currentSettings.audioOn && currentSettings.videoOn == false
        }
    }

    func test_enqueueOwnCapabilities_revokeBothAudioAndVideoCapabilities_turnsAudioVideoOff() async throws {
        await subject.enqueueCallSettings { _ in CallSettings(audioOn: true, videoOn: true) }

        await fulfillment {
            let currentSettings = await self.subject.callSettings
            return currentSettings.audioOn && currentSettings.videoOn
        }

        await subject.enqueueOwnCapabilities { [] }

        await fulfillment {
            let currentSettings = await self.subject.callSettings
            return currentSettings.audioOn == false && currentSettings.videoOn == false
        }
    }

    func test_enqueueOwnCapabilities_withoutScreenshareCapability_stopsScreenSharing() async throws {
        let sfuStack = MockSFUStack()
        sfuStack.setConnectionState(to: .connected(healthCheckInfo: .init()))
        await subject.set(sfuAdapter: sfuStack.adapter)
        await subject.enqueueOwnCapabilities { [.sendAudio, .sendVideo, .screenshare] }
        try await subject.configurePeerConnections()
        let mockPublisher = try await XCTAsyncUnwrap(await subject!.publisher as? MockRTCPeerConnectionCoordinator)

        let screenShareSessionProvider = await subject.screenShareSessionProvider
        screenShareSessionProvider.activeSession = .init(
            localTrack: await subject.peerConnectionFactory.mockVideoTrack(forScreenShare: true),
            screenSharingType: .inApp,
            capturer: MockStreamVideoCapturer(),
            includeAudio: true
        )

        await subject.enqueueOwnCapabilities { [.sendAudio, .sendVideo] }

        await fulfillment {
            mockPublisher.timesCalled(.stopScreenSharing) == 1
        }
    }

    // MARK: - setStatsAdapter

    func test_setStatsReporter_shouldUpdateStatsAdapter() async throws {
        let expected = WebRTCStatsAdapter(
            sessionID: .unique,
            unifiedSessionID: .unique,
            isTracingEnabled: true,
            trackStorage: await subject.trackStorage
        )

        await subject.set(statsAdapter: expected)

        await assertTrueAsync(await subject.statsAdapter === expected)
    }

    func test_setStatsReporter_consumesQueuedPeerConnectionEventTraces() async throws {
        let sfuStack = MockSFUStack()
        await subject.set(sfuAdapter: sfuStack.adapter)
        try await subject.configurePeerConnections()
        let publisher = try await XCTAsyncUnwrap(await subject!.publisher as? MockRTCPeerConnectionCoordinator)
        publisher.stubEventSubject.send(
            StreamRTCPeerConnection.CreateOfferEvent(
                sessionDescription: .init(type: .offer, sdp: "")
            )
        )
        let statsAdapter = MockWebRTCStatsAdapter()

        await subject.set(statsAdapter: statsAdapter)

        XCTAssertTrue(
            statsAdapter.consumedTraces.contains {
                $0.id == PeerConnectionType.publisher.rawValue
                    && $0.tag == "createOffer"
            }
        )

        publisher.stubEventSubject.send(StreamRTCPeerConnection.CloseEvent())

        XCTAssertFalse(
            statsAdapter
                .recordedInputPayload(WebRTCTrace.self, for: .trace)?
                .contains { $0.tag == "close" } == true
        )
    }

    // MARK: - setSFUAdapter

    func test_setSFUAdapter_shouldUpdateSFUAdapterAndStatsReporter() async throws {
        let statsAdapter = WebRTCStatsAdapter(
            sessionID: .unique,
            unifiedSessionID: .unique,
            isTracingEnabled: true,
            trackStorage: await subject.trackStorage
        )
        await subject.set(statsAdapter: statsAdapter)
        let mockSFUStack = MockSFUStack()

        await subject.set(sfuAdapter: mockSFUStack.adapter)

        await assertTrueAsync(await subject.sfuAdapter === mockSFUStack.adapter)
        XCTAssertTrue(statsAdapter.sfuAdapter === mockSFUStack.adapter)
    }

    // MARK: - setParticipantsCount

    func test_setParticipantsCount_shouldUpdateParticipantsCount() async throws {
        let expected = UInt32(32)

        await subject.set(participantsCount: expected)

        await assertEqualAsync(await subject.participantsCount, expected)
    }

    // MARK: - setAnonymousCount

    func test_setAnonymousCount_shouldUpdateAnonymousCount() async throws {
        let expected = UInt32(32)

        await subject.set(anonymousCount: expected)

        await assertEqualAsync(await subject.anonymousCount, expected)
    }

    // MARK: - setParticipantPins

    func test_setParticipantPins_shouldUpdateParticipantPins() async throws {
        let expected = [PinInfo(isLocal: true, pinnedAt: .init(timeIntervalSince1970: 100))]

        await subject.set(participantPins: expected)

        await assertEqualAsync(await subject.participantPins, expected)
    }

    // MARK: - setToken

    func test_setToken_shouldUpdateToken() async throws {
        let expected = String.unique

        await subject.set(token: expected)

        await assertEqualAsync(await subject.token, expected)
    }

    // MARK: - setIncomingVideoQualitySettings

    func test_setIncomingVideoQualitySettings_shouldUpdateIncomingVideoQualitySettings() async throws {
        let expected = IncomingVideoQualitySettings.manual(
            group: .custom(sessionIds: [.unique, .unique]),
            targetSize: .init(
                width: 11,
                height: 10
            )
        )

        await subject.set(incomingVideoQualitySettings: expected)

        await assertEqualAsync(await subject.incomingVideoQualitySettings, expected)
    }

    // MARK: - setVideoFilter

    func test_setVideoFilter_shouldUpdateVideoFilter() async throws {
        let sfuStack = MockSFUStack()
        await subject.set(sfuAdapter: sfuStack.adapter)
        try await subject.configurePeerConnections()
        let expected = VideoFilter(id: .unique, name: .unique, filter: { _ in fatalError() })

        await subject.set(videoFilter: expected)

        let mockPublisher = try await XCTAsyncUnwrap(await subject!.publisher as? MockRTCPeerConnectionCoordinator)
        XCTAssertEqual(
            mockPublisher.recordedInputPayload(VideoFilter.self, for: .setVideoFilter)?.first?.id,
            expected.id
        )
        XCTAssertEqual(
            mockPublisher.recordedInputPayload(VideoFilter.self, for: .setVideoFilter)?.first?.name,
            expected.name
        )
    }

    // MARK: - clientCapabilities

    func test_clientCapabilities_expectedDefaultValue() async throws {
        await assertEqualAsync(
            await subject.clientCapabilities,
            [.subscriberVideoPause]
        )
    }

    // MARK: - enableClientCapabilities

    func enableClientCapabilities_shouldUpdateClientCapabilities() async throws {

        await subject.enableClientCapabilities([.subscriberVideoPause])

        await assertEqualAsync(await subject.clientCapabilities, [.subscriberVideoPause])
    }

    // MARK: - disableClientCapabilities

    func test_enableClientCapabilities_shouldUpdateClientCapabilities() async throws {

        await subject.enableClientCapabilities([.subscriberVideoPause])

        await subject.disableClientCapabilities([.subscriberVideoPause])

        await assertEqualAsync(await subject.clientCapabilities, [])
    }

    // MARK: - refreshSession

    func test_refreshSession_shouldUpdateSessionID() async throws {
        let currentSessionId = await subject.sessionID

        await subject.refreshSession()

        let newSessionId = await subject.sessionID
        XCTAssertNotEqual(newSessionId, currentSessionId)
    }

    // MARK: - configurePeerConnections

    func test_configurePeerConnections_withSFU_shouldSetupPeerConnections() async throws {
        let sfuStack = MockSFUStack()
        await subject.set(sfuAdapter: sfuStack.adapter)
        let videoFilter = VideoFilter(
            id: .unique,
            name: .unique,
            filter: { _ in fatalError() }
        )
        await subject.set(videoFilter: videoFilter)
        let ownCapabilities = Set([OwnCapability.blockUsers, .changeMaxDuration, .sendAudio, .sendVideo])
        await subject.enqueueOwnCapabilities { ownCapabilities }
        let callSettings = CallSettings(cameraPosition: .back)
        await subject.enqueueCallSettings { _ in callSettings }
        await fulfillment {
            let currentValue = await self.subject.callSettings
            return currentValue == callSettings
        }

        try await subject.configurePeerConnections()

        let mockPublisher = try await XCTAsyncUnwrap(await subject!.publisher as? MockRTCPeerConnectionCoordinator)
        let mockSubscriber = try await XCTAsyncUnwrap(await subject.subscriber as? MockRTCPeerConnectionCoordinator)

        await fulfillment {
            mockPublisher.timesCalled(.setUp) == 1
                && mockSubscriber.timesCalled(.setUp) == 1
        }
        XCTAssertEqual(
            mockPublisher.recordedInputPayload(
                (CallSettings, [OwnCapability]).self,
                for: .setUp
            )?.first?.0,
            callSettings
        )
        XCTAssertEqual(
            mockPublisher.recordedInputPayload(
                (CallSettings, [OwnCapability]).self,
                for: .setUp
            )?.first?.1.sorted(),
            Array(ownCapabilities).sorted()
        )
        XCTAssertEqual(
            mockPublisher.recordedInputPayload(VideoFilter.self, for: .setVideoFilter)?.first?.id,
            videoFilter.id
        )
        XCTAssertEqual(
            mockPublisher.recordedInputPayload(VideoFilter.self, for: .setVideoFilter)?.first?.name,
            videoFilter.name
        )

        XCTAssertEqual(
            mockSubscriber.recordedInputPayload(
                (CallSettings, [OwnCapability]).self,
                for: .setUp
            )?.first?.0,
            callSettings
        )
        XCTAssertEqual(
            mockSubscriber.recordedInputPayload(
                (CallSettings, [OwnCapability]).self,
                for: .setUp
            )?.first?.1.sorted(),
            Array(ownCapabilities).sorted()
        )
    }

    func test_publisherNegotiationPublisher_forwardsAcrossReconnection() async throws {
        let sfuStack = MockSFUStack()
        let outcomes = Atomic<[Bool]>(wrappedValue: [])
        let cancellable = subject.publisherNegotiationPublisher.sink { accepted in
            outcomes.mutate { $0.append(accepted) }
        }
        defer { cancellable.cancel() }
        try await prepare(sfuStack: sfuStack)
        let oldPublisher = try await XCTAsyncUnwrap(await subject!.publisher as? MockRTCPeerConnectionCoordinator)

        await subject.cleanUpForReconnection()
        oldPublisher.stubPublisherNegotiationSubject.send(false)
        XCTAssertTrue(outcomes.wrappedValue.isEmpty)

        try await prepare(sfuStack: sfuStack)
        let newPublisher = try await XCTAsyncUnwrap(await subject!.publisher as? MockRTCPeerConnectionCoordinator)
        newPublisher.stubPublisherNegotiationSubject.send(false)
        newPublisher.stubPublisherNegotiationSubject.send(true)

        XCTAssertEqual(outcomes.wrappedValue, [false, true])
    }

    func test_publisherNegotiationPublisher_cleanUp_stopsForwarding() async throws {
        let outcomes = Atomic<[Bool]>(wrappedValue: [])
        let cancellable = subject.publisherNegotiationPublisher.sink { accepted in
            outcomes.mutate { $0.append(accepted) }
        }
        defer { cancellable.cancel() }
        try await prepare(sfuStack: MockSFUStack())
        let publisher = try await XCTAsyncUnwrap(await subject!.publisher as? MockRTCPeerConnectionCoordinator)

        await subject.cleanUp()
        publisher.stubPublisherNegotiationSubject.send(false)

        XCTAssertTrue(outcomes.wrappedValue.isEmpty)
    }

    func test_configurePeerConnections_shouldTracePeerConnectionCreateEvents() async throws {
        let mockStatsAdapter = MockWebRTCStatsAdapter()
        await subject.set(statsAdapter: mockStatsAdapter)
        let sfuStack = MockSFUStack()
        await subject.set(sfuAdapter: sfuStack.adapter)
        await subject.enqueueOwnCapabilities { [.sendAudio, .sendVideo] }

        try await subject.configurePeerConnections()

        let traces = mockStatsAdapter.recordedInputPayload(WebRTCTrace.self, for: .trace) ?? []
        let createTraces = traces.filter { $0.tag == "create" }
        XCTAssertEqual(createTraces.count, 2)
        XCTAssertEqual(
            Set(createTraces.compactMap(\.id)),
            Set(["publisher", "subscriber"])
        )
        createTraces.forEach { trace in
            let payload = trace.data?.value as? [String: AnyEncodable]
            XCTAssertEqual(
                payload?["url"]?.value as? String,
                sfuStack.adapter.host
            )
        }
    }

    func test_configurePeerConnections_withExistingStatsAdapter_updatesStatsAdapterWithPeerConnections() async throws {
        let mockStatsAdapter = MockWebRTCStatsAdapter()
        await subject.set(statsAdapter: mockStatsAdapter)
        let sfuStack = MockSFUStack()
        await subject.set(sfuAdapter: sfuStack.adapter)

        try await subject.configurePeerConnections()

        let publisher = try await XCTAsyncUnwrap(await subject!.publisher)
        let subscriber = try await XCTAsyncUnwrap(await subject.subscriber)
        XCTAssertTrue(mockStatsAdapter.publisher === publisher)
        XCTAssertTrue(mockStatsAdapter.subscriber === subscriber)
    }

    func test_configurePeerConnections_withSFU_completesSetUp() async throws {
        let sfuStack = MockSFUStack()
        await subject.set(sfuAdapter: sfuStack.adapter)
        let videoFilter = VideoFilter(
            id: .unique,
            name: .unique,
            filter: { _ in fatalError() }
        )
        await subject.set(videoFilter: videoFilter)
        let ownCapabilities = Set([OwnCapability.blockUsers, .changeMaxDuration, .sendAudio, .sendVideo])
        await subject.enqueueOwnCapabilities { ownCapabilities }
        let callSettings = CallSettings(cameraPosition: .back)
        await subject.enqueueCallSettings { _ in callSettings }

        try await subject.configurePeerConnections()

        await fulfillment { await self.subject!.publisher != nil }

        let _publisher = await subject!.publisher
        let publisher = try XCTUnwrap(_publisher)
        let _subscriber = await subject.subscriber
        let subscriber = try XCTUnwrap(_subscriber)

        _ = await Task(timeoutInSeconds: 1) {
            try await publisher.ensureSetUpHasBeenCompleted()
        }.result

        _ = await Task(timeoutInSeconds: 1) {
            try await subscriber.ensureSetUpHasBeenCompleted()
        }.result
    }

    func test_configurePeerConnections_withActiveSession_shouldBeginScreenSharing() async throws {
        let sfuStack = MockSFUStack()
        sfuStack.setConnectionState(to: .connected(healthCheckInfo: .init()))
        await subject.set(sfuAdapter: sfuStack.adapter)
        let screenShareSessionProvider = await subject.screenShareSessionProvider
        screenShareSessionProvider.activeSession = .init(
            localTrack: await subject.peerConnectionFactory.mockVideoTrack(forScreenShare: true),
            screenSharingType: .inApp,
            capturer: MockStreamVideoCapturer(),
            includeAudio: true
        )
        let ownCapabilities = Set<OwnCapability>([OwnCapability.blockUsers])
        await subject.enqueueOwnCapabilities { ownCapabilities }

        try await subject.configurePeerConnections()
        let mockPublisher = try await XCTAsyncUnwrap(await subject!.publisher as? MockRTCPeerConnectionCoordinator)

        XCTAssertEqual(
            mockPublisher.recordedInputPayload(
                (ScreensharingType, [OwnCapability], Bool).self,
                for: .beginScreenSharing
            )?.first?.0,
            .inApp
        )
        XCTAssertEqual(
            mockPublisher.recordedInputPayload(
                (ScreensharingType, [OwnCapability], Bool).self,
                for: .beginScreenSharing
            )?.first?.1,
            [.blockUsers]
        )
        XCTAssertTrue(
            mockPublisher.recordedInputPayload(
                (ScreensharingType, [OwnCapability], Bool).self,
                for: .beginScreenSharing
            )?.first?.2 ?? false
        )
    }

    func test_configurePeerConnections_withoutActiveSession_shouldNotBeginScreenSharing() async throws {
        let sfuStack = MockSFUStack()
        sfuStack.setConnectionState(to: .connected(healthCheckInfo: .init()))
        await subject.set(sfuAdapter: sfuStack.adapter)
        let ownCapabilities = Set<OwnCapability>([OwnCapability.blockUsers])
        await subject.enqueueOwnCapabilities { ownCapabilities }

        try await subject.configurePeerConnections()
        let mockPublisher = try await XCTAsyncUnwrap(await subject!.publisher as? MockRTCPeerConnectionCoordinator)

        XCTAssertEqual(mockPublisher.timesCalled(.beginScreenSharing), 0)
    }

    // MARK: - configureAudioSession

    func test_configureAudioSession_audioSessionWasConfigured() async throws {
        let sfuStack = MockSFUStack()
        sfuStack.setConnectionState(to: .connected(healthCheckInfo: .init()))
        let statsAdapter = WebRTCStatsAdapter(
            sessionID: .unique,
            unifiedSessionID: .unique,
            isTracingEnabled: true,
            trackStorage: await subject.trackStorage
        )
        await subject.set(statsAdapter: statsAdapter)
        let ownCapabilities = Set<OwnCapability>([OwnCapability.blockUsers])
        await subject.enqueueOwnCapabilities { ownCapabilities }

        try await subject.configureAudioSession(source: .inApp)

        await assertTrueAsync(await subject.audioSession.delegate === subject)
        await assertTrueAsync(await subject.audioSession.statsAdapter === statsAdapter)
        let availability = mockAudioDeviceModuleSource.recordedInputPayload(
            (Bool, Bool).self,
            for: .setEngineAvailability
        )?.last
        XCTAssertEqual(availability?.0, true)
        XCTAssertEqual(availability?.1, true)
    }

    func test_configureAudioSession_claimsOwnershipAndDispatchesAudioStoreUpdates() async throws {
        mockAudioStore.audioStore.dispatch(
            [
                .setActiveSessionIdentifier(String.unique),
                .setAudioDeviceModule(.init(MockRTCAudioDeviceModule()))
            ]
        )

        try await subject.configureAudioSession(source: .inApp)

        await fulfillment {
            let state = self.mockAudioStore.audioStore.state
            guard let module = state.audioDeviceModule else { return false }
            let factory = await self.subject.peerConnectionFactory
            let adapterModule = factory.audioDeviceModule
            let audioSession = await self.subject.audioSession
            return state.activeSessionIdentifier == audioSession.identifier
                && module === adapterModule
                && state.isRecording == adapterModule.isRecording
                && state.isMicrophoneMuted == adapterModule.isMicrophoneMuted
        }
    }

    func test_configureAudioSession_callKitSource_doesNotCompleteActionCompletion() async throws {
        // The CallKit answer action is fulfilled by the Call state machine's
        // joining stage once the call has joined successfully, not while the
        // audio session is being configured.
        let completionExpectation = expectation(
            description: "CallKit action completion should not be invoked."
        )
        completionExpectation.isInverted = true
        let sfuStack = MockSFUStack()
        sfuStack.setConnectionState(to: .connected(healthCheckInfo: .init()))
        await subject.set(sfuAdapter: sfuStack.adapter)
        let ownCapabilities = Set<OwnCapability>([OwnCapability.blockUsers])
        await subject.enqueueOwnCapabilities { ownCapabilities }

        try await subject.configureAudioSession(
            source: .callKit(.init {
                completionExpectation.fulfill()
            })
        )

        await safeFulfillment(of: [completionExpectation], timeout: 1)
        let availability = mockAudioDeviceModuleSource.recordedInputPayload(
            (Bool, Bool).self,
            for: .setEngineAvailability
        )?.last
        XCTAssertEqual(availability?.0, false)
        XCTAssertEqual(availability?.1, false)
    }

    func test_configureAudioSession_callKitSource_activeStore_keepsAudioEngineUnavailable() async throws {
        try await mockAudioStore.audioStore.dispatch(.setActive(true)).result()

        try await subject.configureAudioSession(source: .callKit(.init {}))

        let availability = mockAudioDeviceModuleSource.recordedInputPayload(
            (Bool, Bool).self,
            for: .setEngineAvailability
        )?.last
        XCTAssertEqual(availability?.0, false)
        XCTAssertEqual(availability?.1, false)
    }

    func test_configureAudioSession_callKitSource_secondConfigureBeforeActivation_keepsAudioEngineUnavailable() async throws {
        try await mockAudioStore.audioStore.dispatch(.setActive(true)).result()

        try await subject.configureAudioSession(source: .callKit(.init {}))
        try await subject.configureAudioSession(source: .callKit(.init {}))

        let availability = mockAudioDeviceModuleSource.recordedInputPayload(
            (Bool, Bool).self,
            for: .setEngineAvailability
        )?.last
        XCTAssertEqual(availability?.0, false)
        XCTAssertEqual(availability?.1, false)
    }

    func test_configureAudioSession_whenAnHLSSessionOwnsAudio_appliesTheCallConfigurationBeforeTakingTheStore() async throws {
        let hls = HLSAudioSession()
        try await hls.activate()
        let audioStore = mockAudioStore.audioStore
        XCTAssertEqual(audioStore.state.audioSessionConfiguration.category, .playback)

        try await subject.configureAudioSession(source: .callKit(.init {}))

        let state = audioStore.state
        XCTAssertEqual(state.audioSessionConfiguration.category, .playAndRecord)
        XCTAssertEqual(state.audioSessionConfiguration.mode, .voiceChat)
        XCTAssertEqual(
            state.audioSessionConfiguration.options,
            [.allowBluetoothHFP, .allowBluetoothA2DP]
        )
        let audioSession = await subject.audioSession
        XCTAssertEqual(state.activeSessionIdentifier, audioSession.identifier)
        await hls.deactivate()
    }

    func test_configureAudioSession_callKitSource_otherActiveSession_doesNotTakeAudio_() async throws {
        try await configureActiveCallKitAudio()
        let otherModule = AudioDeviceModule(MockRTCAudioDeviceModule())
        let otherIdentifier = String.unique
        try await mockAudioStore.audioStore.dispatch(
            [
                .setActiveSessionIdentifier(otherIdentifier),
                .setAudioDeviceModule(otherModule)
            ]
        ).result()

        try await subject.configureAudioSession(source: .callKit(.init {}))

        let state = mockAudioStore.audioStore.state
        XCTAssertEqual(state.activeSessionIdentifier, otherIdentifier)
        XCTAssertTrue(state.audioDeviceModule === otherModule)
        XCTAssertTrue(state.isActive)
        let availability = mockAudioDeviceModuleSource.recordedInputPayload(
            (Bool, Bool).self,
            for: .setEngineAvailability
        )?.last
        XCTAssertEqual(availability?.0, false)
        XCTAssertEqual(availability?.1, false)
    }

    // MARK: - cleanUp

    func test_cleanUp_retainedStatsAdapter_stopsReporting() async {
        let sfuStack = MockSFUStack()
        var providerCallsCount = 0
        let reporter = WebRTCStatsReporter(interval: 100) {
            providerCallsCount += 1
            return nil
        }
        let statsAdapter = await WebRTCStatsAdapter(
            deliveryInterval: 100,
            sessionID: .unique,
            unifiedSessionID: .unique,
            isTracingEnabled: true,
            trackStorage: subject.trackStorage,
            collector: MockWebRTCStatsCollector(),
            reporter: reporter,
            traces: MockWebRTCTracesAdapter()
        )
        await subject.set(statsAdapter: statsAdapter)
        await subject.set(sfuAdapter: sfuStack.adapter)

        await subject.cleanUp()
        statsAdapter.scheduleStatsReporting()

        XCTAssertNil(statsAdapter.sfuAdapter)
        XCTAssertNil(reporter.sfuAdapter)
        XCTAssertEqual(providerCallsCount, 0)
    }

    // MARK: - hlsAudioSession

    func test_cleanUp_afterHLSAudioSessionActivated_deactivatesAndReleasesTheStore() async throws {
        try await subject.hlsAudioSession.activate()

        await subject.cleanUp()

        let state = mockAudioStore.audioStore.state
        XCTAssertFalse(state.isActive)
        XCTAssertEqual(state.activeSessionIdentifier, "")
    }

    func test_cleanUp_deactivatesAudioBeforeStoppingCamera() async throws {
        let capturer = MockStreamVideoCapturer()
        let audioWasActive = Atomic<[Bool]>(wrappedValue: [])
        let audioStore = mockAudioStore.audioStore
        let work: @Sendable () async -> Void = {
            audioWasActive.mutate { $0 + [audioStore.state.isActive] }
        }
        capturer.stub(for: .stopCapture, with: work)
        let provider = await subject.videoCaptureSessionProvider
        provider.activeSession = .init(
            position: .front,
            localTrack: PeerConnectionFactory.mock().mockVideoTrack(forScreenShare: false),
            capturer: capturer
        )
        try await subject.hlsAudioSession.activate()
        XCTAssertTrue(audioStore.state.isActive)

        await subject.cleanUp()

        XCTAssertEqual(audioWasActive.wrappedValue.first, false)
    }

    func test_cleanUp_cameraStopIsWaiting_peerConnectionsAreClosed() async throws {
        try await prepare()
        let publisher = try await XCTAsyncUnwrap(await subject!.publisher as? MockRTCPeerConnectionCoordinator)
        let subscriber = try await XCTAsyncUnwrap(await subject!.subscriber as? MockRTCPeerConnectionCoordinator)
        let capturer = MockStreamVideoCapturer()
        let closesWhenStopStarted = Atomic<[Int]>(wrappedValue: [])
        // A stop waits for a camera start that is in progress.
        let work: @Sendable () async -> Void = {
            closesWhenStopStarted.mutate {
                $0 + [publisher.timesCalled(.close) + subscriber.timesCalled(.close)]
            }
        }
        capturer.stub(for: .stopCapture, with: work)
        let provider = await subject.videoCaptureSessionProvider
        provider.activeSession = .init(
            position: .front,
            localTrack: PeerConnectionFactory.mock().mockVideoTrack(forScreenShare: false),
            capturer: capturer
        )

        await subject.cleanUp()

        XCTAssertEqual(closesWhenStopStarted.wrappedValue.first, 2)
    }

    func test_cleanUp_stopsCaptureSession() async {
        let captureSession = StopCountingCaptureSession()
        let provider = await subject.videoCaptureSessionProvider
        provider.captureSession = captureSession

        await subject.cleanUp()

        XCTAssertEqual(captureSession.stopRunningCount, 1)
    }

    func test_cleanUp_capturerIsWorking_stopsCaptureSessionAfterIt() async {
        let captureSession = StopCountingCaptureSession()
        let capturer = MockStreamVideoCapturer()
        let sessionStopsWhenCapturerFinished = Atomic<[Int]>(wrappedValue: [])
        let work: @Sendable () async -> Void = {
            try? await Task.sleep(nanoseconds: 100_000_000)
            sessionStopsWhenCapturerFinished.mutate { $0 + [captureSession.stopRunningCount] }
        }
        capturer.stub(for: .stopCapture, with: work)
        let provider = await subject.videoCaptureSessionProvider
        provider.captureSession = captureSession
        provider.activeSession = .init(
            position: .front,
            localTrack: PeerConnectionFactory.mock().mockVideoTrack(forScreenShare: false),
            capturer: capturer
        )

        await subject.cleanUp()

        XCTAssertEqual(sessionStopsWhenCapturerFinished.wrappedValue.first, 0)
        XCTAssertEqual(captureSession.stopRunningCount, 1)
    }

    func test_cleanUp_calledTwiceInParallel_doesNotOverlapStops() async {
        let captureSession = OverlapDetectingCaptureSession()
        let provider = await subject.videoCaptureSessionProvider
        provider.captureSession = captureSession

        async let first: Void = subject.cleanUp()
        async let second: Void = subject.cleanUp()
        _ = await (first, second)

        XCTAssertEqual(captureSession.stopRunningCount.wrappedValue, 2)
        XCTAssertFalse(captureSession.didOverlap.wrappedValue)
    }

    func test_cleanUp_shouldResetProperties() async throws {
        let sfuStack = MockSFUStack()
        try await prepare(sfuStack: sfuStack)
        let mockPublisher = try await XCTAsyncUnwrap(await subject!.publisher as? MockRTCPeerConnectionCoordinator)
        let mockSubscriber = try await XCTAsyncUnwrap(await subject.subscriber as? MockRTCPeerConnectionCoordinator)

        await subject.cleanUp()

        XCTAssertEqual(mockPublisher.timesCalled(.close), 1)
        XCTAssertEqual(mockSubscriber.timesCalled(.close), 1)
        XCTAssertEqual(sfuStack.webSocket.timesCalled(.disconnectAsync), 1)

        await fulfillment { await self.subject!.publisher == nil }
        await assertNilAsync(await subject!.publisher)
        await assertNilAsync(await subject.subscriber)
        await assertNilAsync(await subject.statsAdapter)
        await assertNilAsync(await subject.sfuAdapter)
        await assertEqualAsync(await subject.token, "")
        await assertEqualAsync(await subject.sessionID, "")
        /// The session that just ended remains available for consumers that
        /// run after cleanUp (e.g. user feedback collection).
        await assertFalseAsync(await subject.lastSessionID.isEmpty)
        await assertEqualAsync(await subject.ownCapabilities, [])
        await assertEqualAsync(await subject.participants, [:])
        await assertEqualAsync(await subject.participantsCount, 0)
        await assertEqualAsync(await subject.anonymousCount, 0)
        await assertEqualAsync(await subject.participantPins, [])
    }

    func test_cleanUp_shouldStopActiveCaptureSession() async throws {
        let mockVideoCapturer = MockStreamVideoCapturer()
        let videoCaptureSessionProvider = await subject.videoCaptureSessionProvider
        videoCaptureSessionProvider.activeSession = .init(
            position: .front,
            localTrack: PeerConnectionFactory.mock().mockVideoTrack(forScreenShare: false),
            capturer: mockVideoCapturer
        )

        await subject.cleanUp()

        await fulfillment { mockVideoCapturer.timesCalled(.stopCapture) > 0 }
    }

    func test_cleanUp_shouldStopActiveScreemShareSession() async throws {
        let mockVideoCapturer = MockStreamVideoCapturer()
        let screenShareSessionProvider = await subject.screenShareSessionProvider
        screenShareSessionProvider.activeSession = .init(
            localTrack: PeerConnectionFactory.mock().mockVideoTrack(forScreenShare: true),
            screenSharingType: .inApp,
            capturer: mockVideoCapturer,
            includeAudio: true
        )

        await subject.cleanUp()

        await fulfillment { mockVideoCapturer.timesCalled(.stopCapture) > 0 }
    }

    // MARK: - cleanUpForReconnection

    func test_cleanUpForReconnection_shouldResetPropertiesForReconnection() async throws {
        let sfuStack = MockSFUStack()
        let ownCapabilities = Set([OwnCapability.blockUsers, .sendAudio, .sendVideo])
        let pins = [PinInfo(isLocal: true, pinnedAt: .init())]
        let userId = String.unique
        let currentParticipant = await CallParticipant.dummy(id: subject.sessionID)
        let participants = [
            userId: CallParticipant.dummy(id: userId),
            currentParticipant.sessionId: currentParticipant
        ]
        try await prepare(
            sfuStack: sfuStack,
            ownCapabilities: ownCapabilities,
            participants: participants,
            participantPins: pins
        )
        let mockPublisher = try await XCTAsyncUnwrap(await subject!.publisher as? MockRTCPeerConnectionCoordinator)
        let mockSubscriber = try await XCTAsyncUnwrap(await subject.subscriber as? MockRTCPeerConnectionCoordinator)
        let sessionId = await subject.sessionID
        await subject.didAddTrack(
            await subject.peerConnectionFactory.mockAudioTrack(),
            type: .audio,
            for: userId
        )
        await subject.didAddTrack(
            .dummy(
                kind: .video,
                peerConnectionFactory: await subject.peerConnectionFactory
            ),
            type: .video,
            for: userId
        )
        await fulfillment {
            let participant = await self.subject.participants[userId]
            return participant?.audioTrack != nil && participant?.track != nil
        }
        await subject.cleanUpForReconnection()

        XCTAssertEqual(mockPublisher.timesCalled(.close), 0)
        XCTAssertEqual(mockSubscriber.timesCalled(.close), 0)
        XCTAssertEqual(sfuStack.webSocket.timesCalled(.disconnectAsync), 0)
        await assertNilAsync(await subject!.publisher)
        await assertNilAsync(await subject.subscriber)
        await assertNilAsync(await subject.statsAdapter)
        await assertNilAsync(await subject.sfuAdapter)
        await assertEqualAsync(await subject.token, "")
        await assertEqualAsync(await subject.sessionID, sessionId)
        await assertEqualAsync(await subject.ownCapabilities, ownCapabilities)
        await assertNilAsync(await subject.participants[userId]?.audioTrack)
        await assertEqualAsync(await subject.participants[userId]?.track, nil)
        await assertEqualAsync(await subject.participantsCount, 12)
        await assertEqualAsync(await subject.anonymousCount, 22)
        await assertEqualAsync(await subject.participantPins, pins)
    }

    func test_cleanUpForReconnection_setsInitialCallSettingsToCallSettings() async throws {
        let sfuStack = MockSFUStack()
        let ownCapabilities = Set([OwnCapability.blockUsers, .sendAudio, .sendVideo])
        let pins = [PinInfo(isLocal: true, pinnedAt: .init())]
        let userId = String.unique
        let currentParticipant = await CallParticipant.dummy(id: subject.sessionID)
        let participants = [
            userId: CallParticipant.dummy(id: userId),
            currentParticipant.sessionId: currentParticipant
        ]
        try await prepare(
            sfuStack: sfuStack,
            ownCapabilities: ownCapabilities,
            participants: participants,
            participantPins: pins
        )
        await subject.enqueueCallSettings { _ in .init(cameraPosition: .back) }
        await fulfillment { await self.subject.callSettings.cameraPosition == .back }

        await subject.cleanUpForReconnection()

        await assertEqualAsync(await subject.callSettings.cameraPosition, .back)
    }

    func test_cleanUpForReconnection_activeCallKitSession_repeatedRecoveryKeepsAudioEnabled_() async throws {
        try await configureActiveCallKitAudio()
        let audioSession = await subject.audioSession
        let module = mockAudioStore.audioStore.state.audioDeviceModule
        let resets = mockAudioDeviceModuleSource.timesCalled(.reset)
        let recordingStops = mockAudioDeviceModuleSource.timesCalled(.stopRecording)
        let playoutStops = mockAudioDeviceModuleSource.timesCalled(.stopPlayout)

        // Rejoin and migration share this cleanup/setup boundary. CallKit
        // activates once; none of these recoveries supplies another callback.
        for _ in 0..<3 {
            await subject.cleanUpForReconnection()

            let state = mockAudioStore.audioStore.state
            XCTAssertTrue(state.isActive)
            XCTAssertTrue(state.webRTCAudioSessionConfiguration.isAudioEnabled)
            XCTAssertEqual(state.activeSessionIdentifier, audioSession.identifier)
            XCTAssertTrue(state.audioDeviceModule === module)

            try await subject.configureAudioSession(source: .callKit(.init {}))

            XCTAssertEqual(mockAudioDeviceModuleSource.timesCalled(.reset), resets)
            XCTAssertEqual(mockAudioDeviceModuleSource.timesCalled(.stopRecording), recordingStops)
            XCTAssertEqual(mockAudioDeviceModuleSource.timesCalled(.stopPlayout), playoutStops)
            XCTAssertFalse(mockAudioStore.audioStore.state.isMicrophoneMuted)
            let availability = mockAudioDeviceModuleSource.recordedInputPayload(
                (Bool, Bool).self,
                for: .setEngineAvailability
            )?.last
            XCTAssertEqual(availability?.0, true)
            XCTAssertEqual(availability?.1, true)
        }

        let muteCalls = mockAudioDeviceModuleSource.timesCalled(.setMicrophoneMuted)
        mockAudioDeviceModuleSource.stub(for: \.isMicrophoneMuted, with: false)
        await subject.enqueueCallSettings { _ in CallSettings(audioOn: false, videoOn: false) }
        await fulfillment {
            let payloads = self.mockAudioDeviceModuleSource.recordedInputPayload(
                Bool.self,
                for: .setMicrophoneMuted
            )
            return (payloads?.count ?? 0) > muteCalls && payloads?.last == true
        }
    }

    func test_cleanUpForReconnection_mutedCallKitSession_keepsMicrophoneMuted_() async throws {
        try await configureActiveCallKitAudio(audioOn: false)
        let audioSession = await subject.audioSession

        await subject.cleanUpForReconnection()

        XCTAssertEqual(mockAudioStore.audioStore.state.activeSessionIdentifier, audioSession.identifier)
        XCTAssertTrue(mockAudioStore.audioStore.state.webRTCAudioSessionConfiguration.isAudioEnabled)
        try await subject.configureAudioSession(source: .callKit(.init {}))

        await fulfillment {
            let state = self.mockAudioStore.audioStore.state
            return state.isActive
                && state.webRTCAudioSessionConfiguration.isAudioEnabled
                && state.isMicrophoneMuted
        }
        await assertFalseAsync(await subject.callSettings.audioOn)
    }

    func test_cleanUpForReconnection_callKitDeactivates_waitsForNewActivation_() async throws {
        try await configureActiveCallKitAudio()

        await subject.cleanUpForReconnection()
        try await mockAudioStore.audioStore.dispatch(.callKit(.deactivate(.sharedInstance()))).result()
        try await subject.configureAudioSession(source: .callKit(.init {}))

        XCTAssertFalse(mockAudioStore.audioStore.state.isActive)
        let availability = mockAudioDeviceModuleSource.recordedInputPayload(
            (Bool, Bool).self,
            for: .setEngineAvailability
        )?.last
        XCTAssertEqual(availability?.0, false)
        XCTAssertEqual(availability?.1, false)

        try await mockAudioStore.audioStore.dispatch(.callKit(.activate(.sharedInstance()))).result()

        await fulfillment {
            let state = self.mockAudioStore.audioStore.state
            let availability = self.mockAudioDeviceModuleSource.recordedInputPayload(
                (Bool, Bool).self,
                for: .setEngineAvailability
            )?.last
            return state.isActive
                && state.webRTCAudioSessionConfiguration.isAudioEnabled
                && availability?.0 == true
                && availability?.1 == true
        }
    }

    func test_cleanUp_afterCallKitRecovery_releasesAudioOwnership_() async throws {
        try await configureActiveCallKitAudio()
        await subject.cleanUpForReconnection()
        try await subject.configureAudioSession(source: .callKit(.init {}))
        await fulfillment {
            self.mockAudioStore.audioStore.state.webRTCAudioSessionConfiguration.isAudioEnabled
        }

        await subject.cleanUp()

        let state = mockAudioStore.audioStore.state
        XCTAssertFalse(state.isActive)
        XCTAssertFalse(state.webRTCAudioSessionConfiguration.isAudioEnabled)
        XCTAssertEqual(state.activeSessionIdentifier, "")
        XCTAssertNil(state.audioDeviceModule)
    }

    // MARK: - setAudioBitrateProfile

    func test_setAudioBitrateProfile_music_disablesSoftwareProcessingAndVPAGC() async throws {
        try await subject.setAudioBitrateProfile(.musicHighQuality)

        await assertEqualAsync(await subject.audioBitrateProfile, .musicHighQuality)
        XCTAssertFalse(Self.videoConfig.audioProcessingModule.config.isNoiseSuppressionEnabled)
        XCTAssertFalse(Self.videoConfig.audioProcessingModule.config.isHighpassFilterEnabled)
        XCTAssertFalse(mockAudioDeviceModuleSource.isVoiceProcessingAGCEnabled)
        XCTAssertTrue(mockAudioDeviceModuleSource.isVoiceProcessingBypassed)
        XCTAssertEqual(
            mockAudioDeviceModuleSource.recordedInputPayload(
                Bool.self,
                for: .setVoiceProcessingEnabled
            ),
            [false]
        )
    }

    func test_setAudioBitrateProfile_voice_restoresPreviousSoftwareProcessing() async throws {
        let module = Self.videoConfig.audioProcessingModule
        let originalNoiseSuppression = module.config.isNoiseSuppressionEnabled
        let originalHighpassFilter = module.config.isHighpassFilterEnabled
        defer {
            module.config.isNoiseSuppressionEnabled = originalNoiseSuppression
            module.config.isHighpassFilterEnabled = originalHighpassFilter
        }
        let config = module.config
        config.isNoiseSuppressionEnabled = false
        config.isHighpassFilterEnabled = true
        module.config = config

        try await subject.setAudioBitrateProfile(.musicHighQuality)
        try await subject.setAudioBitrateProfile(.voiceStandard)

        XCTAssertFalse(module.config.isNoiseSuppressionEnabled)
        XCTAssertTrue(module.config.isHighpassFilterEnabled)
    }

    func test_setAudioBitrateProfile_music_restoresActivePlayout() async throws {
        try await prepare()
        mockAudioDeviceModuleSource.stub(for: \.isPlaying, with: true)
        let recordingBefore = mockAudioDeviceModuleSource
            .timesCalled(.initAndStartRecording)
        let playoutBefore = mockAudioDeviceModuleSource
            .timesCalled(.initAndStartPlayout)

        try await subject.setAudioBitrateProfile(.musicHighQuality)

        XCTAssertEqual(
            mockAudioDeviceModuleSource.timesCalled(.initAndStartRecording),
            recordingBefore
        )
        XCTAssertEqual(
            mockAudioDeviceModuleSource.timesCalled(.initAndStartPlayout),
            playoutBefore + 1
        )
    }

    func test_setAudioBitrateProfile_music_doesNotRestartStoppedPlayout(
    ) async throws {
        try await prepare()
        mockAudioDeviceModuleSource.stub(
            for: \.isPlayoutInitialized,
            with: true
        )
        let playoutBefore = mockAudioDeviceModuleSource
            .timesCalled(.startPlayout)

        try await subject.setAudioBitrateProfile(.musicHighQuality)

        XCTAssertEqual(
            mockAudioDeviceModuleSource.timesCalled(.startPlayout),
            playoutBefore
        )
    }

    func test_setAudioBitrateProfile_music_clearsAndRestoresAudioFilter() async throws {
        let filter = MockAudioFilter(id: "nc")
        subject.setAudioFilter(filter)

        try await subject.setAudioBitrateProfile(.musicHighQuality)
        XCTAssertNil(Self.videoConfig.audioProcessingModule.activeAudioFilter)

        try await subject.setAudioBitrateProfile(.voiceStandard)
        XCTAssertEqual(Self.videoConfig.audioProcessingModule.activeAudioFilter?.id, "nc")
    }

    func test_setAudioFilter_whileMusic_stashesUntilVoice() async throws {
        try await subject.setAudioBitrateProfile(.musicHighQuality)

        let filter = MockAudioFilter(id: "nc")
        subject.setAudioFilter(filter)
        XCTAssertNil(Self.videoConfig.audioProcessingModule.activeAudioFilter)
        XCTAssertEqual(subject.requestedAudioFilter?.id, "nc")

        try await subject.setAudioBitrateProfile(.voiceStandard)
        XCTAssertEqual(Self.videoConfig.audioProcessingModule.activeAudioFilter?.id, "nc")
    }

    func test_setAudioFilter_nil_whileMusic_doesNotRestoreOnVoice() async throws {
        let filter = MockAudioFilter(id: "nc")
        subject.setAudioFilter(filter)
        try await subject.setAudioBitrateProfile(.musicHighQuality)

        subject.setAudioFilter(nil)

        try await subject.setAudioBitrateProfile(.voiceStandard)
        XCTAssertNil(Self.videoConfig.audioProcessingModule.activeAudioFilter)
    }

    func test_setAudioFilter_nil_whileScreenShare_doesNotRestoreOnStop(
    ) async throws {
        let filter = MockAudioFilter(id: "nc")
        subject.setAudioFilter(filter)
        let provider = await subject.screenShareSessionProvider
        let gate = try XCTUnwrap(provider.audioFilterGate)
        gate(true)

        subject.setAudioFilter(nil)
        gate(false)

        XCTAssertNil(Self.videoConfig.audioProcessingModule.activeAudioFilter)
    }

    func test_setScreenShareActive_voice_clearsAndRestoresAudioFilter() async throws {
        let filter = MockAudioFilter(id: "nc")
        subject.setAudioFilter(filter)

        let provider = await subject.screenShareSessionProvider
        let gate = try XCTUnwrap(provider.audioFilterGate)
        gate(true)
        XCTAssertNil(Self.videoConfig.audioProcessingModule.activeAudioFilter)

        gate(false)
        XCTAssertEqual(Self.videoConfig.audioProcessingModule.activeAudioFilter?.id, "nc")
    }

    func test_setScreenShareActive_whileMusic_doesNotClobberStashedFilter(
    ) async throws {
        let filter = MockAudioFilter(id: "nc")
        subject.setAudioFilter(filter)
        try await subject.setAudioBitrateProfile(.musicHighQuality)

        let provider = await subject.screenShareSessionProvider
        let gate = try XCTUnwrap(provider.audioFilterGate)
        gate(true)
        gate(false)

        try await subject.setAudioBitrateProfile(.voiceStandard)
        XCTAssertEqual(Self.videoConfig.audioProcessingModule.activeAudioFilter?.id, "nc")
    }

    func test_setAudioBitrateProfile_music_whileScreenShareActive_restoresFilterAfterVoice(
    ) async throws {
        let filter = MockAudioFilter(id: "nc")
        subject.setAudioFilter(filter)
        let provider = await subject.screenShareSessionProvider
        let gate = try XCTUnwrap(provider.audioFilterGate)
        gate(true)
        XCTAssertNil(Self.videoConfig.audioProcessingModule.activeAudioFilter)

        try await subject.setAudioBitrateProfile(.musicHighQuality)
        gate(false)
        XCTAssertNil(Self.videoConfig.audioProcessingModule.activeAudioFilter)

        try await subject.setAudioBitrateProfile(.voiceStandard)
        XCTAssertEqual(Self.videoConfig.audioProcessingModule.activeAudioFilter?.id, "nc")
    }

    func test_cleanUp_resetsAudioBitrateProfileAndSoftwareProcessing() async throws {
        let module = Self.videoConfig.audioProcessingModule
        let originalNoiseSuppression = module.config.isNoiseSuppressionEnabled
        let originalHighpassFilter = module.config.isHighpassFilterEnabled
        module.config.isNoiseSuppressionEnabled = true
        module.config.isHighpassFilterEnabled = true
        defer {
            module.config.isNoiseSuppressionEnabled = originalNoiseSuppression
            module.config.isHighpassFilterEnabled = originalHighpassFilter
        }
        try await subject.setAudioBitrateProfile(.musicHighQuality)

        await subject.cleanUp()

        await assertEqualAsync(await subject.audioBitrateProfile, .voiceStandard)
        XCTAssertTrue(Self.videoConfig.audioProcessingModule.config.isNoiseSuppressionEnabled)
        XCTAssertTrue(Self.videoConfig.audioProcessingModule.config.isHighpassFilterEnabled)
        XCTAssertTrue(mockAudioDeviceModuleSource.isVoiceProcessingAGCEnabled)
        XCTAssertFalse(mockAudioDeviceModuleSource.isVoiceProcessingBypassed)
    }

    func test_cleanUp_dropsStashedAudioFilter() async throws {
        let filter = MockAudioFilter(id: "nc")
        subject.setAudioFilter(filter)
        try await subject.setAudioBitrateProfile(.musicHighQuality)

        await subject.cleanUp()

        XCTAssertNil(Self.videoConfig.audioProcessingModule.activeAudioFilter)
    }

    func test_cleanUpForReconnection_keepsAudioBitrateProfile() async throws {
        try await subject.setAudioBitrateProfile(.musicHighQuality)

        await subject.cleanUpForReconnection()

        await assertEqualAsync(await subject.audioBitrateProfile, .musicHighQuality)
        XCTAssertFalse(Self.videoConfig.audioProcessingModule.config.isNoiseSuppressionEnabled)
    }

    func test_configurePeerConnections_defaultProfile_doesNotSetAudioMaxBitrate(
    ) async throws {
        try await prepare()

        let mockPublisher = try await XCTAsyncUnwrap(
            await subject!.publisher as? MockRTCPeerConnectionCoordinator
        )
        XCTAssertEqual(mockPublisher.timesCalled(.setAudioMaxBitrate), 0)
    }

    func test_configurePeerConnections_mainRunLoopBusy_completes() async throws {
        let subject = try XCTUnwrap(self.subject)
        let mainQueueBlocked = expectation(description: "Main queue is blocked")
        let mainQueueReleased = expectation(description: "Main queue is released")
        let peerConnectionsConfigured = expectation(
            description: "Peer connections are configured"
        )
        let releaseMainQueue = DispatchSemaphore(value: 0)
        defer { releaseMainQueue.signal() }

        // Hold the main run loop while the fixture builds native peer
        // connections. Setup must not need a timer to read its initial ID.
        DispatchQueue.main.async {
            mainQueueBlocked.fulfill()
            XCTAssertEqual(
                releaseMainQueue.wait(timeout: .now() + 2 * defaultTimeout),
                .success
            )
            mainQueueReleased.fulfill()
        }
        await safeFulfillment(of: [mainQueueBlocked], timeout: defaultTimeout)

        let preparation = Task {
            try await self.prepare()
            peerConnectionsConfigured.fulfill()
        }
        await safeFulfillment(
            of: [peerConnectionsConfigured], timeout: defaultTimeout
        )
        releaseMainQueue.signal()
        await safeFulfillment(of: [mainQueueReleased], timeout: defaultTimeout)
        try await preparation.value

        let publisher = await subject.publisher
        let subscriber = await subject.subscriber
        XCTAssertNotNil(publisher)
        XCTAssertNotNil(subscriber)
    }

    func test_setAudioBitrateProfile_music_setsBitrateAndVoiceRestoresPrevious(
    ) async throws {
        try await prepare()
        await subject.set(
            publishOptions: .dummy(
                audio: [.dummy(codec: .opus, bitrate: 64000)]
            )
        )
        let mockPublisher = try await XCTAsyncUnwrap(
            await subject!.publisher as? MockRTCPeerConnectionCoordinator
        )

        try await subject.setAudioBitrateProfile(.musicHighQuality)
        try await subject.setAudioBitrateProfile(.voiceStandard)

        XCTAssertEqual(
            mockPublisher.recordedInputPayload(
                AudioBitrateProfile.self,
                for: .setAudioMaxBitrate
            ),
            [.musicHighQuality, .voiceStandard]
        )
    }

    func test_setAudioBitrateProfile_voiceHighQuality_setsBitrateWithoutDisablingVP(
    ) async throws {
        try await prepare()
        await subject.set(
            publishOptions: .dummy(
                audio: [.dummy(codec: .opus, bitrate: 64000)]
            )
        )
        let mockPublisher = try await XCTAsyncUnwrap(
            await subject!.publisher as? MockRTCPeerConnectionCoordinator
        )
        let vpCalls = mockAudioDeviceModuleSource
            .timesCalled(.setVoiceProcessingEnabled)
        let agcEnabled = mockAudioDeviceModuleSource
            .isVoiceProcessingAGCEnabled
        let vpBypassed = mockAudioDeviceModuleSource
            .isVoiceProcessingBypassed
        let nsEnabled = Self.videoConfig.audioProcessingModule.config
            .isNoiseSuppressionEnabled
        let hpfEnabled = Self.videoConfig.audioProcessingModule.config
            .isHighpassFilterEnabled

        try await subject.setAudioBitrateProfile(.voiceHighQuality)

        await assertEqualAsync(
            await subject.audioBitrateProfile,
            .voiceHighQuality
        )
        XCTAssertEqual(
            mockPublisher.recordedInputPayload(
                AudioBitrateProfile.self,
                for: .setAudioMaxBitrate
            ),
            [.voiceHighQuality]
        )
        XCTAssertEqual(
            mockAudioDeviceModuleSource.timesCalled(
                .setVoiceProcessingEnabled
            ),
            vpCalls
        )
        XCTAssertEqual(
            mockAudioDeviceModuleSource.isVoiceProcessingAGCEnabled,
            agcEnabled
        )
        XCTAssertEqual(
            mockAudioDeviceModuleSource.isVoiceProcessingBypassed,
            vpBypassed
        )
        XCTAssertEqual(
            Self.videoConfig.audioProcessingModule.config
                .isNoiseSuppressionEnabled,
            nsEnabled
        )
        XCTAssertEqual(
            Self.videoConfig.audioProcessingModule.config
                .isHighpassFilterEnabled,
            hpfEnabled
        )
    }

    func test_setAudioBitrateProfile_voiceHighQuality_restoresPreviousBitrate(
    ) async throws {
        try await prepare()
        await subject.set(
            publishOptions: .dummy(
                audio: [.dummy(codec: .opus, bitrate: 64000)]
            )
        )
        let mockPublisher = try await XCTAsyncUnwrap(
            await subject!.publisher as? MockRTCPeerConnectionCoordinator
        )

        try await subject.setAudioBitrateProfile(.voiceHighQuality)
        try await subject.setAudioBitrateProfile(.voiceStandard)

        XCTAssertEqual(
            mockPublisher.recordedInputPayload(
                AudioBitrateProfile.self,
                for: .setAudioMaxBitrate
            ),
            [.voiceHighQuality, .voiceStandard]
        )
    }

    func test_configurePeerConnections_afterMusicReconnect_setsAudioMaxBitrate(
    ) async throws {
        try await prepare()
        await subject.set(
            publishOptions: .dummy(
                audio: [.dummy(codec: .opus, bitrate: 64000)]
            )
        )
        try await subject.setAudioBitrateProfile(.musicHighQuality)
        await subject.cleanUpForReconnection()

        let sfuStack = MockSFUStack()
        await subject.set(sfuAdapter: sfuStack.adapter)
        try await subject.configurePeerConnections()

        let mockPublisher = try await XCTAsyncUnwrap(
            await subject!.publisher as? MockRTCPeerConnectionCoordinator
        )
        XCTAssertEqual(mockPublisher.timesCalled(.setAudioMaxBitrate), 1)
        XCTAssertEqual(
            mockPublisher.recordedInputPayload(
                AudioBitrateProfile.self,
                for: .setAudioMaxBitrate
            ),
            [.musicHighQuality]
        )
    }

    func test_setAudioBitrateProfile_sameMusicProfile_doesNotReapplyVP(
    ) async throws {
        try await subject.setAudioBitrateProfile(.musicHighQuality)
        let vpCount = mockAudioDeviceModuleSource.timesCalled(
            .setVoiceProcessingEnabled
        )

        try await subject.setAudioBitrateProfile(.musicHighQuality)

        XCTAssertEqual(
            mockAudioDeviceModuleSource.timesCalled(
                .setVoiceProcessingEnabled
            ),
            vpCount
        )
        await assertEqualAsync(
            await subject.audioBitrateProfile,
            .musicHighQuality
        )
    }

    func test_setAudioBitrateProfile_music_whenSessionInactive_skipsVPRebuild(
    ) async throws {
        let policy = MockAudioSessionPolicy()
        policy.stub(
            for: .configuration,
            with: AudioSessionConfiguration(
                isActive: false,
                category: .playAndRecord,
                mode: .voiceChat,
                options: [],
                overrideOutputAudioPort: .none
            )
        )
        await subject.audioSession.didUpdatePolicy(
            policy,
            callSettings: callSettings,
            ownCapabilities: [.sendAudio]
        )
        let vpCount = mockAudioDeviceModuleSource.timesCalled(
            .setVoiceProcessingEnabled
        )

        try await subject.setAudioBitrateProfile(.musicHighQuality)

        await assertEqualAsync(
            await subject.audioBitrateProfile,
            .musicHighQuality
        )
        XCTAssertFalse(
            Self.videoConfig.audioProcessingModule.config
                .isNoiseSuppressionEnabled
        )
        XCTAssertEqual(
            mockAudioDeviceModuleSource.timesCalled(
                .setVoiceProcessingEnabled
            ),
            vpCount
        )
    }

    func test_setAudioBitrateProfile_music_whenVPDisableFails_keepsVoiceProfile(
    ) async throws {
        mockAudioDeviceModuleSource.stub(
            for: .setVoiceProcessingEnabled,
            with: 1
        )

        do {
            try await subject.setAudioBitrateProfile(.musicHighQuality)
            XCTFail("VP disable must throw so music is not half-applied.")
        } catch {
            await assertEqualAsync(
                await subject.audioBitrateProfile,
                .voiceStandard
            )
        }
    }

    func test_cleanUp_withoutMusic_doesNotMutateSoftwareProcessingOrFilter(
    ) async throws {
        let module = Self.videoConfig.audioProcessingModule
        module.config.isNoiseSuppressionEnabled = false
        module.config.isHighpassFilterEnabled = false
        let filter = MockAudioFilter(id: "nc")
        module.setAudioFilter(filter)
        let vpCalls = mockAudioDeviceModuleSource
            .timesCalled(.setVoiceProcessingEnabled)

        await subject.cleanUp()

        XCTAssertFalse(module.config.isNoiseSuppressionEnabled)
        XCTAssertFalse(module.config.isHighpassFilterEnabled)
        XCTAssertEqual(module.activeAudioFilter?.id, "nc")
        XCTAssertEqual(
            mockAudioDeviceModuleSource.timesCalled(.setVoiceProcessingEnabled),
            vpCalls
        )
        module.config.isNoiseSuppressionEnabled = true
        module.config.isHighpassFilterEnabled = true
    }

    func test_cleanUp_whenMusicRestoreThrows_restoresSoftwareProcessing(
    ) async throws {
        let module = Self.videoConfig.audioProcessingModule
        let originalNoiseSuppression = module.config.isNoiseSuppressionEnabled
        let originalHighpassFilter = module.config.isHighpassFilterEnabled
        module.config.isNoiseSuppressionEnabled = true
        module.config.isHighpassFilterEnabled = true
        defer {
            module.config.isNoiseSuppressionEnabled = originalNoiseSuppression
            module.config.isHighpassFilterEnabled = originalHighpassFilter
        }
        try await subject.setAudioBitrateProfile(.musicHighQuality)
        mockAudioDeviceModuleSource.stub(
            for: .setVoiceProcessingEnabled,
            with: 1
        )

        await subject.cleanUp()

        await assertEqualAsync(
            await subject.audioBitrateProfile,
            .voiceStandard
        )
        XCTAssertTrue(
            Self.videoConfig.audioProcessingModule.config
                .isNoiseSuppressionEnabled
        )
        XCTAssertTrue(
            Self.videoConfig.audioProcessingModule.config
                .isHighpassFilterEnabled
        )
    }

    func test_cleanUp_whenMusicRestoreThrows_nextJoinRetriesVoiceProcessingEnable_(
    ) async throws {
        let module = Self.videoConfig.audioProcessingModule
        let originalNoiseSuppression = module.config.isNoiseSuppressionEnabled
        let originalHighpassFilter = module.config.isHighpassFilterEnabled
        module.config.isNoiseSuppressionEnabled = true
        module.config.isHighpassFilterEnabled = true
        defer {
            module.config.isNoiseSuppressionEnabled = originalNoiseSuppression
            module.config.isHighpassFilterEnabled = originalHighpassFilter
        }
        try await subject.setAudioBitrateProfile(.musicHighQuality)
        mockAudioDeviceModuleSource.stub(
            for: .setVoiceProcessingEnabled,
            with: 1
        )

        await subject.cleanUp()

        mockAudioDeviceModuleSource.stub(
            for: .setVoiceProcessingEnabled,
            with: 0
        )
        await subject.set(sessionID: .unique)
        try await prepare()

        XCTAssertEqual(
            mockAudioDeviceModuleSource.recordedInputPayload(
                Bool.self,
                for: .setVoiceProcessingEnabled
            )?.last,
            true
        )
        await assertEqualAsync(
            await subject.audioBitrateProfile,
            .voiceStandard
        )
        XCTAssertTrue(module.config.isNoiseSuppressionEnabled)
        XCTAssertTrue(module.config.isHighpassFilterEnabled)
    }

    // MARK: - didAddTrack

    func test_didAddTrack_audioOfExistingParticipant_shouldAddTrack() async throws {
        let participant = CallParticipant.dummy()
        let track = await subject
            .peerConnectionFactory
            .mockAudioTrack()
        await subject.enqueue { _ in [participant.sessionId: participant] }

        await subject.didAddTrack(
            track,
            type: .audio,
            for: participant.sessionId
        )

        await fulfillment {
            await self
                .subject
                .participants[participant.sessionId]?
                .audioTrack?
                .trackId == track.trackId
        }
    }

    func test_didAddTrack_videoOfExistingParticipant_shouldAddTrack() async throws {
        let participant = CallParticipant.dummy()
        let track = await subject
            .peerConnectionFactory
            .mockVideoTrack(forScreenShare: false)
        await subject.enqueue { _ in [participant.sessionId: participant] }

        await subject.didAddTrack(
            track,
            type: .video,
            for: participant.sessionId
        )

        await fulfillment {
            await self
                .subject
                .participants[participant.sessionId]?
                .track?
                .trackId == track.trackId
        }
    }

    func test_didAddTrack_screenSharingOfExistingParticipant_shouldAddTrack() async throws {
        let participant = CallParticipant.dummy()
        let track = await subject
            .peerConnectionFactory
            .mockVideoTrack(forScreenShare: true)
        await subject.enqueue { _ in [participant.sessionId: participant] }

        await subject.didAddTrack(
            track,
            type: .screenshare,
            for: participant.sessionId
        )

        await fulfillment {
            await self
                .subject
                .participants[participant.sessionId]?
                .screenshareTrack?
                .trackId == track.trackId
        }
    }

    func test_mediaFrameReporter_renderFrame_shouldReportFirstVideoFrameOnce() async throws {
        let reporter = MediaFrameReporter(clientEventReporter: mockClientEventReporter)
        let track = await subject
            .peerConnectionFactory
            .mockVideoTrack(forScreenShare: false)
        await reporter.reset(
            details: .init(
                sfuId: "sfu-1",
                callSessionId: "call-session-1"
            )
        )
        let renderer = try await captureFrameRenderer(
            track: track,
            type: .video,
            reporter: reporter
        )
        renderer.renderFrame(try makeVideoFrame())
        renderer.renderFrame(try makeVideoFrame())

        await fulfillment {
            await self.mockClientEventReporter.reportedEvents.count == 1
        }
        let events = await mockClientEventReporter.reportedEvents
        let event = events.first
        XCTAssertEqual(event?.stage, .firstVideoFrame)
        XCTAssertEqual(event?.details.sfuId, "sfu-1")
        XCTAssertEqual(event?.details.callSessionId, "call-session-1")
        XCTAssertEqual(event?.details.trackId, track.trackId)
    }

    func test_mediaFrameReporter_renderAudio_withNonSilentBuffer_shouldReportFirstAudioFrameOnce() async throws {
        let reporter = MediaFrameReporter(clientEventReporter: mockClientEventReporter)
        let track = await subject
            .peerConnectionFactory
            .mockAudioTrack()
        await reporter.reset(details: .init(sfuId: "sfu-1"))
        let renderer = try await captureFrameRenderer(
            track: track,
            type: .audio,
            reporter: reporter
        )
        renderer.render(pcmBuffer: makeAudioBuffer(samples: [0.1]))
        renderer.render(pcmBuffer: makeAudioBuffer(samples: [0.1]))

        await fulfillment {
            await self.mockClientEventReporter.reportedEvents.count == 1
        }
        let events = await mockClientEventReporter.reportedEvents
        XCTAssertEqual(
            events.first?.stage,
            .firstAudioFrame
        )
        XCTAssertEqual(events.first?.details.trackId, track.trackId)
    }

    func test_mediaFrameReporter_renderAudio_withSilentBuffer_doesNotReportFirstAudioFrame() async throws {
        let reporter = MediaFrameReporter(clientEventReporter: mockClientEventReporter)
        let track = await subject
            .peerConnectionFactory
            .mockAudioTrack()
        await reporter.reset(details: .init(sfuId: "sfu-1"))
        let renderer = try await captureFrameRenderer(
            track: track,
            type: .audio,
            reporter: reporter
        )
        renderer.render(pcmBuffer: makeAudioBuffer(samples: [0, 0]))

        await wait(for: 0.2)
        let events = await mockClientEventReporter.reportedEvents
        XCTAssertTrue(events.isEmpty)
    }

    // MARK: - didRemoveTrack

    func test_didRemoveTrack_audioOfExistingParticipant_shouldRemoveTrack() async throws {
        let participant = CallParticipant.dummy()
        let track = await subject
            .peerConnectionFactory
            .mockAudioTrack()
        await subject.enqueue { _ in [participant.sessionId: participant] }
        await subject.didAddTrack(track, type: .audio, for: participant.sessionId)

        await subject.didRemoveTrack(
            for: participant.sessionId,
            type: .audio
        )

        await fulfillment {
            await self
                .subject
                .participants[participant.sessionId]?
                .audioTrack == nil
        }
    }

    func test_didRemoveTrack_videoOfExistingParticipant_shouldRemoveTrack() async throws {
        let participant = CallParticipant.dummy()
        let track = await subject
            .peerConnectionFactory
            .mockVideoTrack(forScreenShare: false)
        await subject.enqueue { _ in [participant.sessionId: participant] }
        await subject.didAddTrack(track, type: .video, for: participant.sessionId)

        await subject.didRemoveTrack(
            for: participant.sessionId
        )

        await fulfillment {
            await self
                .subject
                .participants[participant.sessionId]?
                .track?
                .trackId == nil
        }
    }

    func test_didRemoveTrack_screenSharingOfExistingParticipant_shouldRemoveTrack() async throws {
        let participant = CallParticipant.dummy()
        let track = await subject
            .peerConnectionFactory
            .mockVideoTrack(forScreenShare: true)
        await subject.enqueue { _ in [participant.sessionId: participant] }
        await subject.didAddTrack(track, type: .screenshare, for: participant.sessionId)

        await subject.didRemoveTrack(
            for: participant.sessionId
        )

        await fulfillment {
            await self
                .subject
                .participants[participant.sessionId]?
                .screenshareTrack?
                .trackId == nil
        }
    }

    // MARK: - trackFor

    func test_trackFor_withVideo_shouldReturnCorrectTrack() async throws {
        let participant = CallParticipant.dummy()
        let track = await subject
            .peerConnectionFactory
            .mockVideoTrack(forScreenShare: false)
        await subject.enqueue { _ in [participant.sessionId: participant] }
        await subject.didAddTrack(track, type: .video, for: participant.sessionId)

        let actual = await subject.track(for: participant.sessionId, of: .video)

        XCTAssertEqual(track.trackId, actual?.trackId)
    }

    func test_trackFor_withScreenShare_shouldReturnCorrectTrack() async throws {
        let participant = CallParticipant.dummy()
        let track = await subject
            .peerConnectionFactory
            .mockVideoTrack(forScreenShare: true)
        await subject.enqueue { _ in [participant.sessionId: participant] }
        await subject.didAddTrack(track, type: .screenshare, for: participant.sessionId)

        let actual = await subject.track(for: participant.sessionId, of: .screenshare)

        XCTAssertEqual(track.trackId, actual?.trackId)
    }

    // MARK: - didUpdateVideoOptions

    func test_didUpdateVideoOptions_shouldUpdateVideoOptions() async throws {
        let sfuStack = MockSFUStack()
        sfuStack.setConnectionState(to: .connected(healthCheckInfo: .init()))
        await subject.set(sfuAdapter: sfuStack.adapter)
        try await subject.configurePeerConnections()
        let mockPublisher = try await XCTAsyncUnwrap(await subject!.publisher as? MockRTCPeerConnectionCoordinator)
        let mockSubscriber = try await XCTAsyncUnwrap(await subject.subscriber as? MockRTCPeerConnectionCoordinator)
        let newVideoOptions = VideoOptions(
            preferredCameraPosition: .back
        )

        await subject.set(videoOptions: newVideoOptions)

        XCTAssertEqual(mockPublisher.videoOptions.preferredCameraPosition, .back)
        XCTAssertEqual(mockSubscriber.videoOptions.preferredCameraPosition, .back)
    }

    // MARK: - didUpdateParticipants

    func test_didUpdateParticipants_shouldAssignTracksToParticipants() async throws {
        let initialParticipants: [String: CallParticipant] = [
            "1": .dummy(id: "1"),
            "2": .dummy(id: "2"),
            "3": .dummy(id: "3")
        ]
        let participantTracks: [String: RTCMediaStreamTrack] = [
            "1": await subject.peerConnectionFactory.mockAudioTrack(),
            "2": await subject.peerConnectionFactory.mockVideoTrack(forScreenShare: false),
            "3": await subject.peerConnectionFactory.mockVideoTrack(forScreenShare: true)
        ]
        await subject.enqueue { _ in initialParticipants }

        await subject.didAddTrack(participantTracks["1"]!, type: .audio, for: "1")
        await subject.didAddTrack(participantTracks["2"]!, type: .video, for: "2")
        await subject.didAddTrack(participantTracks["3"]!, type: .screenshare, for: "3")

        await subject.enqueue { _ in initialParticipants }

        await fulfillment {
            let participant1 = await self.subject.participants["1"]
            let participant2 = await self.subject.participants["2"]
            let participant3 = await self.subject.participants["3"]

            return participant1?.audioTrack?.trackId == participantTracks["1"]?.trackId
                && participant2?.track?.trackId == participantTracks["2"]?.trackId
                && participant3?.screenshareTrack?.trackId == participantTracks["3"]?.trackId
        }
    }

    func test_didUpdateParticipants_withIncomingVideoQualitySettings_shouldAssignTracksToParticipantsCorrectly() async throws {
        let initialParticipants: [String: CallParticipant] = [
            "1": .dummy(id: "1"),
            "2": .dummy(id: "2"),
            "3": .dummy(id: "3")
        ]
        let participantTracks: [String: RTCMediaStreamTrack] = [
            "1": await subject.peerConnectionFactory.mockAudioTrack(),
            "2": await subject.peerConnectionFactory.mockVideoTrack(forScreenShare: false),
            "3": await subject.peerConnectionFactory.mockVideoTrack(forScreenShare: true)
        ]
        await subject.set(incomingVideoQualitySettings: .disabled(group: .custom(sessionIds: ["2"])))
        await subject.enqueue { _ in initialParticipants }

        await subject.didAddTrack(participantTracks["1"]!, type: .audio, for: "1")
        await subject.didAddTrack(participantTracks["2"]!, type: .video, for: "2")
        await subject.didAddTrack(participantTracks["3"]!, type: .screenshare, for: "3")

        await subject.enqueue { _ in initialParticipants }

        await fulfillment {
            let participant1 = await self.subject.participants["1"]
            let participant2 = await self.subject.participants["2"]
            let participant3 = await self.subject.participants["3"]

            return participant1?.audioTrack?.trackId == participantTracks["1"]?.trackId
                && participant2?.track == nil
                && participant3?.screenshareTrack?.trackId == participantTracks["3"]?.trackId
        }
    }

    // MARK: - audioSessionDidUpdateCallSettings

    func test_audioSessionDidUpdateCallSettings_updatesCallSettingsAsExpected() async {
        let initialCallSettings = CallSettings(
            audioOn: false,
            videoOn: false,
            speakerOn: false,
            audioOutputOn: false,
            cameraPosition: .back
        )
        await subject.enqueueCallSettings { _ in initialCallSettings }
        await fulfillment {
            let currentValue = await self.subject.callSettings
            return currentValue == initialCallSettings
        }

        subject.audioSessionAdapterDidUpdateSpeakerOn(
            true,
            file: #file,
            function: #function,
            line: #line
        )

        await fulfillment { await self.subject.callSettings.speakerOn }
    }

    func test_audioSessionDidUpdateSpeakingWhileMuted_updatesPublishedValue() async {
        subject.audioSessionAdapterDidUpdateSpeakingWhileMuted(true)

        await fulfillment {
            await self.subject.isSpeakingWhileMuted
        }
    }

    // MARK: - updateCallSettings

    func test_updateCallSettings_noChanges_callSettingsDoNotChange() async {
        let sessionID = await subject.sessionID
        await subject.enqueueCallSettings { _ in .init(audioOn: true, videoOn: true) }
        var event = Stream_Video_Sfu_Event_TrackUnpublished()
        event.participant = Stream_Video_Sfu_Models_Participant()
        event.participant.sessionID = sessionID
        event.type = .screenShare

        await subject.updateCallSettings(from: event)

        await assertTrueAsync(await subject.callSettings.audioOn)
        await assertTrueAsync(await subject.callSettings.videoOn)
    }

    func test_updateCallSettings_withChangesInAudio_callSettingsDidUpdate() async {
        mockPermissions.stubMicrophonePermission(.granted)
        mockPermissions.stubCameraPermission(.granted)
        await subject.enqueueOwnCapabilities { [.sendAudio, .sendVideo] }
        let sessionID = await subject.sessionID
        await subject.enqueueCallSettings { _ in .init(audioOn: true, videoOn: true) }
        var event = Stream_Video_Sfu_Event_TrackUnpublished()
        event.participant = Stream_Video_Sfu_Models_Participant()
        event.participant.sessionID = sessionID
        event.type = .audio

        await subject.updateCallSettings(from: event)

        await fulfillment {
            let currentValue = await self.subject.callSettings
            return currentValue.audioOn == false && currentValue.videoOn == true
        }
    }

    func test_updateCallSettings_withChangesInVideo_callSettingsDidUpdate() async {
        mockPermissions.stubMicrophonePermission(.granted)
        mockPermissions.stubCameraPermission(.granted)
        await subject.enqueueOwnCapabilities { [.sendAudio, .sendVideo] }
        let sessionID = await subject.sessionID
        await subject.enqueueCallSettings { _ in .init(audioOn: true, videoOn: true) }
        var event = Stream_Video_Sfu_Event_TrackUnpublished()
        event.participant = Stream_Video_Sfu_Models_Participant()
        event.participant.sessionID = sessionID
        event.type = .video

        await subject.updateCallSettings(from: event)

        await fulfillment {
            let currentValue = await self.subject.callSettings
            return currentValue.audioOn == true && currentValue.videoOn == false
        }
    }

    // MARK: - enqueueCallSettings

    func test_enqueueCallSettings_withChanges_publisherWasUpdated() async throws {
        mockPermissions.stubMicrophonePermission(.granted)
        mockPermissions.stubCameraPermission(.granted)
        let sfuStack = MockSFUStack()
        await subject.set(sfuAdapter: sfuStack.adapter)
        await subject.enqueueOwnCapabilities { [.sendAudio, .sendVideo] }
        try await subject.configurePeerConnections()

        let newCallSettings = CallSettings(
            audioOn: false,
            videoOn: true,
            speakerOn: false,
            audioOutputOn: true,
            cameraPosition: .back
        )

        await subject.enqueueCallSettings { _ in newCallSettings }
        let mockPublisher = try await XCTAsyncUnwrap(await subject!.publisher as? MockRTCPeerConnectionCoordinator)

        await fulfillment {
            mockPublisher.timesCalled(.didUpdateCallSettings) == 1
        }

        let updatedCallSettings = try XCTUnwrap(
            mockPublisher.recordedInputPayload(CallSettings.self, for: .didUpdateCallSettings)?
                .first
        )
        XCTAssertEqual(updatedCallSettings, newCallSettings)
    }

    func test_givenMissingSendVideoCapability_whenEnqueueCallSettings_thenUnauthorizedUpdateIsRejected() async throws {
        mockPermissions.stubMicrophonePermission(.granted)
        mockPermissions.stubCameraPermission(.granted)
        let sfuStack = MockSFUStack()
        await subject.set(sfuAdapter: sfuStack.adapter)
        try await subject.configurePeerConnections()
        await subject.enqueueOwnCapabilities { [.sendAudio] }
        await fulfillment {
            let callSettings = await self.subject.callSettings
            return callSettings.audioOn == true && callSettings.videoOn == false
        }

        await subject.enqueueCallSettings { _ in .init(videoOn: true) }

        let mockPublisher = try await XCTAsyncUnwrap(
            await subject!.publisher as? MockRTCPeerConnectionCoordinator
        )
        await fulfillment {
            mockPublisher.timesCalled(.didUpdateCallSettings) == 1
        }

        let lastUpdatedCallSettings = try XCTUnwrap(
            mockPublisher.recordedInputPayload(
                CallSettings.self,
                for: .didUpdateCallSettings
            )?.last
        )
        XCTAssertTrue(lastUpdatedCallSettings.audioOn)
        XCTAssertFalse(lastUpdatedCallSettings.videoOn)
    }

    func test_givenMissingSendAudioCapability_whenEnqueueCallSettings_thenUnauthorizedUpdateIsRejected() async throws {
        mockPermissions.stubMicrophonePermission(.granted)
        mockPermissions.stubCameraPermission(.granted)
        let sfuStack = MockSFUStack()
        await subject.set(sfuAdapter: sfuStack.adapter)
        try await subject.configurePeerConnections()
        await subject.enqueueOwnCapabilities { [.sendVideo] }
        await fulfillment {
            let callSettings = await self.subject.callSettings
            return callSettings.audioOn == false && callSettings.videoOn == true
        }

        await subject.enqueueCallSettings { _ in .init(audioOn: true) }

        let mockPublisher = try await XCTAsyncUnwrap(
            await subject!.publisher as? MockRTCPeerConnectionCoordinator
        )
        await fulfillment {
            mockPublisher.timesCalled(.didUpdateCallSettings) == 1
        }

        let lastUpdatedCallSettings = try XCTUnwrap(
            mockPublisher.recordedInputPayload(
                CallSettings.self,
                for: .didUpdateCallSettings
            )?.last
        )
        XCTAssertFalse(lastUpdatedCallSettings.audioOn)
        XCTAssertTrue(lastUpdatedCallSettings.videoOn)
    }

    // MARK: - permissionsAdapter(_:audioOn:)

    func test_permissionsAdapter_audioOn_valueWasUpdated_publisherWasUpdated() async throws {
        let sfuStack = MockSFUStack()
        await subject.set(sfuAdapter: sfuStack.adapter)
        await subject.enqueueOwnCapabilities { [.sendAudio, .sendVideo] }
        try await subject.configurePeerConnections()
        await subject.enqueueCallSettings { _ in CallSettings(audioOn: false) }

        subject.permissionsAdapter(
            .init(
                subject,
                stagePublisher: stageSubject.eraseToAnyPublisher(),
                clientEventReporter: NoOpClientEventReporter()
            ),
            audioOn: true
        )

        let mockPublisher = try await XCTAsyncUnwrap(await subject!.publisher as? MockRTCPeerConnectionCoordinator)
        await fulfillment {
            mockPublisher.timesCalled(.didUpdateCallSettings) == 2
        }

        let updatedAudioOn = try XCTUnwrap(
            mockPublisher.recordedInputPayload(CallSettings.self, for: .didUpdateCallSettings)?
                .last?.audioOn
        )
        XCTAssertTrue(updatedAudioOn)
    }

    // MARK: - permissionsAdapter(_:videoOn:)

    func test_permissionsAdapter_videoOn_valueWasUpdated_publisherWasUpdated() async throws {
        let sfuStack = MockSFUStack()
        await subject.set(sfuAdapter: sfuStack.adapter)
        await subject.enqueueOwnCapabilities { [.sendAudio, .sendVideo] }
        try await subject.configurePeerConnections()
        await subject.enqueueCallSettings { _ in CallSettings(videoOn: false) }

        subject.permissionsAdapter(
            .init(
                subject,
                stagePublisher: stageSubject.eraseToAnyPublisher(),
                clientEventReporter: NoOpClientEventReporter()
            ),
            videoOn: true
        )

        let mockPublisher = try await XCTAsyncUnwrap(await subject!.publisher as? MockRTCPeerConnectionCoordinator)
        await fulfillment {
            mockPublisher.timesCalled(.didUpdateCallSettings) == 2
        }

        let updatedVideoOn = try XCTUnwrap(
            mockPublisher.recordedInputPayload(CallSettings.self, for: .didUpdateCallSettings)?
                .last?.videoOn
        )
        XCTAssertTrue(updatedVideoOn)
    }

    // MARK: - Private helpers

    private func assertNilAsync<T>(
        _ expression: @autoclosure () async throws -> T?,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async rethrows {
        let value = try await expression()
        XCTAssertNil(value, file: file, line: line)
    }

    private func assertEqualAsync<T: Equatable>(
        _ expression: @autoclosure () async throws -> T,
        _ expected: @autoclosure () async throws -> T,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async rethrows {
        let value = try await expression()
        let expectedValue = try await expected()
        XCTAssertEqual(value, expectedValue, file: file, line: line)
    }

    private func assertTrueAsync(
        _ expression: @autoclosure () async throws -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async rethrows {
        let value = try await expression()
        XCTAssertTrue(value, file: file, line: line)
    }

    private func assertFalseAsync(
        _ expression: @autoclosure () async throws -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async rethrows {
        let value = try await expression()
        XCTAssertFalse(value, file: file, line: line)
    }

    private func makeVideoFrame() throws -> RTCVideoFrame {
        RTCVideoFrame(
            buffer: RTCCVPixelBuffer(pixelBuffer: try .make()),
            rotation: ._0,
            timeStampNs: 0
        )
    }

    private func makeAudioBuffer(samples: [Float]) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48000,
            channels: 1,
            interleaved: false
        )!
        let buffer = AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: AVAudioFrameCount(samples.count)
        )!
        buffer.frameLength = AVAudioFrameCount(samples.count)
        if let channel = buffer.floatChannelData?.pointee {
            for (index, sample) in samples.enumerated() {
                channel[index] = sample
            }
        }
        return buffer
    }

    private func configureActiveCallKitAudio(audioOn: Bool = true) async throws {
        mockAudioDeviceModuleSource.stub(for: \.isMicrophoneMuted, with: true)
        await subject.enqueueOwnCapabilities { [.sendAudio] }
        await fulfillment { await self.subject.ownCapabilities == [.sendAudio] }
        await subject.enqueueCallSettings { _ in CallSettings(audioOn: audioOn, videoOn: false) }
        await fulfillment {
            let capabilities = await self.subject.ownCapabilities
            let settings = await self.subject.callSettings
            return capabilities == [.sendAudio] && settings.audioOn == audioOn
        }
        try await subject.configureAudioSession(source: .callKit(.init {}))
        try await mockAudioStore.audioStore.dispatch(.callKit(.activate(.sharedInstance()))).result()
        await fulfillment {
            let state = self.mockAudioStore.audioStore.state
            return state.isActive
                && state.webRTCAudioSessionConfiguration.isAudioEnabled
                && state.isMicrophoneMuted == !audioOn
                && self.mockAudioDeviceModuleSource.timesCalled(.initAndStartPlayout) > 0
        }
    }

    private func prepare(
        sfuStack: MockSFUStack = .init(),
        ownCapabilities: Set<OwnCapability> = [.changeMaxDuration, .sendAudio, .sendVideo],
        participants: [String: CallParticipant] = [.unique: .dummy()],
        participantPins: [PinInfo] = [.init(isLocal: true, pinnedAt: .init())]
    ) async throws {
        sfuStack.setConnectionState(to: .connected(healthCheckInfo: .init()))
        let callSettings = CallSettings(cameraPosition: .back)
        let videoFilter = VideoFilter(
            id: .unique,
            name: .unique,
            filter: { _ in fatalError() }
        )
        let sessionID = await subject.sessionID
        XCTAssertFalse(sessionID.isEmpty)
        await subject.set(sfuAdapter: sfuStack.adapter)
        await subject.set(videoFilter: videoFilter)
        await subject.enqueueOwnCapabilities { ownCapabilities }
        await subject.enqueueCallSettings { _ in callSettings }
        await subject.set(token: .unique)
        await subject.set(participantsCount: 12)
        await subject.set(anonymousCount: 22)
        await subject.set(participantPins: participantPins)
        await subject.enqueue { _ in participants }
        try await subject.configurePeerConnections()

        let statsAdapter = WebRTCStatsAdapter(
            sessionID: .unique,
            unifiedSessionID: .unique,
            isTracingEnabled: true,
            trackStorage: await subject.trackStorage
        )
        await subject.set(statsAdapter: statsAdapter)
    }

    // MARK: - E2EE

    func test_setE2EEManager_beforePeerConnections_succeeds() async throws {
        let mock = MockE2EEManager()

        try await subject.setE2EEManager(mock)

        let stored = await subject.e2eeManager
        XCTAssertTrue(stored === mock)
    }

    func test_setE2EEManager_nil_beforePeerConnections_clears() async throws {
        try await subject.setE2EEManager(MockE2EEManager())

        try await subject.setE2EEManager(nil)

        let stored = await subject.e2eeManager
        XCTAssertNil(stored)
    }

    func test_setE2EEManager_afterPeerConnections_throws() async throws {
        let sfuStack = MockSFUStack()
        await subject.set(sfuAdapter: sfuStack.adapter)
        try await subject.configurePeerConnections()

        do {
            try await subject.setE2EEManager(MockE2EEManager())
            XCTFail()
        } catch {
            XCTAssertTrue(error is ClientError)
        }
    }

    func test_cleanUp_keepsE2EEManager() async throws {
        let mock = MockE2EEManager()
        try await subject.setE2EEManager(mock)
        let sfuStack = MockSFUStack()
        await subject.set(sfuAdapter: sfuStack.adapter)
        try await subject.configurePeerConnections()

        await subject.cleanUp()

        let stored = await subject.e2eeManager
        XCTAssertTrue(stored === mock)
    }

    func test_attachDecryptor_unknownParticipant_decryptsWhenParticipantArrives() async throws {
        let mock = MockE2EEManager()
        try await subject.setE2EEManager(mock)
        let receiver = try makeReceiver()
        let lookupId = "lookup-1"

        await subject.attachDecryptor(
            lookupId: lookupId,
            trackType: .video,
            receiver: receiver
        )
        XCTAssertEqual(mock.decryptCalls.count, 0)

        let participant = CallParticipant.dummy(
            userId: "user-1",
            trackLookupPrefix: lookupId
        )
        await subject.enqueue { current in
            var next = current
            next[participant.sessionId] = participant
            return next
        }

        await fulfillment { mock.decryptCalls.count == 1 }
        XCTAssertEqual(mock.decryptCalls.first?.userId, "user-1")
        XCTAssertEqual(mock.decryptCalls.first?.trackType, .video)
    }

    private func makeReceiver() throws -> RTCRtpReceiver {
        if temporaryPeerConnection == nil {
            temporaryPeerConnection = try mockPeerConnectionFactory.makePeerConnection(
                configuration: .init(),
                constraints: .defaultConstraints,
                delegate: nil
            )
        }
        let transceiver = try XCTUnwrap(
            temporaryPeerConnection?.addTransceiver(of: .video)
        )
        return transceiver.receiver
    }
}

#if compiler(>=6.0)
extension OwnCapability: @retroactive Comparable {
    public static func < (
        lhs: OwnCapability,
        rhs: OwnCapability
    ) -> Bool {
        lhs.rawValue <= rhs.rawValue
    }
}
#else
extension OwnCapability: Comparable {
    public static func < (
        lhs: OwnCapability,
        rhs: OwnCapability
    ) -> Bool {
        lhs.rawValue <= rhs.rawValue
    }
}
#endif

/// Holds each stop open briefly, so that a parallel one can be seen.
private final class OverlapDetectingCaptureSession: AVCaptureSession,
    @unchecked Sendable {
    let stopRunningCount = Atomic<Int>(wrappedValue: 0)
    let didOverlap = Atomic<Bool>(wrappedValue: false)
    private let activeStops = Atomic<Int>(wrappedValue: 0)
    private let anotherStopStarted = DispatchSemaphore(value: 0)

    override nonisolated func stopRunning() {
        stopRunningCount.mutate { $0 + 1 }
        activeStops.mutate { $0 + 1 }
        if activeStops.wrappedValue > 1 {
            didOverlap.wrappedValue = true
            anotherStopStarted.signal()
        } else {
            _ = anotherStopStarted.wait(timeout: .now() + 0.2)
        }
        activeStops.mutate { $0 - 1 }
    }
}
