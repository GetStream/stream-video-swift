//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Combine
@testable import StreamVideo
@preconcurrency import XCTest

final class CallController_Tests: StreamVideoTestCase, @unchecked Sendable {

    private nonisolated(unsafe) static var videoConfig: VideoConfig! = .dummy()

    private lazy var mockPermissions: MockPermissionsStore! = .init()
    private lazy var defaultAPI: DefaultAPI! = DefaultAPI(
        basePath: "example.com",
        transport: httpClient,
        middlewares: []
    )
    private lazy var user: User! = .dummy()
    private lazy var callId: String! = .unique
    private lazy var callType: String! = .default
    private lazy var apiKey: String! = .unique
    private lazy var initialCallSettings: CallSettings! = .default
    private lazy var cachedLocation: String? = .unique
    private lazy var mockWebRTCCoordinatorFactory: MockWebRTCCoordinatorFactory! = .init(
        videoConfig: Self.videoConfig
    )
    private let madeHLSPlayers = MadePlayers()
    private lazy var hlsStateAdapter: HLSStateAdapter! = .init { [madeHLSPlayers] _ in
        let player = HLSPlayerHarness()
        madeHLSPlayers.players.append(player)
        return player.player
    }

    private lazy var subject: CallController! = .init(
        defaultAPI: defaultAPI,
        user: user,
        callId: callId,
        callType: callType,
        apiKey: apiKey,
        videoConfig: Self.videoConfig,
        initialCallSettings: initialCallSettings,
        cachedLocation: cachedLocation,
        webRTCCoordinatorFactory: mockWebRTCCoordinatorFactory,
        hlsStateAdapter: hlsStateAdapter
    )

    // MARK: - Lifecycle

    override class func tearDown() {
        Self.videoConfig = nil
        super.tearDown()
    }

    override func setUp() {
        super.setUp()
        _ = mockPermissions
    }

    override func tearDown() {
        mockPermissions.dismantle()

        subject = nil
        hlsStateAdapter = nil
        madeHLSPlayers.players = []
        mockWebRTCCoordinatorFactory = nil
        cachedLocation = nil
        apiKey = nil
        initialCallSettings = nil
        callType = nil
        callId = nil
        user = nil
        defaultAPI = nil
        httpClient = nil
        mockPermissions = nil
        super.tearDown()
    }

    // MARK: - init

    func test_init_propagatesInitialCallSettingsToWebRTCCoordinator() {
        let callSettings = CallSettings(
            audioOn: false,
            videoOn: false,
            cameraPosition: .back
        )
        self.initialCallSettings = callSettings

        _ = subject

        XCTAssertEqual(
            mockWebRTCCoordinatorFactory.buildCoordinatorWasCalled?.callSettings,
            callSettings
        )
    }

    func test_trace_forwardsTraceToStatsAdapter() async {
        let statsAdapter = MockWebRTCStatsAdapter()
        let expected = WebRTCTrace(status: .available(.great))

        await mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .coordinator
            .stateAdapter
            .set(statsAdapter: statsAdapter)

        await subject.trace(expected)

        XCTAssertEqual(
            statsAdapter.recordedInputPayload(
                WebRTCTrace.self,
                for: .trace
            )?.first,
            expected
        )
    }

    // MARK: - setCall

    func test_setCall_updatesSessionIdCorrectly() async throws {
        let call = await MockCall(.dummy())
        _ = subject
        subject.call = call

        await fulfilmentInMainActor { call.state.sessionId.isEmpty == false }
    }

    func test_setCall_speakingWhileMutedAlreadyTrue_updatesCallState() async throws {
        let call = await MockCall(.dummy())
        _ = subject

        await mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .coordinator
            .stateAdapter
            .set(isSpeakingWhileMuted: true)

        subject.call = call

        await fulfilmentInMainActor { call.state.isSpeakingWhileMuted }
    }

    func test_setCall_observesSpeakingWhileMutedUpdates() async throws {
        let call = await MockCall(.dummy())
        _ = subject
        subject.call = call

        await mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .coordinator
            .stateAdapter
            .set(isSpeakingWhileMuted: true)

        await fulfilmentInMainActor { call.state.isSpeakingWhileMuted }
    }

    func test_sfuCallEndedLiveEnded_marksCallBackstage() async throws {
        let call = await prepareCallForSFUEvents()
        var event = Stream_Video_Sfu_Event_CallEnded()
        event.reason = .liveEnded

        // The publisher drops events that arrive before subscription.
        await fulfilmentInMainActor {
            self.mockWebRTCCoordinatorFactory
                .mockCoordinatorStack
                .sfuStack
                .receiveEvent(.callEnded(event))
            return call.state.backstage
        }
    }

    func test_sfuErrorLiveEnded_marksCallBackstage() async throws {
        let call = await prepareCallForSFUEvents()
        var event = Stream_Video_Sfu_Event_Error()
        event.error.code = .liveEnded

        // The publisher drops events that arrive before subscription.
        await fulfilmentInMainActor {
            self.mockWebRTCCoordinatorFactory
                .mockCoordinatorStack
                .sfuStack
                .receiveEvent(.error(event))
            return call.state.backstage
        }
    }

    func test_sfuAdapterReplaced_liveEndedStillMarksBackstage() async throws {
        let call = await prepareCallForSFUEvents()
        var event = Stream_Video_Sfu_Event_CallEnded()
        event.reason = .liveEnded
        await fulfilmentInMainActor {
            self.mockWebRTCCoordinatorFactory
                .mockCoordinatorStack
                .sfuStack
                .receiveEvent(.callEnded(event))
            return call.state.backstage
        }
        await MainActor.run { call.state.backstage = false }
        let replacement = MockSFUStack()
        await mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .coordinator
            .stateAdapter
            .set(sfuAdapter: replacement.adapter)

        await fulfilmentInMainActor {
            replacement.receiveEvent(.callEnded(event))
            return call.state.backstage
        }
    }

    func test_sfuRefresh_liveEndedStillMarksBackstage() async throws {
        let call = await prepareCallForSFUEvents()
        var event = Stream_Video_Sfu_Event_CallEnded()
        event.reason = .liveEnded
        await fulfilmentInMainActor {
            self.mockWebRTCCoordinatorFactory
                .mockCoordinatorStack
                .sfuStack
                .receiveEvent(.callEnded(event))
            return call.state.backstage
        }
        await MainActor.run { call.state.backstage = false }
        let stack = mockWebRTCCoordinatorFactory.mockCoordinatorStack.sfuStack
        let refreshed = MockSFUWebSocket()
        stack.nextWebSocket = refreshed
        stack.adapter.refresh(
            webSocketConfiguration: .init(url: stack.adapter.connectURL)
        )

        await fulfilmentInMainActor {
            refreshed.inject(.callEnded(event))
            return call.state.backstage
        }
    }

    func test_backstageSetting_reachesWebRTCStage() async throws {
        let call = await MockCall(.dummy())
        _ = subject
        subject.call = call
        await MainActor.run {
            call.state.settings = .dummy(backstage: .dummy(enabled: true))
        }

        await fulfillment {
            await self.mockWebRTCCoordinatorFactory
                .mockCoordinatorStack
                .coordinator
                .stateAdapter
                .isBackstageEnabled
        }
    }

    func test_setCall_ownCapabilitiesUpdatedOnStateAdapter_updatesCallState() async throws {
        let call = await MockCall(.dummy())
        _ = subject
        subject.call = call

        await mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .coordinator
            .stateAdapter
            .enqueueOwnCapabilities { [.sendAudio] }

        await fulfilmentInMainActor { call.state.ownCapabilities == [.sendAudio] }
    }

    func test_setAudioBitrateProfile_beforeJoin_throwsWithoutChangingProfile() async {
        subject.call = await MockCall(.dummy())

        do {
            try await subject.setAudioBitrateProfile(.musicHighQuality)
            XCTFail("Expected a joined-call error.")
        } catch let error as ClientError {
            XCTAssertEqual(
                error.localizedDescription,
                "Audio bitrate profiles require a joined call."
            )
        } catch {
            XCTFail("Expected ClientError, got \(error).")
        }

        await assertEqualAsync(
            await mockWebRTCCoordinatorFactory
                .mockCoordinatorStack
                .coordinator
                .stateAdapter
                .audioBitrateProfile,
            .voiceStandard
        )
    }

    func test_setAudioBitrateProfile_hifiDisabled_musicThrows() async {
        let call = await MockCall(.dummy())
        await MainActor.run {
            call.state.session = .dummy()
            call.state.settings = .dummy(
                audio: .dummy(hifiAudioEnabled: false)
            )
        }
        subject.call = call

        do {
            try await subject.setAudioBitrateProfile(.musicHighQuality)
            XCTFail("Expected a hi-fi entitlement error.")
        } catch let error as ClientError {
            XCTAssertEqual(
                error.localizedDescription,
                "Hi-fi audio is not enabled on dashboard settings."
            )
        } catch {
            XCTFail("Expected ClientError, got \(error).")
        }
    }

    func test_setAudioBitrateProfile_hifiDisabled_voiceStandardDoesNotThrow(
    ) async throws {
        let call = await MockCall(.dummy())
        await MainActor.run {
            call.state.session = .dummy()
            call.state.settings = .dummy(
                audio: .dummy(hifiAudioEnabled: false)
            )
        }
        subject.call = call

        try await subject.setAudioBitrateProfile(.voiceStandard)

        await assertEqualAsync(
            await mockWebRTCCoordinatorFactory
                .mockCoordinatorStack
                .coordinator
                .stateAdapter
                .audioBitrateProfile,
            .voiceStandard
        )
    }

    // MARK: - joinCall

    func test_joinCall_callerOfRingingCall_passesRingWSSource() async throws {
        try await assertRingJoinSource(.ringWS)
    }

    func test_joinCall_pollFoundTheAccept_passesRingPollAPISource() async throws {
        try await assertRingJoinSource(.ringPollAPI) {
            $0.state.update(
                from: GetCallRingStateResponse.dummy(
                    acceptedBy: ["callee": Date()],
                    sessionId: "session-id"
                )
            )
        }
    }

    func test_joinCall_callIsNotRinging_passesNoRingSource() async throws {
        try await assertRingJoinSource(nil, isRinging: false)
    }

    func test_joinCall_coordinatorTransitionsToConnecting() async throws {
        let callSettings = CallSettings(cameraPosition: .back)
        let options = CreateCallOptions(team: .unique)
        let joinPolicy = WebRTCJoinPolicy.peerConnectionReadinessAware
        let expectedJoinSource = JoinSource.callKit(.init {})

        try await assertTransitionToStage(
            .connecting,
            operation: {
                /// We are wrapping in a task as we are not interested in the call result.
                Task {
                    try? await self
                        .subject
                        .joinCall(
                            create: true,
                            callSettings: callSettings,
                            options: options,
                            ring: true,
                            notify: true,
                            source: expectedJoinSource,
                            policy: joinPolicy
                        )
                }
            }
        ) { stage in
            let expectedStage = try XCTUnwrap(stage as? WebRTCCoordinator.StateMachine.Stage.ConnectingStage)
            XCTAssertEqual(expectedStage.options?.team, options.team)
            XCTAssertTrue(expectedStage.ring)
            XCTAssertTrue(expectedStage.notify)
            XCTAssertEqual(expectedStage.context.joinSource, expectedJoinSource)
            switch expectedStage.context.joinPolicy {
            case .default:
                XCTFail()
            case .peerConnectionReadinessAware:
                break
            }
            await self.assertEqualAsync(
                await self
                    .mockWebRTCCoordinatorFactory
                    .mockCoordinatorStack
                    .coordinator
                    .stateAdapter
                    .initialCallSettings,
                callSettings
            )
        }
    }

    func test_joinCall_withHighScaleHint_setsJoinRequestHint() async throws {
        let defaultAPI = MockDefaultAPIEndpoints()
        let webRTCCoordinatorFactory = MockWebRTCCoordinatorFactory(
            videoConfig: Self.videoConfig
        )
        let subject = CallController(
            defaultAPI: defaultAPI,
            user: user,
            callId: callId,
            callType: callType,
            apiKey: apiKey,
            videoConfig: Self.videoConfig,
            initialCallSettings: initialCallSettings,
            cachedLocation: cachedLocation,
            webRTCCoordinatorFactory: webRTCCoordinatorFactory
        )
        let expectedResponse = JoinCallResponse.dummy()
        let options = CreateCallOptions(
            highScaleLivestreamPublisherHint: true
        )
        defaultAPI.stub(for: .joinCall, with: expectedResponse)
        webRTCCoordinatorFactory
            .mockCoordinatorStack
            .coordinator
            .stateMachine
            .currentStage
            .context
            .authenticator = CallAuthenticationBackedWebRTCAuthenticator(
                sfuAdapter: webRTCCoordinatorFactory
                    .mockCoordinatorStack
                    .sfuStack
                    .adapter
            )

        let joinTask = Task {
            try await subject.joinCall(
                create: true,
                callSettings: nil,
                options: options,
                ring: false,
                notify: false,
                source: .inApp
            )
        }

        await fulfillment {
            defaultAPI.timesCalled(.joinCall) == 1
        }

        await fulfillment {
            webRTCCoordinatorFactory
                .mockCoordinatorStack
                .coordinator
                .stateMachine
                .currentStage
                .id == .joining
        }
        webRTCCoordinatorFactory
            .mockCoordinatorStack
            .sfuStack
            .setConnectionState(to: .connected(healthCheckInfo: .init()))
        webRTCCoordinatorFactory.mockCoordinatorStack.joinResponse([])

        _ = try await joinTask.value

        let request = try XCTUnwrap(
            defaultAPI.recordedInputPayload(
                (String, String, JoinCallRequest).self,
                for: .joinCall
            )?.first?.2
        )

        XCTAssertEqual(request.hintHighScaleLivestreamPublisher, true)
    }

    func test_joinCall_withE2EEManager_setsJoinRequestE2EE() async throws {
        let defaultAPI = MockDefaultAPIEndpoints()
        let webRTCCoordinatorFactory = MockWebRTCCoordinatorFactory(
            videoConfig: Self.videoConfig
        )
        let subject = CallController(
            defaultAPI: defaultAPI,
            user: user,
            callId: callId,
            callType: callType,
            apiKey: apiKey,
            videoConfig: Self.videoConfig,
            initialCallSettings: initialCallSettings,
            cachedLocation: cachedLocation,
            webRTCCoordinatorFactory: webRTCCoordinatorFactory
        )
        try await subject.setE2EEManager(MockE2EEManager())
        let expectedResponse = JoinCallResponse.dummy()
        defaultAPI.stub(for: .joinCall, with: expectedResponse)
        webRTCCoordinatorFactory
            .mockCoordinatorStack
            .coordinator
            .stateMachine
            .currentStage
            .context
            .authenticator = CallAuthenticationBackedWebRTCAuthenticator(
                sfuAdapter: webRTCCoordinatorFactory
                    .mockCoordinatorStack
                    .sfuStack
                    .adapter
            )

        let joinTask = Task {
            try await subject.joinCall(
                create: true,
                callSettings: nil,
                options: nil,
                ring: false,
                notify: false,
                source: .inApp
            )
        }

        await fulfillment {
            defaultAPI.timesCalled(.joinCall) == 1
        }

        await fulfillment {
            webRTCCoordinatorFactory
                .mockCoordinatorStack
                .coordinator
                .stateMachine
                .currentStage
                .id == .joining
        }
        webRTCCoordinatorFactory
            .mockCoordinatorStack
            .sfuStack
            .setConnectionState(to: .connected(healthCheckInfo: .init()))
        webRTCCoordinatorFactory.mockCoordinatorStack.joinResponse([])

        _ = try await joinTask.value

        let request = try XCTUnwrap(
            defaultAPI.recordedInputPayload(
                (String, String, JoinCallRequest).self,
                for: .joinCall
            )?.first?.2
        )

        XCTAssertEqual(request.e2ee, true)
    }

    func test_joinCall_withHLSPlaybackEnabled_declaresHlsInTheJoinRequest() async throws {
        let request = try await fullJoinRequest(enableHLSPlayback: true)

        XCTAssertEqual(request.playbackCapabilities, ["hls"])
    }

    func test_joinCall_byDefault_doesNotDeclareHlsInTheJoinRequest() async throws {
        let request = try await fullJoinRequest(enableHLSPlayback: false)

        XCTAssertNil(request.playbackCapabilities)
    }

    func test_joinCall_setsJoinRequestUnifiedSessionIdOfTheCoordinator() async throws {
        let defaultAPI = MockDefaultAPIEndpoints()
        let webRTCCoordinatorFactory = MockWebRTCCoordinatorFactory(
            videoConfig: Self.videoConfig
        )
        let subject = CallController(
            defaultAPI: defaultAPI,
            user: user,
            callId: callId,
            callType: callType,
            apiKey: apiKey,
            videoConfig: Self.videoConfig,
            initialCallSettings: initialCallSettings,
            cachedLocation: cachedLocation,
            webRTCCoordinatorFactory: webRTCCoordinatorFactory
        )
        let expectedResponse = JoinCallResponse.dummy()
        defaultAPI.stub(for: .joinCall, with: expectedResponse)
        webRTCCoordinatorFactory
            .mockCoordinatorStack
            .coordinator
            .stateMachine
            .currentStage
            .context
            .authenticator = CallAuthenticationBackedWebRTCAuthenticator(
                sfuAdapter: webRTCCoordinatorFactory
                    .mockCoordinatorStack
                    .sfuStack
                    .adapter
            )

        let joinTask = Task {
            try await subject.joinCall(
                create: true,
                callSettings: nil,
                options: nil,
                ring: false,
                notify: false,
                source: .inApp
            )
        }

        await fulfillment {
            defaultAPI.timesCalled(.joinCall) == 1
        }

        await fulfillment {
            webRTCCoordinatorFactory
                .mockCoordinatorStack
                .coordinator
                .stateMachine
                .currentStage
                .id == .joining
        }
        webRTCCoordinatorFactory
            .mockCoordinatorStack
            .sfuStack
            .setConnectionState(to: .connected(healthCheckInfo: .init()))
        webRTCCoordinatorFactory.mockCoordinatorStack.joinResponse([])

        _ = try await joinTask.value

        let request = try XCTUnwrap(
            defaultAPI.recordedInputPayload(
                (String, String, JoinCallRequest).self,
                for: .joinCall
            )?.first?.2
        )

        let unifiedSessionId = await webRTCCoordinatorFactory
            .mockCoordinatorStack
            .coordinator
            .stateAdapter
            .unifiedSessionId
        XCTAssertFalse(unifiedSessionId.isEmpty)
        XCTAssertEqual(request.unifiedSessionId, unifiedSessionId)
    }

    // MARK: - playbackType reset

    @MainActor
    func test_leave_afterHLSPlayback_resetsPlaybackTypeToWebRTC() async throws {
        let call = Call.dummy(callController: subject)
        call.state.playbackType = .hls(try XCTUnwrap(URL(string: "https://example.com/live.m3u8")))

        subject.leave(reason: nil)

        await fulfilmentInMainActor { call.state.playbackType == .webRTC }
    }

    @MainActor
    func test_cleanUp_afterHLSPlayback_resetsPlaybackTypeToWebRTC() async throws {
        let call = Call.dummy(callController: subject)
        call.state.playbackType = .hls(try XCTUnwrap(URL(string: "https://example.com/live.m3u8")))

        subject.cleanUp()

        await fulfilmentInMainActor { call.state.playbackType == .webRTC }
    }

    @MainActor
    func test_idleStage_afterHLSPlayback_resetsPlaybackTypeToWebRTC() async throws {
        let call = Call.dummy(callController: subject)
        call.state.playbackType = .hls(try XCTUnwrap(URL(string: "https://example.com/live.m3u8")))
        subject.observeWebRTCStateUpdated()

        mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .coordinator
            .stateMachine
            .transition(MockTestOnlyStage(id: .idle, context: .init()))

        await fulfilmentInMainActor { call.state.playbackType == .webRTC }
    }

    // MARK: - HLS player

    @MainActor
    func test_hlsPlayer_whenTheCallPlaysHLS_returnsOnePlayerForEveryRequest() async throws {
        let call = try makeHLSPlayerCall()

        let first = await call.hlsPlayer()
        let second = await call.hlsPlayer()

        XCTAssertNotNil(first)
        XCTAssertTrue(first === second)
        XCTAssertEqual(madeHLSPlayers.players.count, 1)
    }

    @MainActor
    func test_hlsPlayer_whenTheCallDoesNotPlayHLS_returnsNil() async throws {
        let call = try makeHLSPlayerCall()
        call.state.playbackType = .webRTC

        let player = await call.hlsPlayer()

        XCTAssertNil(player)
        XCTAssertTrue(madeHLSPlayers.players.isEmpty)
    }

    @MainActor
    func test_hlsPlayer_afterTheCallLeft_returnsNil() async throws {
        let call = try makeHLSPlayerCall()
        _ = await call.hlsPlayer()

        subject.leave(reason: nil)
        await fulfilmentInMainActor { call.state.playbackType == .webRTC }
        let player = await call.hlsPlayer()

        XCTAssertNil(player)
    }

    @MainActor
    func test_leave_afterHLSPlayer_freesThePlayer() async throws {
        let call = try makeHLSPlayerCall()
        _ = await call.hlsPlayer()

        subject.leave(reason: nil)

        await fulfillment { [madeHLSPlayers] in madeHLSPlayers.players.first?.pauseCount == 1 }
    }

    @MainActor
    func test_cleanUp_afterHLSPlayer_freesThePlayer() async throws {
        let call = try makeHLSPlayerCall()
        _ = await call.hlsPlayer()

        subject.cleanUp()

        await fulfillment { [madeHLSPlayers] in madeHLSPlayers.players.first?.pauseCount == 1 }
    }

    // MARK: - joinCall (HLS grant)

    func test_joinCall_hlsGrant_returnsTheGrantAndEntersHLSPlayback() async throws {
        let grant = JoinCallResponse.dummyHLSGrant()
        let (subject, stack) = makeHLSJoinSubject(response: grant)

        let response = try await subject.joinCall(callSettings: nil, source: .inApp, enableHLSPlayback: true)

        XCTAssertEqual(response, grant)
        XCTAssertEqual(stack.coordinator.stateMachine.currentStage.id, .hlsPlayback)
    }

    func test_joinCall_hlsGrant_doesNotConnectToSFUOrStartMedia() async throws {
        let (subject, stack) = makeHLSJoinSubject(response: .dummyHLSGrant())

        _ = try await subject.joinCall(callSettings: nil, source: .inApp, enableHLSPlayback: true)

        let stateAdapter = stack.coordinator.stateAdapter
        let sfuAdapter = await stateAdapter.sfuAdapter
        let publisher = await stateAdapter.publisher
        let subscriber = await stateAdapter.subscriber
        let statsAdapter = await stateAdapter.statsAdapter
        let didActivateAudioSession = await stateAdapter.audioSession.didPerformActivation
        XCTAssertNil(sfuAdapter)
        XCTAssertNil(publisher)
        XCTAssertNil(subscriber)
        XCTAssertNil(statsAdapter)
        XCTAssertFalse(didActivateAudioSession)
    }

    func test_joinCall_hlsGrant_configuresAndActivatesThePlaybackAudioSession() async throws {
        let mockAudioStore = MockRTCAudioStore()
        mockAudioStore.makeShared()
        addTeardownBlock { try await mockAudioStore.dismantle() }
        let (subject, stack) = makeHLSJoinSubject(
            response: .dummyHLSGrant(),
            audioStore: mockAudioStore
        )

        _ = try await subject.joinCall(callSettings: nil, source: .inApp, enableHLSPlayback: true)

        let identifier = await stack.coordinator.stateAdapter.hlsAudioSession.identifier
        let state = mockAudioStore.audioStore.state
        XCTAssertEqual(state.audioSessionConfiguration.category, .playback)
        XCTAssertEqual(state.audioSessionConfiguration.mode, .moviePlayback)
        XCTAssertEqual(state.activeSessionIdentifier, identifier)
        XCTAssertTrue(state.isActive)
    }

    func test_leave_afterHLSJoin_deactivatesThePlaybackAudioSession() async throws {
        let mockAudioStore = MockRTCAudioStore()
        mockAudioStore.makeShared()
        addTeardownBlock { try await mockAudioStore.dismantle() }
        let (subject, stack) = makeHLSJoinSubject(
            response: .dummyHLSGrant(),
            audioStore: mockAudioStore
        )
        _ = try await subject.joinCall(callSettings: nil, source: .inApp, enableHLSPlayback: true)

        stack.coordinator.leave(reason: nil)
        await fulfillment { stack.coordinator.stateMachine.currentStage.id == .idle }

        let state = mockAudioStore.audioStore.state
        XCTAssertFalse(state.isActive)
        XCTAssertEqual(state.activeSessionIdentifier, "")
    }

    func test_leave_afterHLSJoinTookTheStoreFromAnotherCall_releasesTheStore() async throws {
        let mockAudioStore = MockRTCAudioStore()
        mockAudioStore.makeShared()
        addTeardownBlock { try await mockAudioStore.dismantle() }
        try await mockAudioStore.audioStore
            .dispatch(.setActiveSessionIdentifier("other-call"))
            .result()
        let (subject, stack) = makeHLSJoinSubject(
            response: .dummyHLSGrant(),
            audioStore: mockAudioStore
        )
        _ = try await subject.joinCall(callSettings: nil, source: .inApp, enableHLSPlayback: true)

        stack.coordinator.leave(reason: nil)
        await fulfillment { stack.coordinator.stateMachine.currentStage.id == .idle }

        let state = mockAudioStore.audioStore.state
        XCTAssertEqual(state.activeSessionIdentifier, "")
        XCTAssertFalse(state.isActive)
    }

    func test_joinCall_hlsGrant_reachesTheCallStateWithAudioAndVideoOff() async throws {
        let (subject, _) = makeHLSJoinSubject(
            response: .dummyHLSGrant(ownCapabilities: [.sendAudio, .sendVideo])
        )
        let call = Call.dummy(callController: subject)

        _ = try await subject.joinCall(callSettings: nil, source: .inApp, enableHLSPlayback: true)

        await fulfilmentInMainActor {
            !call.state.callSettings.audioOn && !call.state.callSettings.videoOn
        }
    }

    func test_joinCall_hlsGrant_speakerAudioOutputUpdatesTheCallState() async throws {
        let (subject, _) = makeHLSJoinSubject(response: .dummyHLSGrant())
        let call = Call.dummy(callController: subject)
        _ = try await subject.joinCall(callSettings: nil, source: .inApp, enableHLSPlayback: true)

        try await call.speaker.disableAudioOutput()
        await fulfilmentInMainActor { !call.state.callSettings.audioOutputOn }

        try await call.speaker.enableAudioOutput()
        await fulfilmentInMainActor { call.state.callSettings.audioOutputOn }
    }

    func test_joinCall_withHLSPlaybackEnabled_afterAFailedFirstAttempt_declaresPlaybackCapabilitiesAgain() async throws {
        let stack = mockWebRTCCoordinatorFactory.mockCoordinatorStack
        let authenticator = stack.webRTCAuthenticator
        authenticator.stub(
            for: .authenticate,
            with: Result<(SFUAdapter, JoinCallResponse), Error>
                .failure(ClientError("auth failed"))
        )

        for _ in 0..<2 {
            stack.coordinator.stateMachine.currentStage.context.authenticator = authenticator
            _ = try? await subject.joinCall(callSettings: nil, source: .inApp, enableHLSPlayback: true)
            await fulfillment { stack.coordinator.stateMachine.currentStage.id == .idle }
        }

        XCTAssertEqual(authenticator.declaredPlaybackCapabilities, [true, true])
    }

    // MARK: - HLS call ended

    @MainActor
    func test_hlsPlaybackStage_callEndedEventForTheCall_leavesWithRemoteEventInitiator() async throws {
        let call = MockCall(.dummy(callController: subject))
        await enterStage(.hlsPlayback)
        await drainMainQueue()

        await call.onEvent(callEndedEvent(for: call.cId))

        await fulfilmentInMainActor { call.leaveInitiators == [.remoteEvent] }
    }

    @MainActor
    func test_hlsPlaybackStage_callEndedBeforeTheStageStarts_leavesWithRemoteEventInitiator() async throws {
        let call = MockCall(.dummy(callController: subject))
        await call.onEvent(callEndedEvent(for: call.cId))

        await enterStage(.hlsPlayback)

        await fulfilmentInMainActor { call.leaveInitiators == [.remoteEvent] }
    }

    @MainActor
    func test_hlsPlaybackStage_callEndedEventForAnotherCall_doesNotLeave() async throws {
        let call = MockCall(.dummy(callController: subject))
        await enterStage(.hlsPlayback)
        await drainMainQueue()

        await call.onEvent(callEndedEvent(for: "default:\(String.unique)"))
        await drainMainQueue()

        XCTAssertTrue(call.leaveInitiators.isEmpty)
    }

    /// A join response can carry an `endedAt` that the viewer did not cause.
    /// The call state still holds the previous join when the stage arrives.
    @MainActor
    func test_hlsPlaybackStage_endedAtFromTheJoinResponse_doesNotLeave() async throws {
        let call = MockCall(.dummy(callController: subject))
        let response = JoinCallResponse.dummyHLSGrant(
            call: .dummy(cid: call.cId, endedAt: Date(timeIntervalSince1970: 100))
        )
        await enterHLSPlayback(joining: response)
        await drainMainQueue()
        call.state.update(from: response)
        await drainMainQueue()

        XCTAssertTrue(call.leaveInitiators.isEmpty)
    }

    @MainActor
    func test_hlsPlaybackStage_callEndedAfterAStaleEndedAt_leavesWithRemoteEventInitiator() async throws {
        let call = MockCall(.dummy(callController: subject))
        let response = JoinCallResponse.dummyHLSGrant(
            call: .dummy(cid: call.cId, endedAt: Date(timeIntervalSince1970: 100))
        )
        await enterHLSPlayback(joining: response)
        await drainMainQueue()
        call.state.update(from: response)

        await call.onEvent(callEndedEvent(for: call.cId))

        await fulfilmentInMainActor { call.leaveInitiators == [.remoteEvent] }
    }

    // MARK: - HLS backstage

    @MainActor
    func test_hlsPlaybackStage_backstageWithoutJoinBackstage_leavesWithRemoteEventInitiator() async throws {
        let call = MockCall(.dummy(callController: subject))
        await setOwnCapabilities([.sendAudio], of: call)
        await enterStage(.hlsPlayback)
        await drainMainQueue()

        call.state.backstage = true

        await fulfilmentInMainActor { call.leaveInitiators == [.remoteEvent] }
    }

    @MainActor
    func test_hlsPlaybackStage_joinResponseWasBackstage_doesNotLeave() async throws {
        let call = MockCall(.dummy(callController: subject))
        await setOwnCapabilities([.sendAudio], of: call)
        let response = JoinCallResponse.dummyHLSGrant(
            call: .dummy(backstage: true, cid: call.cId)
        )
        call.state.update(from: response)

        await enterHLSPlayback(joining: response)
        await drainMainQueue()

        XCTAssertTrue(call.leaveInitiators.isEmpty)
    }

    /// The call can go backstage between the join response and the stage.
    @MainActor
    func test_hlsPlaybackStage_wentBackstageAfterTheJoinResponse_leaves() async throws {
        let call = MockCall(.dummy(callController: subject))
        await setOwnCapabilities([.sendAudio], of: call)
        let response = JoinCallResponse.dummyHLSGrant(
            call: .dummy(backstage: false, cid: call.cId)
        )
        call.state.backstage = true

        await enterHLSPlayback(joining: response)

        await fulfilmentInMainActor { call.leaveInitiators == [.remoteEvent] }
    }

    /// A republished `true` is not a new change of the call.
    @MainActor
    func test_hlsPlaybackStage_backstageRepublished_leavesOnlyForTheRealChange() async throws {
        let call = MockCall(.dummy(callController: subject))
        await setOwnCapabilities([.sendAudio], of: call)
        let response = JoinCallResponse.dummyHLSGrant(
            call: .dummy(backstage: true, cid: call.cId)
        )
        call.state.update(from: response)
        await enterHLSPlayback(joining: response)
        await drainMainQueue()

        call.state.backstage = true
        call.state.backstage = false
        call.state.backstage = true

        // Only the change from `false` to `true` leaves, one time.
        await fulfilmentInMainActor { call.leaveInitiators == [.remoteEvent] }
        await drainMainQueue()
        XCTAssertEqual(call.leaveInitiators, [.remoteEvent])
    }

    @MainActor
    func test_hlsPlaybackStage_backstageWithJoinBackstage_doesNotLeave() async throws {
        let call = MockCall(.dummy(callController: subject))
        await setOwnCapabilities([.joinBackstage], of: call)
        await enterStage(.hlsPlayback)
        await drainMainQueue()

        call.state.backstage = true
        await drainMainQueue()

        XCTAssertTrue(call.leaveInitiators.isEmpty)
    }

    /// The leave runs in a task, so the stage can end before it runs.
    @MainActor
    func test_hlsPlaybackStage_callEndedThenPlaybackEndsBeforeTheLeaveRuns_doesNotLeave() async throws {
        let call = MockCall(.dummy(callController: subject))
        await enterStage(.hlsPlayback)
        await drainMainQueue()

        call.state.endedAt = Date()
        call.state.playbackType = .webRTC
        await drainMainQueue()

        XCTAssertTrue(call.leaveInitiators.isEmpty)
    }

    /// An end that arrives while the call is not on HLS must not use up the
    /// subscription.
    @MainActor
    func test_hlsPlaybackStage_endedAtWhileNotPlayingHLS_thenHLSCallEnds_leavesWithRemoteEventInitiator() async throws {
        let call = MockCall(.dummy(callController: subject))
        await enterStage(.hlsPlayback)
        await drainMainQueue()
        call.state.playbackType = .webRTC
        call.state.endedAt = Date()
        await drainMainQueue()
        XCTAssertTrue(call.leaveInitiators.isEmpty)

        markCallAsPlayingHLS()
        call.state.endedAt = Date().addingTimeInterval(10)

        await fulfilmentInMainActor { call.leaveInitiators == [.remoteEvent] }
    }

    @MainActor
    func test_hlsPlaybackStage_backstageThenPlaybackEndsBeforeTheLeaveRuns_doesNotLeave() async throws {
        let call = MockCall(.dummy(callController: subject))
        await setOwnCapabilities([.sendAudio], of: call)
        await enterStage(.hlsPlayback)
        await drainMainQueue()

        call.state.backstage = true
        call.state.playbackType = .webRTC
        await drainMainQueue()

        XCTAssertTrue(call.leaveInitiators.isEmpty)
    }

    @MainActor
    func test_joinedStage_callEndedEvent_doesNotLeave() async throws {
        let call = MockCall(.dummy(callController: subject))
        await enterStage(.joined)
        await drainMainQueue()

        await call.onEvent(callEndedEvent(for: call.cId))
        await drainMainQueue()

        XCTAssertTrue(call.leaveInitiators.isEmpty)
    }

    @MainActor
    func test_hlsPlaybackStageLeft_callEndedEvent_doesNotLeave() async throws {
        let call = MockCall(.dummy(callController: subject))
        await enterStage(.hlsPlayback)
        await drainMainQueue()
        await enterStage(.joined)
        await drainMainQueue()

        await call.onEvent(callEndedEvent(for: call.cId))
        await drainMainQueue()

        XCTAssertTrue(call.leaveInitiators.isEmpty)
    }

    @MainActor
    func test_hlsPlaybackStage_participantCountsEvent_updatesParticipantCount() async throws {
        let call = Call.dummy(callController: subject)
        await enterStage(.hlsPlayback)
        await drainMainQueue()

        await call.onEvent(
            .coordinatorEvent(
                .typeCallSessionParticipantCountsUpdatedEvent(
                    .init(
                        anonymousParticipantCount: 0,
                        callCid: call.cId,
                        createdAt: .init(),
                        participantsCountByRole: ["user": 5, "admin": 2],
                        sessionId: call.state.sessionId
                    )
                )
            )
        )

        await fulfilmentInMainActor { call.state.participantCount == 7 }
    }

    func test_authenticateCall_declaringPlaybackCapabilities_setsJoinRequestPlaybackCapabilities() async throws {
        let request = try await joinRequest(declaresPlaybackCapabilities: true)

        XCTAssertEqual(request.playbackCapabilities, ["hls"])
        XCTAssertNil(request.prefer)
    }

    func test_authenticateCall_withRingId_setsJoinRequestRingId() async throws {
        let request = try await joinRequest(declaresPlaybackCapabilities: false, ringId: "ring-1")

        XCTAssertEqual(request.ringId, "ring-1")
    }

    func test_authenticateCall_withoutRingId_leavesJoinRequestRingIdNil() async throws {
        let request = try await joinRequest(declaresPlaybackCapabilities: false, ringId: nil)

        XCTAssertNil(request.ringId)
    }

    func test_joinCall_withoutHighScaleHint_clearsRequestHint() async throws {
        let defaultAPI = MockDefaultAPIEndpoints()
        let webRTCCoordinatorFactory = MockWebRTCCoordinatorFactory(
            videoConfig: Self.videoConfig
        )
        let subject = CallController(
            defaultAPI: defaultAPI,
            user: user,
            callId: callId,
            callType: callType,
            apiKey: apiKey,
            videoConfig: Self.videoConfig,
            initialCallSettings: initialCallSettings,
            cachedLocation: cachedLocation,
            webRTCCoordinatorFactory: webRTCCoordinatorFactory
        )
        let expectedResponse = JoinCallResponse.dummy()
        defaultAPI.stub(for: .joinCall, with: expectedResponse)
        webRTCCoordinatorFactory
            .mockCoordinatorStack
            .coordinator
            .stateMachine
            .currentStage
            .context
            .authenticator = CallAuthenticationBackedWebRTCAuthenticator(
                sfuAdapter: webRTCCoordinatorFactory
                    .mockCoordinatorStack
                    .sfuStack
                    .adapter
            )

        let joinTask = Task {
            try await subject.joinCall(
                create: true,
                callSettings: nil,
                options: nil,
                ring: false,
                notify: false,
                source: .inApp
            )
        }

        await fulfillment {
            defaultAPI.timesCalled(.joinCall) == 1
        }

        await fulfillment {
            webRTCCoordinatorFactory
                .mockCoordinatorStack
                .coordinator
                .stateMachine
                .currentStage
                .id == .joining
        }
        webRTCCoordinatorFactory
            .mockCoordinatorStack
            .sfuStack
            .setConnectionState(to: .connected(healthCheckInfo: .init()))
        webRTCCoordinatorFactory.mockCoordinatorStack.joinResponse([])

        _ = try await joinTask.value

        let request = try XCTUnwrap(
            defaultAPI.recordedInputPayload(
                (String, String, JoinCallRequest).self,
                for: .joinCall
            )?.first?.2
        )

        XCTAssertNil(request.hintHighScaleLivestreamPublisher)
    }

    func test_joinCall_whenAuthenticationFails_rethrowsOriginalError() async {
        let expectedError = ClientError("auth failed")
        mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .webRTCAuthenticator
            .stub(
                for: .authenticate,
                with: Result<
                    (SFUAdapter, JoinCallResponse),
                    Error
                >.failure(expectedError)
            )

        do {
            _ = try await subject.joinCall(
                create: true,
                callSettings: nil,
                options: nil,
                ring: false,
                notify: false,
                source: .inApp
            )
            XCTFail("Expected joinCall to throw when authentication fails.")
        } catch {
            if let error = error as? ClientError {
                XCTAssertEqual(
                    error.localizedDescription,
                    expectedError.localizedDescription
                )
            } else {
                XCTFail("Expected ClientError to be thrown.")
            }
        }
        XCTAssertEqual(
            mockWebRTCCoordinatorFactory
                .mockCoordinatorStack
                .webRTCAuthenticator
                .timesCalled(.authenticate),
            1
        )
    }

    func test_joinCall_whenPreviousAttemptFails_thenNextAttemptUsesFreshJoinResponseHandler() async throws {
        let expectedError = ClientError("auth failed")
        let expectedResponse = JoinCallResponse.dummy(call: .dummy(cid: "test-cid"))
        let mockAudioStore = MockRTCAudioStore()
        mockAudioStore.makeShared()
        addTeardownBlock { [self] in
            await mockWebRTCCoordinatorFactory.mockCoordinatorStack
                .coordinator.stateAdapter.cleanUp()
            try await mockAudioStore.dismantle()
        }

        mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .webRTCAuthenticator
            .stub(
                for: .authenticate,
                with: Result<
                    (SFUAdapter, JoinCallResponse),
                    Error
                >.failure(expectedError)
            )

        do {
            _ = try await subject.joinCall(
                create: true,
                callSettings: nil,
                options: nil,
                ring: false,
                notify: false,
                source: .inApp
            )
            XCTFail("Expected the first join attempt to fail.")
        } catch let error as ClientError {
            XCTAssertEqual(error.localizedDescription, expectedError.localizedDescription)
        }

        await fulfillment {
            self
                .mockWebRTCCoordinatorFactory
                .mockCoordinatorStack
                .coordinator
                .stateMachine
                .currentStage
                .id == .idle
        }

        mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .coordinator
            .stateMachine
            .currentStage
            .context
            .authenticator = mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .webRTCAuthenticator

        mockAudioStore.audioStore.dispatch(.setActive(true))
        mockAudioStore.audioStore.dispatch(
            .setCurrentRoute(
                .dummy(outputs: [.dummy(isReceiver: true)])
            )
        )

        mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .webRTCAuthenticator
            .stub(
                for: .authenticate,
                with: Result<(SFUAdapter, JoinCallResponse), Error>
                    .success((mockWebRTCCoordinatorFactory.mockCoordinatorStack.sfuStack.adapter, expectedResponse))
            )
        mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .webRTCAuthenticator
            .stub(
                for: .waitForAuthentication,
                with: Result<Void, Error>.success(())
            )
        mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .webRTCAuthenticator
            .stub(
                for: .waitForConnect,
                with: Result<Void, Error>.success(())
            )

        let joinTask = Task {
            try await self.subject.joinCall(
                create: true,
                callSettings: nil,
                options: nil,
                ring: false,
                notify: false,
                source: .inApp
            )
        }

        await wait(for: 0.5)
        mockWebRTCCoordinatorFactory.mockCoordinatorStack.joinResponse([])

        let result = try await joinTask.value
        XCTAssertEqual(result.call.cid, expectedResponse.call.cid)
    }

    func test_joinCall_handlerEmitsBeforeNextValueSubscribes_responseIsDelivered() async throws {
        let expectedResponse = JoinCallResponse.dummy(
            call: .dummy(cid: "relay-cid")
        )

        // Stub authenticate to succeed so the connecting stage
        // doesn't error out and kill the handler.
        mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .webRTCAuthenticator
            .stub(
                for: .authenticate,
                with: Result<(SFUAdapter, JoinCallResponse), Error>
                    .success((
                        mockWebRTCCoordinatorFactory
                            .mockCoordinatorStack
                            .sfuStack
                            .adapter,
                        expectedResponse
                    ))
            )

        // waitForAuthentication succeeds so connecting completes and
        // the handler propagates through the state machine stages.
        mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .webRTCAuthenticator
            .stub(
                for: .waitForAuthentication,
                with: Result<Void, Error>.success(())
            )

        let joinTask = Task {
            try await self.subject.joinCall(
                create: true,
                callSettings: nil,
                options: nil,
                ring: false,
                notify: false,
                source: .inApp
            )
        }

        // Wait for connect() to store the handler on the context
        // and the connecting stage to begin.
        await fulfillment {
            self.mockWebRTCCoordinatorFactory
                .mockCoordinatorStack
                .coordinator
                .stateMachine
                .currentStage
                .context
                .joinResponseHandler != nil
        }

        // Send directly on the handler, simulating the coordinator
        // completing before nextValue subscribes downstream.
        mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .coordinator
            .stateMachine
            .currentStage
            .context
            .joinResponseHandler?
            .send(expectedResponse)

        let result = try await joinTask.value
        XCTAssertEqual(result.call.cid, expectedResponse.call.cid)
    }

    func test_joinCall_handlerCompletesWithError_joinCallThrows() async throws {
        let expectedError = ClientError("coordinator failed")
        let (joinTask, handler) = try await startBlockedJoin()

        handler.send(completion: .failure(expectedError))

        do {
            _ = try await joinTask.value
            XCTFail("Expected joinCall to throw.")
        } catch {
            XCTAssertEqual(
                (error as? ClientError)?.localizedDescription,
                expectedError.localizedDescription
            )
        }
        await assertNilAsync(await mockWebRTCCoordinatorFactory.mockCoordinatorStack.coordinator.stateAdapter.sfuAdapter)
    }

    func test_leave_withoutCall_leavesTheCoordinator() async throws {
        let (joinTask, _) = try await startBlockedJoin()
        XCTAssertNil(subject.call)

        subject.leave(reason: nil)
        joinTask.cancel()

        let coordinator = mockWebRTCCoordinatorFactory.mockCoordinatorStack.coordinator
        await fulfillment { coordinator.stateMachine.currentStage.id == .idle }
        await assertNilAsync(await coordinator.stateAdapter.sfuAdapter)
    }

    func test_joinCall_cancelled_doesNotCleanUpTheCoordinator() async throws {
        let (joinTask, _) = try await startBlockedJoin()

        joinTask.cancel()
        _ = await joinTask.result

        // The leave that cancels a join still needs the SFU adapter.
        let sfuAdapter = await mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .coordinator
            .stateAdapter
            .sfuAdapter
        XCTAssertNotNil(sfuAdapter)
    }

    // MARK: - joinCall (replacing the active call)

    @MainActor
    func test_webRTCActiveCall_joinDifferentCall_leavesActiveCallBeforeJoinCompletes() async throws {
        extendJoinTimeouts()
        let audioStore = MockRTCAudioStore()
        audioStore.makeShared()
        addTeardownBlock { try await audioStore.dismantle() }
        let (previousCall, previousStack) = makeWebRTCCall()
        let (nextCall, nextStack) = makeWebRTCCall()
        try await join(previousCall, stack: previousStack)
        await assertAudioOwner(of: previousStack, in: audioStore)
        let previousCallEnded = expectCallEnded(
            previousCall,
            reason: CallNotification.activeCallReplacedReason
        )

        let nextJoin = await beginJoin(nextCall, stack: nextStack)

        await fulfillment(of: [previousCallEnded], timeout: defaultTimeout)
        await fulfilmentInMainActor { self.streamVideo.state.activeCall == nil }
        await fulfilmentInMainActor { audioStore.audioStore.state.activeSessionIdentifier.isEmpty }
        releaseJoinResponse(of: nextStack)
        _ = try await nextJoin.value

        await fulfilmentInMainActor { self.streamVideo.state.activeCall === nextCall }
        await assertAudioOwner(of: nextStack, in: audioStore)
    }

    @MainActor
    func test_hlsActiveCall_joinWebRTCCall_stopsPlaybackBeforeJoinCompletes() async throws {
        extendJoinTimeouts()
        let audioStore = MockRTCAudioStore()
        audioStore.makeShared()
        addTeardownBlock { try await audioStore.dismantle() }
        let madePlayers = MadePlayers()
        let hlsAdapter = HLSStateAdapter { _ in
            let player = HLSPlayerHarness()
            madePlayers.players.append(player)
            return player.player
        }
        let (hlsController, hlsStack) = makeHLSJoinSubject(
            response: .dummyHLSGrant(),
            audioStore: audioStore,
            hlsStateAdapter: hlsAdapter
        )
        let hlsCall = Call.dummy(callType: callType, callId: callId, callController: hlsController)
        let (nextCall, nextStack) = makeWebRTCCall()
        _ = try await hlsCall.join(create: false, enableHLSPlayback: true)
        await fulfilmentInMainActor { self.streamVideo.state.activeCall === hlsCall }
        _ = await hlsCall.hlsPlayer()
        await assertAudioOwner(of: hlsStack, in: audioStore, isPlayback: true)
        let hlsCallEnded = expectCallEnded(
            hlsCall,
            reason: CallNotification.activeCallReplacedReason
        )

        let nextJoin = await beginJoin(nextCall, stack: nextStack)

        await fulfillment(of: [hlsCallEnded], timeout: defaultTimeout)
        await fulfilmentInMainActor { self.streamVideo.state.activeCall == nil }
        await fulfilmentInMainActor { madePlayers.players.first?.pauseCount == 1 }
        await fulfilmentInMainActor { audioStore.audioStore.state.activeSessionIdentifier.isEmpty }
        releaseJoinResponse(of: nextStack)
        _ = try await nextJoin.value

        await fulfilmentInMainActor { self.streamVideo.state.activeCall === nextCall }
        await assertAudioOwner(of: nextStack, in: audioStore)
    }

    // MARK: - joinCall (same call after a leave)

    @MainActor
    func test_leftCall_joinAgain_sendsNewSessionID() async throws {
        extendJoinTimeouts()
        let (call, stack) = makeWebRTCCall()
        try await joinAndLeave(call, stack: stack)

        try await joinAgain(call, stack: stack)

        let sessionIDs = sentSessionIDs(stack)
        XCTAssertEqual(sessionIDs.count, 2)
        XCTAssertFalse(sessionIDs.contains(""))
        XCTAssertNotEqual(sessionIDs.first, sessionIDs.last)
    }

    @MainActor
    func test_leftCall_joinAgain_callStateHasOnlyNewParticipants() async throws {
        extendJoinTimeouts()
        let (call, stack) = makeWebRTCCall()
        try await join(call, stack: stack)
        stack.participantJoined(.dummy(id: sentSessionIDs(stack)[0]))
        await fulfilmentInMainActor { call.state.participantsMap.count == 1 }
        call.leave()
        await fulfilmentInMainActor {
            stack.coordinator.stateMachine.currentStage.id == .idle
                && self.streamVideo.state.activeCall == nil
        }
        let remote = CallParticipant.dummy()

        try await joinAgain(call, stack: stack, participants: [remote])

        await fulfilmentInMainActor {
            Array(call.state.participantsMap.keys) == [remote.sessionId]
        }
    }

    @MainActor
    func test_leftCall_joinAgain_leaveReachesTheCoordinator() async throws {
        extendJoinTimeouts()
        let (call, stack) = makeWebRTCCall()
        try await joinAndLeave(call, stack: stack)
        try await joinAgain(call, stack: stack)

        call.leave()

        await fulfilmentInMainActor {
            stack.coordinator.stateMachine.currentStage.id == .idle
                && self.streamVideo.state.activeCall == nil
        }
        await fulfillment {
            await stack.coordinator.stateAdapter.sessionID.isEmpty
        }
    }

    @MainActor
    func test_leftCall_joinAgain_callIsCachedAgain() async throws {
        extendJoinTimeouts()
        let (call, stack) = makeWebRTCCall()
        try await joinAndLeave(call, stack: stack)

        try await joinAgain(call, stack: stack)

        XCTAssertTrue(
            InjectedValues[\.callCache].call(
                for: call.cId,
                factory: { Call.dummy() }
            ) === call
        )
    }

    @MainActor
    func test_leftCall_joinAgain_callStateReceivesClosedCaptions() async throws {
        extendJoinTimeouts()
        let (call, stack) = makeWebRTCCall()
        try await joinAndLeave(call, stack: stack)
        try await joinAgain(call, stack: stack)

        await call.onEvent(
            .coordinatorEvent(
                .typeClosedCaptionEvent(
                    .init(
                        callCid: call.cId,
                        closedCaption: .init(
                            endTime: .init(),
                            id: .unique,
                            language: "en",
                            speakerId: .unique,
                            startTime: .init(),
                            text: .unique,
                            translated: false,
                            user: .dummy()
                        ),
                        createdAt: .init()
                    )
                )
            )
        )

        await fulfilmentInMainActor { call.state.closedCaptions.count == 1 }
    }

    @MainActor
    func test_leftCall_joinAgain_retriesAFailedAttempt() async throws {
        extendJoinTimeouts()
        let defaultAPI = MockDefaultAPIEndpoints()
        let (call, stack) = makeWebRTCCall(defaultAPI: defaultAPI)
        try await joinAndLeave(call, stack: stack)
        let attempts = defaultAPI.timesCalled(.joinCall)
        defaultAPI.stub(for: .joinCall, with: ClientError("join.failed"))

        do {
            _ = try await call.join()
            XCTFail("The join must fail.")
        } catch {
            XCTAssertFalse(error is TimeOutError)
        }

        XCTAssertEqual(defaultAPI.timesCalled(.joinCall) - attempts, 3)
    }

    @MainActor
    func test_callKitCall_joinAgain_joinsAsInApp() async throws {
        extendJoinTimeouts()
        let (call, stack) = makeWebRTCCall()
        call.state.joinSource = .callKit(.init {})
        try await joinAndLeave(call, stack: stack)

        try await joinAgain(call, stack: stack)

        XCTAssertEqual(
            stack.coordinator.stateMachine.currentStage.context.joinSource,
            .inApp
        )
        let audioSession = await stack.coordinator.stateAdapter.audioSession
        await fulfillment { audioSession.didPerformActivation }
    }

    @MainActor
    func test_leftCall_joinAgain_keepsDisconnectionTimeout() async throws {
        extendJoinTimeouts()
        let (call, stack) = makeWebRTCCall()
        call.setDisconnectionTimeout(12)
        try await joinAndLeave(call, stack: stack)

        try await joinAgain(call, stack: stack)

        XCTAssertEqual(
            stack.coordinator.stateMachine.currentStage.context.disconnectionTimeout,
            12
        )
    }

    // MARK: - collectUserFeedback

    func test_collectUserFeedback_duringCall_reportsSessionId() async throws {
        let (subject, defaultAPI, factory) = makeSubjectWithMockAPI()
        let expected = String.unique
        await factory.mockCoordinatorStack.coordinator.stateAdapter.set(sessionID: expected)
        defaultAPI.stub(for: .collectUserFeedback, with: CollectUserFeedbackResponse(duration: ""))

        _ = try await subject.collectUserFeedback(rating: 5)

        XCTAssertEqual(try collectedFeedbackRequest(from: defaultAPI).userSessionId, expected)
    }

    func test_collectUserFeedback_afterCallEnded_reportsSessionIdOfEndedSession() async throws {
        let (subject, defaultAPI, factory) = makeSubjectWithMockAPI()
        let call = await MockCall(.dummy())
        subject.call = call
        let expected = String.unique
        await factory.mockCoordinatorStack.coordinator.stateAdapter.set(sessionID: expected)
        /// The state adapter resets its session id while the call is torn down,
        /// but a post-call rating screen collects the feedback afterwards.
        subject.cleanUp()
        await fulfillment {
            await factory
                .mockCoordinatorStack
                .coordinator
                .stateAdapter
                .sessionID
                .isEmpty
        }
        defaultAPI.stub(for: .collectUserFeedback, with: CollectUserFeedbackResponse(duration: ""))

        _ = try await subject.collectUserFeedback(rating: 5)

        XCTAssertEqual(try collectedFeedbackRequest(from: defaultAPI).userSessionId, expected)
    }

    // MARK: - cleanUp

    func test_cleanUp_callIsNil() async throws {
        subject.call = .dummy()

        subject.cleanUp()

        XCTAssertNil(subject.call)
    }

    // MARK: - changeAudioState

    func test_changeAudioState_callSettingsUpdatedOnWebRTCCoordinatorAsExpected() async throws {
        try await assertWebRTCCoordinatorSettingsUpdated(
            expected: .init(audioOn: true)
        ) { try await subject.changeAudioState(isEnabled: true) }
    }

    // MARK: - changeSoundState

    func test_changeSoundState_callSettingsUpdatedOnWebRTCCoordinatorAsExpected() async throws {
        try await assertWebRTCCoordinatorSettingsUpdated(
            expected: .init(audioOutputOn: true)
        ) { try await subject.changeSoundState(isEnabled: true) }
    }

    // MARK: - changeCameraMode

    func test_changeCameraMode_callSettingsUpdatedOnWebRTCCoordinatorAsExpected() async throws {
        try await assertWebRTCCoordinatorSettingsUpdated(
            expected: .init(cameraPosition: .back)
        ) { try await subject.changeCameraMode(position: .back) }
    }

    // MARK: - changeSpeakerState

    func test_changeSpeakerState_callSettingsUpdatedOnWebRTCCoordinatorAsExpected() async throws {
        try await assertWebRTCCoordinatorSettingsUpdated(
            expected: .init(speakerOn: true)
        ) { try await subject.changeSpeakerState(isEnabled: true) }
    }

    // MARK: - changeTrackVisibility

    func test_changeTrackVisibility_shouldUpdateParticipantTrackVisibility() async throws {
        try await prepareAsConnected()

        await subject.changeTrackVisibility(
            for: .dummy(id: user.id),
            isVisible: true
        )

        await fulfillment {
            await self
                .mockWebRTCCoordinatorFactory
                .mockCoordinatorStack
                .coordinator
                .stateAdapter
                .participants[self.user.id]?
                .showTrack == true
        }
    }

    // MARK: - updateTrackSize

    func test_updateTrackSize_shouldUpdateParticipantTrackSize() async throws {
        try await prepareAsConnected()

        await subject.updateTrackSize(
            .init(width: 100, height: 200),
            for: .dummy(id: user.id)
        )

        await fulfillment {
            await self
                .mockWebRTCCoordinatorFactory
                .mockCoordinatorStack
                .coordinator
                .stateAdapter
                .participants[self.user.id]?
                .trackSize == .init(width: 100, height: 200)
        }
    }

    // MARK: - setVideoFilter

    func test_setVideoFilter_shouldSetVideoFilter() async throws {
        let expected = VideoFilter(id: .unique, name: .unique, filter: { _ in fatalError() })
        try await prepareAsConnected(videoFilter: nil)
        let mockPublisher = try await XCTAsyncUnwrap(
            await mockWebRTCCoordinatorFactory
                .mockCoordinatorStack
                .coordinator
                .stateAdapter
                .publisher as? MockRTCPeerConnectionCoordinator
        )

        subject.setVideoFilter(expected)
        await fulfillment { mockPublisher.recordedInputPayload(VideoFilter.self, for: .setVideoFilter)?.last?.id == expected.id }

        let actual = try XCTUnwrap(mockPublisher.recordedInputPayload(VideoFilter.self, for: .setVideoFilter)?.last)
        XCTAssertEqual(actual.id, expected.id)
        XCTAssertEqual(actual.name, expected.name)
    }

    // MARK: - startScreensharing

    func test_startScreensharing_typeIsInApp_includeAudioTrue_shouldBeginScreenSharing() async throws {
        try await prepareAsConnected()
        let ownCapabilities = [OwnCapability.createReaction]
        await mockWebRTCCoordinatorFactory.mockCoordinatorStack.coordinator.stateAdapter.enqueueOwnCapabilities {
            Set(ownCapabilities)
        }
        let mockPublisher = try await XCTAsyncUnwrap(
            await mockWebRTCCoordinatorFactory
                .mockCoordinatorStack
                .coordinator
                .stateAdapter
                .publisher as? MockRTCPeerConnectionCoordinator
        )

        try await subject.startScreensharing(type: .inApp, includeAudio: true)

        let actual = try XCTUnwrap(
            mockPublisher.recordedInputPayload(
                (ScreensharingType, [OwnCapability], Bool).self,
                for: .beginScreenSharing
            )?.first
        )
        XCTAssertEqual(actual.0, .inApp)
        XCTAssertEqual(actual.1, ownCapabilities)
        XCTAssertTrue(actual.2)
    }

    func test_startScreensharing_typeIsInApp_includeAudioFalse_shouldBeginScreenSharing() async throws {
        try await prepareAsConnected()
        let ownCapabilities = [OwnCapability.createReaction]
        await mockWebRTCCoordinatorFactory.mockCoordinatorStack.coordinator.stateAdapter.enqueueOwnCapabilities {
            Set(ownCapabilities)
        }
        let mockPublisher = try await XCTAsyncUnwrap(
            await mockWebRTCCoordinatorFactory
                .mockCoordinatorStack
                .coordinator
                .stateAdapter
                .publisher as? MockRTCPeerConnectionCoordinator
        )

        try await subject.startScreensharing(type: .inApp, includeAudio: false)

        let actual = try XCTUnwrap(
            mockPublisher.recordedInputPayload(
                (ScreensharingType, [OwnCapability], Bool).self,
                for: .beginScreenSharing
            )?.first
        )
        XCTAssertEqual(actual.0, .inApp)
        XCTAssertEqual(actual.1, ownCapabilities)
        XCTAssertFalse(actual.2)
    }

    func test_startScreensharing_typeIsBroadcast_includeAudioTrue_shouldBeginScreenSharing() async throws {
        try await prepareAsConnected()
        let ownCapabilities = [OwnCapability.createReaction]
        await mockWebRTCCoordinatorFactory.mockCoordinatorStack.coordinator.stateAdapter.enqueueOwnCapabilities {
            Set(ownCapabilities)
        }
        let mockPublisher = try await XCTAsyncUnwrap(
            await mockWebRTCCoordinatorFactory
                .mockCoordinatorStack
                .coordinator
                .stateAdapter
                .publisher as? MockRTCPeerConnectionCoordinator
        )

        try await subject.startScreensharing(type: .broadcast, includeAudio: true)

        let actual = try XCTUnwrap(
            mockPublisher.recordedInputPayload(
                (ScreensharingType, [OwnCapability], Bool).self,
                for: .beginScreenSharing
            )?.first
        )
        XCTAssertEqual(actual.0, .broadcast)
        XCTAssertEqual(actual.1, ownCapabilities)
        XCTAssertTrue(actual.2)
    }

    func test_startScreensharing_typeIsBroadcast_includeAudioFalse_shouldBeginScreenSharing() async throws {
        try await prepareAsConnected()
        let ownCapabilities = [OwnCapability.createReaction]
        await mockWebRTCCoordinatorFactory.mockCoordinatorStack.coordinator.stateAdapter.enqueueOwnCapabilities {
            Set(ownCapabilities)
        }
        let mockPublisher = try await XCTAsyncUnwrap(
            await mockWebRTCCoordinatorFactory
                .mockCoordinatorStack
                .coordinator
                .stateAdapter
                .publisher as? MockRTCPeerConnectionCoordinator
        )

        try await subject.startScreensharing(type: .broadcast, includeAudio: false)

        let actual = try XCTUnwrap(
            mockPublisher.recordedInputPayload(
                (ScreensharingType, [OwnCapability], Bool).self,
                for: .beginScreenSharing
            )?.first
        )
        XCTAssertEqual(actual.0, .broadcast)
        XCTAssertEqual(actual.1, ownCapabilities)
        XCTAssertFalse(actual.2)
    }

    // MARK: - stopScreensharing

    func test_stopScreensharing_shouldStopScreenSharing() async throws {
        try await prepareAsConnected()
        let mockPublisher = try await XCTAsyncUnwrap(
            await mockWebRTCCoordinatorFactory
                .mockCoordinatorStack
                .coordinator
                .stateAdapter
                .publisher as? MockRTCPeerConnectionCoordinator
        )

        try await subject.stopScreensharing()

        XCTAssertEqual(mockPublisher.timesCalled(.stopScreenSharing), 1)
    }

    // MARK: - changePinState

    func test_changePinState_isEnabledTrue_shouldUpdateParticipantPin() async throws {
        try await prepareAsConnected()

        try await subject.changePinState(isEnabled: true, sessionId: user.id)

        await fulfillment {
            await self
                .mockWebRTCCoordinatorFactory
                .mockCoordinatorStack
                .coordinator
                .stateAdapter
                .participants[self.user.id]?.pin?.isLocal == true
        }
    }

    func test_changePinState_isEnabledFalse_shouldUpdateParticipantPin() async throws {
        try await prepareAsConnected()
        try await mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .coordinator
            .changePinState(isEnabled: true, sessionId: user.id)

        try await mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .coordinator
            .changePinState(isEnabled: false, sessionId: user.id)

        await fulfillment {
            await self
                .mockWebRTCCoordinatorFactory
                .mockCoordinatorStack
                .coordinator
                .stateAdapter.participants[self.user.id]?.pin == nil
        }
    }

    // MARK: - startNoiseCancellation

    func test_startNoiseCancellation_shouldEnableNoiseCancellationForSession() async throws {
        try await prepareAsConnected()

        try await subject.startNoiseCancellation(user.id)

        XCTAssertEqual(
            mockWebRTCCoordinatorFactory.mockCoordinatorStack.sfuStack.service.startNoiseCancellationWasCalledWithRequest?
                .sessionID,
            user.id
        )
    }

    // MARK: - stopNoiseCancellation

    func test_stopNoiseCancellation_shouldDisableNoiseCancellationForSession() async throws {
        try await prepareAsConnected()

        try await subject.stopNoiseCancellation(user.id)

        XCTAssertEqual(
            mockWebRTCCoordinatorFactory.mockCoordinatorStack.sfuStack.service.stopNoiseCancellationWasCalledWithRequest?.sessionID,
            user.id
        )
    }

    // MARK: - focus

    func test_focus_shouldFocusOnSpecifiedPoint() async throws {
        try await prepareAsConnected()
        let mockPublisher = try await XCTAsyncUnwrap(
            await mockWebRTCCoordinatorFactory
                .mockCoordinatorStack
                .coordinator
                .stateAdapter
                .publisher as? MockRTCPeerConnectionCoordinator
        )

        try await subject.focus(at: .init(x: 10, y: 20))

        await fulfillment {
            mockPublisher.recordedInputPayload(CGPoint.self, for: .focus)?.first == .init(x: 10, y: 20)
        }
        XCTAssertEqual(
            mockPublisher.recordedInputPayload(CGPoint.self, for: .focus)?.first,
            .init(x: 10, y: 20)
        )
    }

    // MARK: - addCapturePhotoOutput

    func test_addCapturePhotoOutput_shouldAddPhotoOutputToCaptureSession() async throws {
        try await prepareAsConnected()
        let mockPublisher = try await XCTAsyncUnwrap(
            await mockWebRTCCoordinatorFactory
                .mockCoordinatorStack
                .coordinator
                .stateAdapter
                .publisher as? MockRTCPeerConnectionCoordinator
        )
        let expected = AVCapturePhotoOutput()

        try await subject.addCapturePhotoOutput(expected)

        XCTAssertTrue(
            mockPublisher.recordedInputPayload(AVCapturePhotoOutput.self, for: .addCapturePhotoOutput)?.first === expected
        )
    }

    // MARK: - removeCapturePhotoOutput

    func test_removeCapturePhotoOutput_shouldRemovePhotoOutputFromCaptureSession() async throws {
        try await prepareAsConnected()
        let mockPublisher = try await XCTAsyncUnwrap(
            await mockWebRTCCoordinatorFactory
                .mockCoordinatorStack
                .coordinator
                .stateAdapter
                .publisher as? MockRTCPeerConnectionCoordinator
        )
        let expected = AVCapturePhotoOutput()

        try await subject.removeCapturePhotoOutput(expected)

        XCTAssertTrue(
            mockPublisher.recordedInputPayload(AVCapturePhotoOutput.self, for: .removeCapturePhotoOutput)?.first === expected
        )
    }

    // MARK: - addVideoOutput

    func test_addVideoOutput_shouldAddVideoOutputToCaptureSession() async throws {
        try await prepareAsConnected()
        let mockPublisher = try await XCTAsyncUnwrap(
            await mockWebRTCCoordinatorFactory
                .mockCoordinatorStack
                .coordinator
                .stateAdapter
                .publisher as? MockRTCPeerConnectionCoordinator
        )
        let expected = AVCaptureVideoDataOutput()

        try await subject.addVideoOutput(expected)

        XCTAssertTrue(
            mockPublisher.recordedInputPayload(AVCaptureVideoDataOutput.self, for: .addVideoOutput)?.first === expected
        )
    }

    // MARK: - removeVideoOutput

    func test_removeVideoOutput_shouldRemoveVideoOutputFromCaptureSession() async throws {
        try await prepareAsConnected()
        let mockPublisher = try await XCTAsyncUnwrap(
            await mockWebRTCCoordinatorFactory
                .mockCoordinatorStack
                .coordinator
                .stateAdapter
                .publisher as? MockRTCPeerConnectionCoordinator
        )
        let expected = AVCaptureVideoDataOutput()

        try await subject.removeVideoOutput(expected)

        XCTAssertTrue(
            mockPublisher.recordedInputPayload(AVCaptureVideoDataOutput.self, for: .removeVideoOutput)?.first === expected
        )
    }

    // MARK: - zoom

    func test_zoom_shouldZoomCameraBySpecifiedFactor() async throws {
        try await prepareAsConnected()
        let mockPublisher = try await XCTAsyncUnwrap(
            await mockWebRTCCoordinatorFactory
                .mockCoordinatorStack
                .coordinator
                .stateAdapter
                .publisher as? MockRTCPeerConnectionCoordinator
        )

        try await subject.zoom(by: 32)

        XCTAssertEqual(
            mockPublisher.recordedInputPayload(CGFloat.self, for: .zoom)?.first,
            32
        )
    }

    // MARK: - setIncomingVideoQualitySettings

    func test_setIncomingVideoQualitySettings_shouldCallSetIncomingVideoQualitySettingsOnCoordinator() async throws {
        try await prepareAsConnected()
        let incomingVideoQualitySettings = IncomingVideoQualitySettings.manual(
            group: .custom(sessionIds: [.unique, .unique]),
            targetSize: .init(
                width: 11,
                height: 10
            )
        )

        await subject.setIncomingVideoQualitySettings(incomingVideoQualitySettings)

        await fulfillment {
            await self
                .mockWebRTCCoordinatorFactory
                .mockCoordinatorStack
                .coordinator
                .stateAdapter
                .incomingVideoQualitySettings == incomingVideoQualitySettings
        }
    }

    // MARK: - setDisconnectionTimeout

    func test_setDisconnectionTimeout_shouldCallSetDisconnectionTimeoutOnCoordinator() async throws {
        try await prepareAsConnected()

        subject.setDisconnectionTimeout(11)

        XCTAssertEqual(
            mockWebRTCCoordinatorFactory
                .mockCoordinatorStack
                .coordinator
                .stateMachine
                .currentStage
                .context
                .disconnectionTimeout,
            11
        )
    }

    // MARK: - setVideoCaptureSession

    func test_setVideoCaptureSession_updatesWebRTCCoordinator() async throws {
        try await prepareAsConnected()
        let captureSession = AVCaptureSession()

        subject.setVideoCaptureSession(captureSession)

        let videoCaptureSessionProvider = await mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .coordinator
            .stateAdapter
            .videoCaptureSessionProvider
        XCTAssertTrue(videoCaptureSessionProvider.captureSession === captureSession)
    }

    // MARK: - updatePublishOptions

    func test_updatePublishOptions_shouldCallUpdatePublishOptionsCoordinator() async throws {
        try await prepareAsConnected()

        await subject.updatePublishOptions(
            preferredVideoCodec: .vp9,
            maxBitrate: 1000
        )

        let publishOptions = await mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .coordinator
            .stateAdapter
            .publishOptions
        XCTAssertEqual(publishOptions.video.count, 1)
        XCTAssertEqual(publishOptions.video.first?.codec, .vp9)
        XCTAssertEqual(publishOptions.video.first?.bitrate, 1000)
    }

    // MARK: - blockedEventReceived

    func test_blockedEventReceived_forCurrentUserInTheCurrentCall_transitionsToBlocked() async throws {
        let call = streamVideo.call(callType: .default, callId: .unique)
        subject.call = call
        await wait(for: 1)
        mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .coordinator
            .stateMachine
            .transition(MockTestOnlyStage())

        await assertTransitionToStage(.blocked) {
            await call.onEvent(
                .coordinatorEvent(
                    .typeBlockedUserEvent(
                        .init(
                            callCid: call.cId,
                            createdAt: .distantPast,
                            user: .dummy(
                                id: self.user.id
                            )
                        )
                    )
                )
            )
        } handler: { _ in }
    }

    func test_blockedEventReceived_forCurrentUser_resetsPublishedAudioBitrateProfile(
    ) async throws {
        let call = streamVideo.call(callType: .default, callId: .unique)
        subject.call = call
        await wait(for: 1)
        await MainActor.run {
            call.microphone.audioBitrateProfile = .musicHighQuality
        }
        mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .coordinator
            .stateMachine
            .transition(MockTestOnlyStage())

        await assertTransitionToStage(.blocked) {
            await call.onEvent(
                .coordinatorEvent(
                    .typeBlockedUserEvent(
                        .init(
                            callCid: call.cId,
                            createdAt: .distantPast,
                            user: .dummy(
                                id: self.user.id
                            )
                        )
                    )
                )
            )
        } handler: { _ in }

        await fulfillment {
            await MainActor.run {
                call.microphone.audioBitrateProfile == .voiceStandard
            }
        }
    }

    // MARK: - subscribeToParticipantsCountUpdatesEvent

    @MainActor
    func test_subscribeToParticipantsCountUpdatesEvent_whenCallIsNil_shouldNotSubscribe() async throws {
        let call = Call.dummy(callController: subject)
        subject.call = nil
        await wait(for: 0.5)

        await call.onEvent(
            .coordinatorEvent(
                .typeCallSessionParticipantCountsUpdatedEvent(
                    .init(
                        anonymousParticipantCount: 10,
                        callCid: call.cId,
                        createdAt: .init(),
                        participantsCountByRole: [:],
                        sessionId: call.state.sessionId
                    )
                )
            )
        )

        await wait(for: 0.5)
        XCTAssertEqual(call.state.participantCount, 0)
        XCTAssertEqual(call.state.anonymousParticipantCount, 0)
    }

    @MainActor
    func test_subscribeToParticipantsCountUpdatesEvent_whenCallIsNotNil_shouldSubscribeAndUpdateParticipantCounts() async throws {
        let call = Call.dummy(callController: subject)
        await wait(for: 0.5)

        await call.onEvent(
            .coordinatorEvent(
                .typeCallSessionParticipantCountsUpdatedEvent(
                    .init(
                        anonymousParticipantCount: 5,
                        callCid: call.cId,
                        createdAt: .init(),
                        participantsCountByRole: [
                            "anonymous": 6,
                            "user": 5
                        ],
                        sessionId: call.state.sessionId
                    )
                )
            )
        )

        await wait(for: 0.5)
        XCTAssertEqual(call.state.participantCount, 5)
        XCTAssertEqual(call.state.anonymousParticipantCount, 5)
    }

    @MainActor
    func test_subscribeToParticipantsCountUpdatesEvent_whenAnonymousCountIsZero_shouldUseRoleBasedCount() async throws {
        let call = Call.dummy(callController: subject)
        await wait(for: 0.5)

        await call.onEvent(
            .coordinatorEvent(
                .typeCallSessionParticipantCountsUpdatedEvent(
                    .init(
                        anonymousParticipantCount: 0,
                        callCid: call.cId,
                        createdAt: .init(),
                        participantsCountByRole: [
                            "anonymous": 6,
                            "user": 5
                        ],
                        sessionId: call.state.sessionId
                    )
                )
            )
        )

        await wait(for: 0.5)
        XCTAssertEqual(call.state.participantCount, 5)
        XCTAssertEqual(call.state.anonymousParticipantCount, 6)
    }

    @MainActor
    func test_subscribeToParticipantsCountUpdatesEvent_whenNoAnonymousParticipants_shouldSetZeroAnonymousCount() async throws {
        let call = Call.dummy(callController: subject)
        await wait(for: 0.5)

        await call.onEvent(
            .coordinatorEvent(
                .typeCallSessionParticipantCountsUpdatedEvent(
                    .init(
                        anonymousParticipantCount: 0,
                        callCid: call.cId,
                        createdAt: .init(),
                        participantsCountByRole: [
                            "user": 5
                        ],
                        sessionId: call.state.sessionId
                    )
                )
            )
        )

        await wait(for: 0.5)
        XCTAssertEqual(call.state.participantCount, 5)
        XCTAssertEqual(call.state.anonymousParticipantCount, 0)
    }

    // MARK: - call settings mirror

    @MainActor
    func test_callSettingsUpdates_inARow_endWithTheLastValueOnTheCallState() async throws {
        mockPermissions.stubMicrophonePermission(.granted)
        mockPermissions.stubCameraPermission(.granted)
        let call = Call.dummy(callController: subject)
        subject.call = call
        await wait(for: 0.5)
        let stateAdapter = mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .coordinator
            .stateAdapter
        await stateAdapter.enqueueOwnCapabilities { [.sendAudio, .sendVideo] }
        let toggles = 40
        let lastIndex = toggles - 1
        let expectedSpeakerOn = lastIndex % 2 == 1
        let terminalAudioOutputOn = false

        for index in 0..<lastIndex {
            let speakerOn = index % 2 == 1
            await stateAdapter.enqueueCallSettings {
                $0.withUpdatedSpeakerState(speakerOn)
            }
        }
        await stateAdapter.enqueueCallSettings {
            $0
                .withUpdatedSpeakerState(expectedSpeakerOn)
                .withUpdatedAudioOutputState(terminalAudioOutputOn)
        }

        await fulfillment(timeout: 60) {
            let adapterSettings = await stateAdapter.callSettings
            return adapterSettings.speakerOn == expectedSpeakerOn
                && adapterSettings.audioOutputOn == terminalAudioOutputOn
        }
        await fulfillment {
            let adapterSettings = await stateAdapter.callSettings
            return await MainActor.run { call.state.callSettings == adapterSettings }
        }
    }

    // MARK: - setMaxConsecutiveNegotiationFailures

    func test_setMaxConsecutiveNegotiationFailures_updatesWebRTCCoordinator() {
        subject.setMaxConsecutiveNegotiationFailures(5)

        XCTAssertEqual(
            mockWebRTCCoordinatorFactory
                .mockCoordinatorStack
                .coordinator
                .maxConsecutiveNegotiationFailures,
            5
        )
    }

    // MARK: - enableClientCapabilities

    func test_enableClientCapabilities_correctlyUpdatesStateAdapter() async throws {
        await subject.enableClientCapabilities([.subscriberVideoPause])

        await assertEqualAsync(
            await mockWebRTCCoordinatorFactory.mockCoordinatorStack.coordinator.stateAdapter.clientCapabilities,
            [.subscriberVideoPause]
        )
    }

    // MARK: - disableClientCapabilities

    func test_disableClientCapabilities_correctlyUpdatesStateAdapter() async throws {
        await subject.disableClientCapabilities([.subscriberVideoPause])

        await assertEqualAsync(
            await mockWebRTCCoordinatorFactory.mockCoordinatorStack.coordinator.stateAdapter.clientCapabilities,
            []
        )
    }

    // MARK: - makeHLSStatsAdapter

    @MainActor
    func test_makeHLSStatsAdapter_withHLSStatsAndSession_returnsAnAdapter() {
        let call = makeHLSStatsCall(statsToken: "token-1", sessionId: "session-1")

        let adapter = subject.makeHLSStatsAdapter(player: AVPlayer(), call: call)

        XCTAssertNotNil(adapter)
    }

    @MainActor
    func test_makeHLSStatsAdapter_withoutHLSStats_returnsNil() {
        let call = makeHLSStatsCall(statsToken: nil, sessionId: "session-1")

        let adapter = subject.makeHLSStatsAdapter(player: AVPlayer(), call: call)

        XCTAssertNil(adapter)
    }

    @MainActor
    func test_makeHLSStatsAdapter_withBlankCallSessionId_returnsNil() {
        let call = makeHLSStatsCall(statsToken: "token-1", sessionId: "")

        let adapter = subject.makeHLSStatsAdapter(player: AVPlayer(), call: call)

        XCTAssertNil(adapter)
    }

    // MARK: - Private helpers

    /// Starts a join that stays in `connecting` with an SFU adapter in place.
    private func startBlockedJoin() async throws -> (
        Task<JoinCallResponse, Error>,
        PassthroughSubject<JoinCallResponse, Error>
    ) {
        let stack = mockWebRTCCoordinatorFactory.mockCoordinatorStack
        // Block the mock authenticator so the ConnectingStage's
        // background Task cannot race and complete the handler
        // before the test acts.
        stack.webRTCAuthenticator.onAuthenticate = { @Sendable in
            try await Task.sleep(nanoseconds: UInt64(300 * 1_000_000_000))
        }

        var capturedHandler: PassthroughSubject<JoinCallResponse, Error>?
        let handlerSet = expectation(
            description: "joinResponseHandler was set"
        )
        let cancellable = stack
            .coordinator
            .stateMachine
            .publisher
            .compactMap { $0.context.joinResponseHandler }
            .first()
            .sink { handler in
                capturedHandler = handler
                handlerSet.fulfill()
            }

        let joinTask = Task {
            try await self.subject.joinCall(
                create: true,
                callSettings: nil,
                options: nil,
                ring: false,
                notify: false,
                source: .inApp
            )
        }

        await fulfillment(of: [handlerSet], timeout: defaultTimeout)
        cancellable.cancel()
        await stack.coordinator.stateAdapter.set(sfuAdapter: stack.sfuStack.adapter)

        return (joinTask, try XCTUnwrap(capturedHandler))
    }

    /// Joins through the controller, up to the join request, and returns
    /// the request that reached the API.
    private func fullJoinRequest(enableHLSPlayback: Bool) async throws -> JoinCallRequest {
        let defaultAPI = MockDefaultAPIEndpoints()
        let webRTCCoordinatorFactory = MockWebRTCCoordinatorFactory(
            videoConfig: Self.videoConfig
        )
        let subject = CallController(
            defaultAPI: defaultAPI,
            user: user,
            callId: callId,
            callType: callType,
            apiKey: apiKey,
            videoConfig: Self.videoConfig,
            initialCallSettings: initialCallSettings,
            cachedLocation: cachedLocation,
            webRTCCoordinatorFactory: webRTCCoordinatorFactory
        )
        defaultAPI.stub(for: .joinCall, with: JoinCallResponse.dummy())
        let stack = webRTCCoordinatorFactory.mockCoordinatorStack
        stack.coordinator.stateMachine.currentStage.context.authenticator =
            CallAuthenticationBackedWebRTCAuthenticator(sfuAdapter: stack.sfuStack.adapter)

        let joinTask = Task {
            try await subject.joinCall(
                create: true,
                callSettings: nil,
                options: nil,
                ring: false,
                notify: false,
                source: .inApp,
                enableHLSPlayback: enableHLSPlayback
            )
        }
        await fulfillment { defaultAPI.timesCalled(.joinCall) == 1 }
        await fulfillment { stack.coordinator.stateMachine.currentStage.id == .joining }
        stack.sfuStack.setConnectionState(to: .connected(healthCheckInfo: .init()))
        stack.joinResponse([])
        _ = try await joinTask.value

        return try XCTUnwrap(
            defaultAPI.recordedInputPayload(
                (String, String, JoinCallRequest).self,
                for: .joinCall
            )?.first?.2
        )
    }

    /// Sends a join request through the coordinator's authentication closure
    /// and returns the request that reached the API.
    private func joinRequest(
        declaresPlaybackCapabilities: Bool,
        ringId: String? = nil
    ) async throws -> JoinCallRequest {
        let defaultAPI = MockDefaultAPIEndpoints()
        defaultAPI.stub(for: .joinCall, with: JoinCallResponse.dummy())
        let webRTCCoordinatorFactory = MockWebRTCCoordinatorFactory(
            videoConfig: Self.videoConfig
        )
        let subject = CallController(
            defaultAPI: defaultAPI,
            user: user,
            callId: callId,
            callType: callType,
            apiKey: apiKey,
            videoConfig: Self.videoConfig,
            initialCallSettings: initialCallSettings,
            cachedLocation: cachedLocation,
            webRTCCoordinatorFactory: webRTCCoordinatorFactory
        )
        let call = Call.dummy(callType: callType, callId: callId, callController: subject)
        await MainActor.run { call.ringContext.didReceiveRing(ringId: ringId) }
        _ = await subject.sessionID()

        _ = try await webRTCCoordinatorFactory
            .mockCoordinatorStack
            .coordinator
            .callAuthentication(
                false,
                false,
                nil,
                nil,
                false,
                nil,
                declaresPlaybackCapabilities
            )

        let request = try XCTUnwrap(
            defaultAPI.recordedInputPayload(
                (String, String, JoinCallRequest).self,
                for: .joinCall
            )?.first?.2
        )
        // The controller holds the call weakly.
        withExtendedLifetime(call) {}
        return request
    }

    @MainActor
    private func makeHLSStatsCall(
        statsToken: String?,
        sessionId: String
    ) -> MockCall {
        let call = MockCall(.dummy(callController: subject))
        call.state.update(
            from: JoinCallResponse.dummy(
                playback: statsToken.map { .dummy(statsToken: $0) }
            )
        )
        call.state.session = CallSessionResponse(
            acceptedBy: [:],
            anonymousParticipantCount: 0,
            id: sessionId,
            missedBy: [:],
            participants: [],
            participantsCountByRole: [:],
            rejectedBy: [:]
        )
        return call
    }

    /// Puts the coordinator in a stage that the controller observes.
    @MainActor
    private func enterStage(_ id: WebRTCCoordinator.StateMachine.Stage.ID) async {
        leaveIdleStage()
        subject.observeWebRTCStateUpdated()
        if id == .hlsPlayback { markCallAsPlayingHLS() }
        mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .coordinator
            .stateMachine
            .transition(MockTestOnlyStage(id: id, context: .init()))
    }

    /// Observing replays the current stage. The idle stage resets the
    /// playback type in a task that nothing awaits, and it can run after the
    /// test sets the type. Leaving idle first keeps the replay harmless.
    private func leaveIdleStage() {
        mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .coordinator
            .stateMachine
            .transition(MockTestOnlyStage(id: .connecting, context: .init()))
    }

    /// An HLS join sets the playback type before the stage starts.
    @MainActor
    private func markCallAsPlayingHLS() {
        subject.call?.state.playbackType = .hls(
            URL(string: "https://example.com/live.m3u8")!
        )
    }

    /// Sets the capabilities where the call state takes them from, and waits
    /// until the call state has them. The controller applies the capabilities
    /// of the state adapter to the call state, so a value that the test sets on
    /// the call state directly can be replaced by an older one.
    @MainActor
    private func setOwnCapabilities(
        _ capabilities: Set<OwnCapability>,
        of call: MockCall
    ) async {
        await mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .coordinator
            .stateAdapter
            .enqueueOwnCapabilities { capabilities }
        await fulfilmentInMainActor { Set(call.state.ownCapabilities) == capabilities }
    }

    /// Enters a real HLS stage, which carries the join response.
    @MainActor
    private func enterHLSPlayback(joining response: JoinCallResponse) async {
        leaveIdleStage()
        subject.observeWebRTCStateUpdated()
        markCallAsPlayingHLS()
        let stateMachine = mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .coordinator
            .stateMachine
        var context = WebRTCCoordinator.StateMachine.Stage.Context()
        context.initialJoinCallResponse = response
        stateMachine.transition(.hlsPlayback(context))
    }

    private func callEndedEvent(for cid: String) -> WrappedEvent {
        .coordinatorEvent(
            .typeCallEndedEvent(
                .init(
                    call: .dummy(cid: cid, endedAt: Date()),
                    callCid: cid,
                    createdAt: .init()
                )
            )
        )
    }

    /// Waits until the main queue ran the work queued before this call.
    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    /// A call on the lazy `subject` that plays HLS, with mock players.
    @MainActor
    private func makeHLSPlayerCall() throws -> Call {
        let call = Call.dummy(callController: subject)
        call.state.playbackType = .hls(try XCTUnwrap(URL(string: "https://example.com/live.m3u8")))
        return call
    }

    /// Builds a controller whose join API returns `response`. Its coordinator
    /// uses the real authenticator, so the response decides the playback route.
    ///
    /// An HLS join configures the shared audio store, so the test gets its own
    /// unless it passes one that is already shared.
    private func makeHLSJoinSubject(
        response: JoinCallResponse,
        audioStore: MockRTCAudioStore? = nil,
        hlsStateAdapter: HLSStateAdapter? = nil
    ) -> (CallController, MockWebRTCCoordinatorStack) {
        if audioStore == nil {
            let store = MockRTCAudioStore()
            store.makeShared()
            addTeardownBlock { try await store.dismantle() }
        }
        let defaultAPI = MockDefaultAPIEndpoints()
        defaultAPI.stub(for: .joinCall, with: response)
        let webRTCCoordinatorFactory = MockWebRTCCoordinatorFactory(
            videoConfig: Self.videoConfig
        )
        let subject = CallController(
            defaultAPI: defaultAPI,
            user: user,
            callId: callId,
            callType: callType,
            apiKey: apiKey,
            videoConfig: Self.videoConfig,
            initialCallSettings: initialCallSettings,
            cachedLocation: cachedLocation,
            webRTCCoordinatorFactory: webRTCCoordinatorFactory,
            hlsStateAdapter: hlsStateAdapter ?? .init()
        )
        let stack = webRTCCoordinatorFactory.mockCoordinatorStack
        stack.coordinator.stateMachine.currentStage.context.authenticator = WebRTCAuthenticator()
        // Runs before the store is dismantled: teardown blocks run in reverse.
        addTeardownBlock { await stack.coordinator.stateAdapter.cleanUp() }
        return (subject, stack)
    }

    /// The test holds the SFU response longer than the test timeouts allow.
    private func extendJoinTimeouts() {
        let webRTCTimeout = WebRTCConfiguration.timeout
        let callTimeout = CallConfiguration.timeout
        WebRTCConfiguration.timeout.join = 30
        CallConfiguration.timeout.join = 30
        addTeardownBlock {
            WebRTCConfiguration.timeout = webRTCTimeout
            CallConfiguration.timeout = callTimeout
        }
    }

    /// A call on its own mock WebRTC stack. The join API answers with a
    /// response for the call, and the SFU answers when the test says so.
    @MainActor
    private func makeWebRTCCall(
        defaultAPI: MockDefaultAPIEndpoints = .init()
    ) -> (call: Call, stack: MockWebRTCCoordinatorStack) {
        let callId = String.unique
        let webRTCCoordinatorFactory = MockWebRTCCoordinatorFactory(
            videoConfig: Self.videoConfig
        )
        let controller = CallController(
            defaultAPI: defaultAPI,
            user: user,
            callId: callId,
            callType: callType,
            apiKey: apiKey,
            videoConfig: Self.videoConfig,
            initialCallSettings: initialCallSettings,
            cachedLocation: cachedLocation,
            webRTCCoordinatorFactory: webRTCCoordinatorFactory
        )
        let call = Call(
            callType: callType,
            callId: callId,
            coordinatorClient: defaultAPI,
            callController: controller
        )
        defaultAPI.stub(
            for: .joinCall,
            with: JoinCallResponse.dummy(
                call: .dummy(cid: call.cId, id: callId, type: callType),
                credentials: .dummy(server: .dummy(edgeName: "test-sfu")),
                ownCapabilities: [.sendAudio, .sendVideo]
            )
        )
        let stack = webRTCCoordinatorFactory.mockCoordinatorStack
        stack.coordinator.stateMachine.currentStage.context.authenticator =
            CallAuthenticationBackedWebRTCAuthenticator(sfuAdapter: stack.sfuStack.adapter)
        // Runs before the store is dismantled: teardown blocks run in reverse.
        addTeardownBlock { await stack.coordinator.stateAdapter.cleanUp() }
        return (call, stack)
    }

    /// Starts a join and waits until the stack waits for the SFU response.
    @MainActor
    private func beginJoin(
        _ call: Call,
        stack: MockWebRTCCoordinatorStack,
        connectCount: Int = 1
    ) async -> Task<JoinCallResponse, Error> {
        let sends = stack.sfuStack.webSocket.timesCalled(.send)
        let joinTask = Task {
            try await call.join(
                create: false,
                callSettings: .init(audioOn: false, videoOn: false)
            )
        }
        let connects = connectCount
        await fulfilmentInMainActor { stack.sfuStack.webSocket.timesCalled(.connect) == connects }
        stack.sfuStack.setConnectionState(to: .authenticating)
        await fulfilmentInMainActor {
            stack.coordinator.stateMachine.currentStage.id == .joining
                && stack.coordinator.stateMachine.currentStage.context.sfuEventObserver != nil
        }
        await fulfilmentInMainActor { stack.sfuStack.webSocket.timesCalled(.send) > sends }
        return joinTask
    }

    private func releaseJoinResponse(of stack: MockWebRTCCoordinatorStack) {
        stack.sfuStack.setConnectionState(to: .connected(healthCheckInfo: .init()))
        stack.joinResponse([])
    }

    @MainActor
    private func join(
        _ call: Call,
        stack: MockWebRTCCoordinatorStack
    ) async throws {
        let joinTask = await beginJoin(call, stack: stack)
        releaseJoinResponse(of: stack)
        _ = try await joinTask.value
        await fulfilmentInMainActor { self.streamVideo.state.activeCall === call }
    }

    /// Joins, leaves and waits until both state machines are done leaving.
    @MainActor
    private func joinAndLeave(
        _ call: Call,
        stack: MockWebRTCCoordinatorStack
    ) async throws {
        try await join(call, stack: stack)
        call.leave()
        await fulfilmentInMainActor {
            stack.coordinator.stateMachine.currentStage.id == .idle
                && self.streamVideo.state.activeCall == nil
        }
    }

    /// Joins the same `Call` again, after ``joinAndLeave(_:stack:)``.
    @MainActor
    private func joinAgain(
        _ call: Call,
        stack: MockWebRTCCoordinatorStack,
        participants: [CallParticipant] = []
    ) async throws {
        // The clean-up replaces the stage context and its authenticator.
        stack.coordinator.stateMachine.currentStage.context.authenticator =
            CallAuthenticationBackedWebRTCAuthenticator(sfuAdapter: stack.sfuStack.adapter)
        stack.sfuStack.setConnectionState(to: .disconnected(source: .userInitiated))
        let joinTask = await beginJoin(call, stack: stack, connectCount: 2)
        stack.sfuStack.setConnectionState(to: .connected(healthCheckInfo: .init()))
        stack.joinResponse(participants)
        _ = try await joinTask.value
        await fulfilmentInMainActor { self.streamVideo.state.activeCall === call }
    }

    private func sentSessionIDs(
        _ stack: MockWebRTCCoordinatorStack
    ) -> [String] {
        stack
            .sfuStack
            .webSocket
            .recordedInputPayload(Stream_Video_Sfu_Event_SfuRequest.self, for: .send)?
            .compactMap {
                guard case let .joinRequest(request) = $0.requestPayload else {
                    return nil
                }
                return request.sessionID
            } ?? []
    }

    /// Expects the end of `call` with the given leave reason.
    private func expectCallEnded(
        _ call: Call,
        reason: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCTNSNotificationExpectation {
        let callEnded = XCTNSNotificationExpectation(
            name: NSNotification.Name(CallNotification.callEnded)
        )
        callEnded.handler = { notification in
            guard (notification.object as? Call) === call else { return false }
            XCTAssertEqual(
                notification.userInfo?[CallNotification.leaveReasonUserInfoKey] as? String,
                reason,
                file: file,
                line: line
            )
            return true
        }
        return callEnded
    }

    private func assertAudioOwner(
        of stack: MockWebRTCCoordinatorStack,
        in audioStore: MockRTCAudioStore,
        isPlayback: Bool = false
    ) async {
        let stateAdapter = stack.coordinator.stateAdapter
        let identifier = await isPlayback
            ? stateAdapter.hlsAudioSession.identifier
            : stateAdapter.audioSession.identifier
        await fulfillment {
            audioStore.audioStore.state.activeSessionIdentifier == identifier
        }
    }

    private func makeSubjectWithMockAPI() -> (
        CallController,
        MockDefaultAPIEndpoints,
        MockWebRTCCoordinatorFactory
    ) {
        let defaultAPI = MockDefaultAPIEndpoints()
        let webRTCCoordinatorFactory = MockWebRTCCoordinatorFactory(
            videoConfig: Self.videoConfig
        )
        let subject = CallController(
            defaultAPI: defaultAPI,
            user: user,
            callId: callId,
            callType: callType,
            apiKey: apiKey,
            videoConfig: Self.videoConfig,
            initialCallSettings: initialCallSettings,
            cachedLocation: cachedLocation,
            webRTCCoordinatorFactory: webRTCCoordinatorFactory
        )
        return (subject, defaultAPI, webRTCCoordinatorFactory)
    }

    private func collectedFeedbackRequest(
        from defaultAPI: MockDefaultAPIEndpoints,
        file: StaticString = #file,
        line: UInt = #line
    ) throws -> CollectUserFeedbackRequest {
        try XCTUnwrap(
            defaultAPI.recordedInputPayload(
                (String, String, CollectUserFeedbackRequest).self,
                for: .collectUserFeedback
            )?.first?.2,
            file: file,
            line: line
        )
    }

    private func assertRingJoinSource(
        _ expected: ClientEventJoinSource?,
        isRinging: Bool = true,
        configure: @MainActor (Call) -> Void = { _ in },
        file: StaticString = #file,
        line: UInt = #line
    ) async throws {
        let call = Call.dummy(
            callType: callType,
            callId: callId,
            callController: subject
        )
        await MainActor.run {
            call.state.createdBy = user
            call.state.session = .dummy(id: "session-id")
            configure(call)
            if isRinging {
                call.streamVideo.state.ringingCall = call
            }
        }

        try await assertTransitionToStage(
            .connecting,
            operation: {
                Task {
                    try? await self.subject.joinCall(
                        callSettings: nil,
                        source: .inApp
                    )
                }
            }
        ) { stage in
            XCTAssertEqual(
                stage.context.ringJoinSource,
                expected,
                file: file,
                line: line
            )
        }
    }

    private func assertTransitionToStage(
        _ id: WebRTCCoordinator.StateMachine.Stage.ID,
        operation: @escaping @Sendable () async throws -> Void,
        handler: @escaping @Sendable (WebRTCCoordinator.StateMachine.Stage) async throws -> Void,
        file: StaticString = #file,
        line: UInt = #line
    ) async rethrows {
        let transitionExpectation = expectation(description: "WebRTCCoordinator is expected to transition to stage id:\(id).")

        // Subscribe before the operation starts, so a fast transition cannot
        // pass the stage before anyone observes it.
        let stages = CurrentValueSubject<WebRTCCoordinator.StateMachine.Stage?, Never>(nil)
        let cancellable = mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .coordinator
            .stateMachine
            .publisher
            .filter { $0.id == id }
            .sink { stages.send($0) }
        defer { cancellable.cancel() }

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                let target = try await stages
                    .compactMap { $0 }
                    .nextValue(timeout: defaultTimeout)

                await self.assertNoThrowAsync(
                    try await handler(target),
                    file: file,
                    line: line
                )
                transitionExpectation.fulfill()
            }
            group.addTask {
                try await operation()
            }
            group.addTask {
                await self.fulfillment(of: [transitionExpectation], timeout: defaultTimeout)
            }

            try await group.waitForAll()
        }
    }

    private func assertNoThrowAsync(
        _ expression: @autoclosure () async throws -> Void,
        file: StaticString = #file,
        line: UInt = #line
    ) async {
        do {
            try await expression()
        } catch {
            let thrower = { throw error }
            XCTAssertNoThrow(try thrower(), file: file, line: line)
        }
    }

    private func prepareCallForSFUEvents() async -> MockCall {
        let call = await MockCall(.dummy())
        _ = subject
        subject.call = call
        await MainActor.run {
            call.state.settings = .dummy(backstage: .dummy(enabled: true))
        }
        await mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .coordinator
            .stateAdapter
            .set(
                sfuAdapter: mockWebRTCCoordinatorFactory
                    .mockCoordinatorStack
                    .sfuStack
                    .adapter
            )
        await mockWebRTCCoordinatorFactory
            .mockCoordinatorStack
            .coordinator
            .stateAdapter
            .enqueueOwnCapabilities { [.sendAudio] }
        await fulfilmentInMainActor { call.state.ownCapabilities == [.sendAudio] }
        return call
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

    private func assertWebRTCCoordinatorSettingsUpdated(
        expected: @Sendable @escaping @autoclosure () -> CallSettings,
        _ operation: () async throws -> Void,
        file: StaticString = #file,
        line: UInt = #line
    ) async throws {
        await mockWebRTCCoordinatorFactory.mockCoordinatorStack.coordinator.stateAdapter
            .enqueueOwnCapabilities { [.sendAudio, .sendVideo] }
        try await operation()
        await fulfillment(file: file, line: line) {
            let callSettings = await self.mockWebRTCCoordinatorFactory.mockCoordinatorStack.coordinator.stateAdapter.callSettings
            return callSettings == expected()
        }
    }

    private func assertNilAsync<T>(
        _ expression: @autoclosure () async throws -> T?,
        file: StaticString = #file,
        line: UInt = #line
    ) async rethrows {
        let value = try await expression()
        XCTAssertNil(value, file: file, line: line)
    }

    private func prepareAsConnected(
        videoFilter: VideoFilter? = VideoFilter(
            id: .unique,
            name: .unique,
            filter: { _ in fatalError() }
        )
    ) async throws {
        mockWebRTCCoordinatorFactory.mockCoordinatorStack.sfuStack.setConnectionState(to: .connected(healthCheckInfo: .init()))
        let ownCapabilities = Set([OwnCapability.blockUsers, .changeMaxDuration, .sendAudio, .sendVideo])
        let callSettings = CallSettings(cameraPosition: .back)
        await mockWebRTCCoordinatorFactory.mockCoordinatorStack.coordinator.stateAdapter
            .set(sfuAdapter: mockWebRTCCoordinatorFactory.mockCoordinatorStack.sfuStack.adapter)
        if let videoFilter {
            await mockWebRTCCoordinatorFactory.mockCoordinatorStack.coordinator.stateAdapter.set(videoFilter: videoFilter)
        }
        await mockWebRTCCoordinatorFactory.mockCoordinatorStack.coordinator.stateAdapter.enqueueOwnCapabilities {
            ownCapabilities
        }
        await mockWebRTCCoordinatorFactory.mockCoordinatorStack.coordinator.stateAdapter.enqueueCallSettings { _ in callSettings }
        await mockWebRTCCoordinatorFactory.mockCoordinatorStack.coordinator.stateAdapter.set(sessionID: .unique)
        await mockWebRTCCoordinatorFactory.mockCoordinatorStack.coordinator.stateAdapter.set(token: .unique)
        await mockWebRTCCoordinatorFactory.mockCoordinatorStack.coordinator.stateAdapter.set(participantsCount: 12)
        await mockWebRTCCoordinatorFactory.mockCoordinatorStack.coordinator.stateAdapter.set(anonymousCount: 22)
        await mockWebRTCCoordinatorFactory.mockCoordinatorStack.coordinator.stateAdapter
            .set(participantPins: [PinInfo(isLocal: true, pinnedAt: .init())])
        await mockWebRTCCoordinatorFactory.mockCoordinatorStack.coordinator.stateAdapter
            .enqueue { _ in [self.user.id: CallParticipant.dummy(id: self.user.id)] }
        try await mockWebRTCCoordinatorFactory.mockCoordinatorStack.coordinator.stateAdapter.configurePeerConnections()
        await mockWebRTCCoordinatorFactory.mockCoordinatorStack.coordinator.stateAdapter
            .set(statsAdapter: MockWebRTCStatsAdapter())

        await fulfillment {
            await self
                .mockWebRTCCoordinatorFactory
                .mockCoordinatorStack
                .coordinator
                .stateAdapter
                .participants.count == 1
        }
    }
}

final class MockTestOnlyStage: WebRTCCoordinator.StateMachine.Stage, @unchecked Sendable {
    convenience init() {
        self.init(id: .joined, context: .init())
    }

    override func transition(
        from previousStage: WebRTCCoordinator.StateMachine.Stage
    ) -> Self? {
        self
    }
}
