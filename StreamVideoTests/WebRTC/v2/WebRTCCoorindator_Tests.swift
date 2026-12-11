//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
@testable import StreamVideo
import StreamWebRTC
@preconcurrency import XCTest

final class WebRTCCoordinator_Tests: XCTestCase, @unchecked Sendable {
    /// Class variable that will be used by all test cases in the file. This ensure that only one
    /// PeerConnectionFactory will be created during tests, ensuring that WebRTC deallocation will
    /// only happen once all tests cases in the file ran.
    private nonisolated(unsafe) static var videoConfig: VideoConfig! = .dummy()

    private lazy var user: User! = .dummy()
    private lazy var apiKey: String! = .unique
    private lazy var callCid: String! = .unique
    private lazy var callSettings: CallSettings! = .default
    private lazy var mockCallAuthenticator: MockCallAuthenticator! = .init()
    private lazy var mockWebRTCAuthenticator: MockWebRTCAuthenticator! = .init()
    private lazy var mockPeerConnectionFactory: PeerConnectionFactory! = .build(
        audioProcessingModule: Self.videoConfig.audioProcessingModule,
        audioDeviceModuleSource: MockRTCAudioDeviceModule()
    )
    private lazy var rtcPeerConnectionCoordinatorFactory: MockRTCPeerConnectionCoordinatorFactory! =
        .init(peerConnectionFactory: mockPeerConnectionFactory)
    private lazy var mockSFUStack: MockSFUStack! = .init()
    private lazy var mockClientEventReporter: MockClientEventReporter! = .init()
    private lazy var mockApplicationTerminationAdapter: MockApplicationTerminationAdapter! = .init()
    private lazy var subject: WebRTCCoordinator! = .init(
        user: user,
        apiKey: apiKey,
        callCid: callCid,
        videoConfig: Self.videoConfig,
        callSettings: callSettings,
        clientEventReporter: mockClientEventReporter,
        rtcPeerConnectionCoordinatorFactory: rtcPeerConnectionCoordinatorFactory,
        webRTCAuthenticator: mockWebRTCAuthenticator,
        callAuthentication: mockCallAuthenticator.authenticate
    )

    // MARK: - Lifecycle

    override func setUp() {
        super.setUp()
        mockApplicationTerminationAdapter.makeShared()
    }

    override class func tearDown() {
        Self.videoConfig = nil
        super.tearDown()
    }

    override func tearDown() async throws {
        stageCancellable = nil
        if let previousInternetConnectionObserver {
            InjectedValues[\.internetConnectionObserver] =
                previousInternetConnectionObserver
        }
        previousInternetConnectionObserver = nil
        subject = nil
        mockApplicationTerminationAdapter.dismantle()
        mockApplicationTerminationAdapter = nil
        mockClientEventReporter = nil
        mockSFUStack = nil
        rtcPeerConnectionCoordinatorFactory = nil
        mockCallAuthenticator = nil
        callSettings = nil
        callCid = nil
        apiKey = nil
        user = nil
        mockPeerConnectionFactory = nil
        try await super.tearDown()
    }

    // MARK: - init

    func test_init_propagatesCallSettingsToStateAdapter() async {
        let callSettings = CallSettings(
            audioOn: false,
            videoOn: false,
            cameraPosition: .back
        )
        self.callSettings = callSettings

        _ = subject

        await assertEqualAsync(
            await subject.stateAdapter.callSettings,
            callSettings
        )
    }

    func test_init_stateMachineStartsInIdleStage() {
        XCTAssertEqual(subject.stateMachine.currentStage.id, .idle)
    }

    // MARK: - setMaxConsecutiveNegotiationFailures

    func test_init_maxConsecutiveNegotiationFailures_defaultsToThree() {
        XCTAssertEqual(subject.maxConsecutiveNegotiationFailures, 3)
    }

    func test_setMaxConsecutiveNegotiationFailures_validCount_updatesLimit() {
        subject.setMaxConsecutiveNegotiationFailures(5)

        XCTAssertEqual(subject.maxConsecutiveNegotiationFailures, 5)
    }

    func test_setMaxConsecutiveNegotiationFailures_zero_keepsZero() {
        subject.setMaxConsecutiveNegotiationFailures(0)

        XCTAssertEqual(subject.maxConsecutiveNegotiationFailures, 0)
    }

    func test_setMaxConsecutiveNegotiationFailures_negativeCount_clampsToZero() {
        subject.setMaxConsecutiveNegotiationFailures(-2)

        XCTAssertEqual(subject.maxConsecutiveNegotiationFailures, 0)
    }

    func test_setMaxConsecutiveNegotiationFailures_stageContextReplaced_keepsLimit() {
        subject.setMaxConsecutiveNegotiationFailures(5)

        subject.stateMachine.currentStage.context = .init(coordinator: subject)

        XCTAssertEqual(subject.maxConsecutiveNegotiationFailures, 5)
    }

    func test_resetNegotiationFailures_restoresDefaultLimit() {
        subject.setMaxConsecutiveNegotiationFailures(5)

        subject.resetNegotiationFailures()

        XCTAssertEqual(subject.maxConsecutiveNegotiationFailures, 3)
    }

    // MARK: - publisher negotiation failures

    func test_publisherNegotiation_rejectionBelowLimit_requestsRejoin() async throws {
        let publisher = try await preparePublisher()
        let strategies = Atomic(wrappedValue: [WebRTCCoordinator.StateMachine.ReconnectionStrategy]())
        let cancellable = subject.stateMachine.publisher
            .filter { $0.id == .disconnected }
            .sink { stage in
                strategies.mutate { $0.append(stage.context.reconnectionStrategy) }
            }
        defer { cancellable.cancel() }

        await reject(in: .joined, with: publisher)
        await fulfillment { self.currentStageID == .disconnected }

        XCTAssertEqual(strategies.wrappedValue, [.rejoin])
        await assertDidNotLeave()
    }

    func test_publisherNegotiation_rejectionsReachLimit_leavesWithRepeatedNegotiationFailures()
        async throws {
        let publisher = try await preparePublisher()
        subject.setMaxConsecutiveNegotiationFailures(2)

        await reject(in: .joined, with: publisher)
        await fulfillment { self.currentStageID == .disconnected }
        await reject(in: .joined, with: publisher)
        await fulfillment { self.visitedStageIDs.wrappedValue.contains(.leaving) }

        await fulfillment {
            await !self.mockClientEventReporter.abortedFailures.isEmpty
        }
        let failures = await mockClientEventReporter.abortedFailures
        let failure = try XCTUnwrap(failures.last)
        XCTAssertEqual(failure.leaveReason, "repeated_negotiation_failures")
        XCTAssertEqual(failure.leaveInitiator, .sdkError)
    }

    func test_publisherNegotiation_limitZero_neverLeavesAndKeepsRejoining()
        async throws {
        let publisher = try await preparePublisher()
        subject.setMaxConsecutiveNegotiationFailures(0)

        for round in 1...4 {
            await reject(in: .joined, with: publisher)
            await fulfillment {
                self.visitedStageIDs.wrappedValue
                    .filter { $0 == .disconnected }.count == round
            }
        }

        XCTAssertEqual(
            subject.stateMachine.currentStage.context.reconnectionStrategy,
            .rejoin
        )
        await assertDidNotLeave()
    }

    func test_publisherNegotiation_negativeLimit_neverLeavesAndKeepsRejoining()
        async throws {
        let publisher = try await preparePublisher()
        subject.setMaxConsecutiveNegotiationFailures(-3)

        for round in 1...4 {
            await reject(in: .joined, with: publisher)
            await fulfillment {
                self.visitedStageIDs.wrappedValue
                    .filter { $0 == .disconnected }.count == round
            }
        }

        await assertDidNotLeave()
    }

    func test_publisherNegotiation_rejectionWhileJoining_keepsStageUntilJoined()
        async throws {
        let publisher = try await preparePublisher()
        subject.setMaxConsecutiveNegotiationFailures(1)

        await reject(in: .joining, with: publisher)

        XCTAssertEqual(currentStageID, .joining)
        await assertDidNotLeave()
    }

    func test_publisherNegotiation_rejectionWhilePreparingPeerConnections_keepsStageUntilJoined()
        async throws {
        let publisher = try await preparePublisher()
        subject.setMaxConsecutiveNegotiationFailures(1)

        await reject(in: .peerConnectionPreparing, with: publisher)

        XCTAssertEqual(currentStageID, .peerConnectionPreparing)
        await assertDidNotLeave()
    }

    func test_publisherNegotiation_rejectionWhileJoining_belowLimit_rejoinsOnceJoined()
        async throws {
        try await assertPendingRejectionRejoinsOnceJoined(
            rejectedIn: .joining
        )
    }

    func test_publisherNegotiation_rejectionWhilePreparingPeerConnections_belowLimit_rejoinsOnceJoined()
        async throws {
        try await assertPendingRejectionRejoinsOnceJoined(
            rejectedIn: .peerConnectionPreparing
        )
    }

    func test_publisherNegotiation_rejectionWhileJoining_atLimit_leavesOnceJoined()
        async throws {
        try await assertPendingRejectionLeavesOnceJoined(rejectedIn: .joining)
    }

    func test_publisherNegotiation_rejectionWhilePreparingPeerConnections_atLimit_leavesOnceJoined()
        async throws {
        try await assertPendingRejectionLeavesOnceJoined(
            rejectedIn: .peerConnectionPreparing
        )
    }

    func test_publisherNegotiation_rejectionWhileJoining_limitZero_rejoinsOnceJoined()
        async throws {
        let publisher = try await preparePublisher()
        subject.setMaxConsecutiveNegotiationFailures(0)

        await reject(in: .joining, with: publisher)
        enterWithoutWaiting(.joined)

        await fulfillment { self.currentStageID == .disconnected }
        await assertDidNotLeave()
    }

    func test_publisherNegotiation_pendingRejectionThenAcceptance_staysJoined()
        async throws {
        let publisher = try await preparePublisher()

        for id in [
            WebRTCCoordinator.StateMachine.Stage.ID.joining,
            .peerConnectionPreparing
        ] {
            subject.resetNegotiationFailures()
            subject.setMaxConsecutiveNegotiationFailures(2)
            await reject(in: id, with: publisher)
            await accept(in: id, with: publisher)

            enterWithoutWaiting(.joined)
            await flushNegotiationTasks()

            XCTAssertEqual(currentStageID, .joined, "\(id)")
            // The streak is 0, so one live rejection stays below the limit.
            publisher.stubPublisherNegotiationSubject.send(false)
            await fulfillment { self.currentStageID == .disconnected }
        }
        await assertDidNotLeave()
    }

    func test_publisherNegotiation_pendingRejectionThenStageChange_isCleared()
        async throws {
        let publisher = try await preparePublisher()

        for id in [
            WebRTCCoordinator.StateMachine.Stage.ID.error,
            .disconnected,
            .cleanUp
        ] {
            subject.resetNegotiationFailures()
            subject.setMaxConsecutiveNegotiationFailures(1)
            await reject(in: .joining, with: publisher)
            await enter(id)

            enterWithoutWaiting(.joined)
            await flushNegotiationTasks()

            XCTAssertEqual(currentStageID, .joined, "\(id)")
        }
        await assertDidNotLeave()
    }

    func test_publisherNegotiation_pendingRejectionAndLiveRejection_countsOnce()
        async throws {
        let publisher = try await preparePublisher()
        subject.setMaxConsecutiveNegotiationFailures(2)
        let strategies = Atomic(
            wrappedValue: [WebRTCCoordinator.StateMachine.ReconnectionStrategy]()
        )
        let cancellable = subject.stateMachine.publisher
            .filter { $0.id == .disconnected }
            .sink { stage in
                strategies.mutate { $0.append(stage.context.reconnectionStrategy) }
            }
        defer { cancellable.cancel() }

        // The pending rejection and the live one are one streak step.
        await reject(in: .joining, with: publisher)
        enterWithoutWaiting(.joined)
        publisher.stubPublisherNegotiationSubject.send(false)
        await fulfillment { self.currentStageID == .disconnected }
        await assertDidNotLeave()
        XCTAssertEqual(strategies.wrappedValue, [.rejoin])

        // The second step reaches the limit of 2.
        await reject(in: .joined, with: publisher)
        await fulfillment { self.visitedStageIDs.wrappedValue.contains(.leaving) }
        await fulfillment {
            await !self.mockClientEventReporter.abortedFailures.isEmpty
        }
        let failures = await mockClientEventReporter.abortedFailures
        let failure = try XCTUnwrap(failures.last)
        XCTAssertEqual(failure.leaveReason, "repeated_negotiation_failures")
    }

    func test_publisherNegotiation_resetNegotiationFailures_clearsPendingRejection()
        async throws {
        let publisher = try await preparePublisher()
        subject.setMaxConsecutiveNegotiationFailures(1)

        await reject(in: .joining, with: publisher)
        subject.resetNegotiationFailures()
        subject.setMaxConsecutiveNegotiationFailures(1)
        enterWithoutWaiting(.joined)
        await flushNegotiationTasks()

        XCTAssertEqual(currentStageID, .joined)
        await assertDidNotLeave()
    }

    func test_publisherNegotiation_cleanUp_clearsPendingRejectionAndLimit()
        async throws {
        let publisher = try await preparePublisher()
        subject.setMaxConsecutiveNegotiationFailures(1)

        await reject(in: .joining, with: publisher)
        await subject.cleanUp()
        enterWithoutWaiting(.joined)
        await flushNegotiationTasks()

        XCTAssertEqual(subject.maxConsecutiveNegotiationFailures, 3)
        XCTAssertEqual(currentStageID, .joined)
        await assertDidNotLeave()
    }

    func test_publisherNegotiation_acceptanceWhileSettingUpOrJoined_resetsStreak()
        async throws {
        let publisher = try await preparePublisher()

        for id in [
            WebRTCCoordinator.StateMachine.Stage.ID.joining,
            .peerConnectionPreparing,
            .joined
        ] {
            subject.resetNegotiationFailures()
            subject.setMaxConsecutiveNegotiationFailures(2)
            await reject(in: .joined, with: publisher)
            await fulfillment { self.currentStageID == .disconnected }

            await accept(in: id, with: publisher)
            await reject(in: .joined, with: publisher)

            XCTAssertEqual(currentStageID, .disconnected, "\(id)")
        }
        await assertDidNotLeave()
    }

    func test_publisherNegotiation_acceptanceWhileRejoining_doesNotResetStreak()
        async throws {
        try await assertAcceptanceDoesNotResetStreak(in: .rejoining)
    }

    func test_publisherNegotiation_acceptanceWhileMigrating_doesNotResetStreak()
        async throws {
        try await assertAcceptanceDoesNotResetStreak(in: .migrating)
    }

    func test_publisherNegotiation_acceptanceWhileDisconnected_doesNotResetStreak()
        async throws {
        try await assertAcceptanceDoesNotResetStreak(in: .disconnected)
    }

    func test_publisherNegotiation_staleRejectionWhileDisconnected_keepsMigrateStrategy()
        async throws {
        let publisher = try await preparePublisher()
        subject.setMaxConsecutiveNegotiationFailures(3)

        await enter(.disconnected, strategy: .migrate)
        publisher.stubPublisherNegotiationSubject.send(false)

        XCTAssertEqual(currentStageID, .disconnected)
        XCTAssertEqual(
            subject.stateMachine.currentStage.context.reconnectionStrategy,
            .migrate
        )
        await assertDidNotLeave()
    }

    func test_publisherNegotiation_rejectionOutsideNegotiationStages_isIgnored()
        async throws {
        let publisher = try await preparePublisher()
        subject.setMaxConsecutiveNegotiationFailures(1)

        for id in [
            WebRTCCoordinator.StateMachine.Stage.ID.rejoining,
            .migrating,
            .fastReconnecting,
            .disconnected
        ] {
            await reject(in: id, with: publisher)

            XCTAssertEqual(currentStageID, id)
        }
        await assertDidNotLeave()
    }

    func test_publisherNegotiation_acceptedBetweenRejections_resetsStreak()
        async throws {
        let publisher = try await preparePublisher()
        subject.setMaxConsecutiveNegotiationFailures(3)

        await reject(in: .joined, with: publisher)
        await fulfillment { self.currentStageID == .disconnected }
        await reject(in: .joined, with: publisher)
        await fulfillment { self.currentStageID == .disconnected }
        await accept(in: .joined, with: publisher)
        await reject(in: .joined, with: publisher)

        XCTAssertEqual(currentStageID, .disconnected)
        await assertDidNotLeave()
    }

    func test_publisherNegotiation_rejectionFollowedByAcceptance_resetsStreak()
        async throws {
        let publisher = try await preparePublisher()
        subject.setMaxConsecutiveNegotiationFailures(2)

        await enter(.joined)
        publisher.stubPublisherNegotiationSubject.send(false)
        await enter(.joined)
        publisher.stubPublisherNegotiationSubject.send(true)
        await reject(in: .joined, with: publisher)

        XCTAssertEqual(currentStageID, .disconnected)
        await assertDidNotLeave()
    }

    func test_publisherNegotiation_retainedPeerReentersJoined_doesNotCountTwice()
        async throws {
        let publisher = try await preparePublisher()
        subject.setMaxConsecutiveNegotiationFailures(2)

        await reject(in: .joined, with: publisher)
        await fulfillment { self.currentStageID == .disconnected }
        await enter(.joined)

        XCTAssertEqual(currentStageID, .joined)
        await assertDidNotLeave()

        publisher.stubPublisherNegotiationSubject.send(false)
        await fulfillment { self.visitedStageIDs.wrappedValue.contains(.leaving) }
    }

    func test_publisherNegotiation_resetNegotiationFailures_clearsStreak()
        async throws {
        let publisher = try await preparePublisher()
        subject.setMaxConsecutiveNegotiationFailures(2)

        await reject(in: .joined, with: publisher)
        await fulfillment { self.currentStageID == .disconnected }
        subject.resetNegotiationFailures()
        subject.setMaxConsecutiveNegotiationFailures(2)
        await reject(in: .joined, with: publisher)

        XCTAssertEqual(currentStageID, .disconnected)
        await assertDidNotLeave()
    }

    func test_publisherNegotiation_cleanUpStage_resetsStreakAndLimit()
        async throws {
        var publisher = try await preparePublisher()
        subject.setMaxConsecutiveNegotiationFailures(2)
        await reject(in: .joined, with: publisher)
        await fulfillment { self.currentStageID == .disconnected }

        subject.stateMachine.transition(
            .cleanUp(subject.stateMachine.currentStage.context)
        )
        await fulfillment { self.currentStageID == .idle }
        publisher = try await preparePublisher()
        await reject(in: .joined, with: publisher)
        await fulfillment { self.currentStageID == .disconnected }
        await reject(in: .joined, with: publisher)

        XCTAssertEqual(currentStageID, .disconnected)
        await assertDidNotLeave()
    }

    // MARK: - connect

    func test_connect_shouldSetInitialCallSettingsAndTransitionStateMachine() async throws {
        let expectedCallSettings = CallSettings(cameraPosition: .back)
        let expectedOptions = CreateCallOptions(
            memberIds: [.unique, .unique],
            members: [.init(userId: .unique)],
            custom: [.unique: .bool(true)],
            settings: CallSettingsRequest(audio: .init(defaultDevice: .earpiece)),
            startsAt: .init(timeIntervalSince1970: 100),
            team: .unique,
            highScaleLivestreamPublisherHint: true
        )
        let expectedJoinSource = JoinSource.callKit(.init {})

        try await assertTransitionToStage(
            .connecting,
            operation: {
                let joinResponseHandler = PassthroughSubject<JoinCallResponse, Error>()
                try await self
                    .subject
                    .connect(
                        callSettings: expectedCallSettings,
                        options: expectedOptions,
                        ring: true,
                        notify: true,
                        source: expectedJoinSource,
                        joinResponseHandler: joinResponseHandler
                    )
            }
        ) { stage in
            let expectedStage = try XCTUnwrap(stage as? WebRTCCoordinator.StateMachine.Stage.ConnectingStage)
            XCTAssertEqual(expectedStage.options?.memberIds, expectedOptions.memberIds)
            XCTAssertEqual(expectedStage.options?.members, expectedOptions.members)
            XCTAssertEqual(expectedStage.options?.custom, expectedOptions.custom)
            XCTAssertEqual(expectedStage.options?.settings?.audio?.defaultDevice, .earpiece)
            XCTAssertEqual(expectedStage.options?.startsAt, expectedOptions.startsAt)
            XCTAssertEqual(expectedStage.options?.team, expectedOptions.team)
            XCTAssertEqual(
                expectedStage.context.highScaleLivestreamPublisherHint,
                true
            )
            XCTAssertTrue(expectedStage.ring)
            XCTAssertTrue(expectedStage.notify)
            XCTAssertEqual(expectedStage.context.joinSource, expectedJoinSource)
            XCTAssertNotNil(expectedStage.context.joinResponseHandler)
            await self.fulfillment {
                await self.mockClientEventReporter.reportJoinInitiatedCallCount == 1
            }
            let joinInitiatedDetails = await self.mockClientEventReporter
                .reportJoinInitiatedDetails
                .first
            XCTAssertEqual(
                joinInitiatedDetails?.coordinatorConnectId,
                expectedStage.context.coordinatorConnectId
            )
            await self.assertEqualAsync(
                await self.subject.stateAdapter.initialCallSettings,
                expectedCallSettings
            )
        }
    }

    func test_connect_rejectedTransition_keepsHighScaleHint() async throws {
        let canAuthenticate = CurrentValueSubject<Bool, Never>(false)
        mockWebRTCAuthenticator.onAuthenticate = { @Sendable in
            _ = try await canAuthenticate
                .filter { $0 }
                .nextValue(timeout: defaultTimeout)
        }
        let firstHandler = PassthroughSubject<JoinCallResponse, Error>()
        let secondHandler = PassthroughSubject<JoinCallResponse, Error>()
        let options = CreateCallOptions(
            highScaleLivestreamPublisherHint: true
        )

        try await subject.connect(
            callSettings: nil,
            options: options,
            ring: false,
            notify: false,
            source: .inApp,
            joinResponseHandler: firstHandler
        )
        await fulfillment {
            self.subject.stateMachine.currentStage.id == .connecting
        }
        await fulfillment {
            await self.mockClientEventReporter.reportJoinInitiatedCallCount == 1
        }

        try await subject.connect(
            callSettings: nil,
            options: nil,
            ring: false,
            notify: false,
            source: .inApp,
            joinResponseHandler: secondHandler
        )

        XCTAssertEqual(
            subject
                .stateMachine
                .currentStage
                .context
                .highScaleLivestreamPublisherHint,
            true
        )
        let reportJoinInitiatedCallCount = await mockClientEventReporter
            .reportJoinInitiatedCallCount
        XCTAssertEqual(reportJoinInitiatedCallCount, 1)
        canAuthenticate.send(true)
    }

    // MARK: - cleanUp

    func test_cleanUp_shouldCallStateAdapterCleanUp() async throws {
        try await prepareAsConnected()
        let mockPublisher = try await XCTAsyncUnwrap(
            await subject
                .stateAdapter
                .publisher as? MockRTCPeerConnectionCoordinator
        )
        let mockSubscriber = try await XCTAsyncUnwrap(
            await subject
                .stateAdapter
                .subscriber as? MockRTCPeerConnectionCoordinator
        )

        await subject.cleanUp()
        await fulfillment { await self.subject.stateAdapter.participants == [:] }

        XCTAssertEqual(mockPublisher.timesCalled(.close), 1)
        XCTAssertEqual(mockSubscriber.timesCalled(.close), 1)
        XCTAssertEqual(mockSFUStack.webSocket.timesCalled(.disconnectAsync), 1)
        await assertNilAsync(await subject.stateAdapter.publisher)
        await assertNilAsync(await subject.stateAdapter.subscriber)
        await assertNilAsync(await subject.stateAdapter.statsAdapter)
        await assertNilAsync(await subject.stateAdapter.sfuAdapter)
        await assertEqualAsync(await subject.stateAdapter.token, "")
        await assertEqualAsync(await subject.stateAdapter.sessionID, "")
        await assertEqualAsync(await subject.stateAdapter.ownCapabilities, [])
        await assertEqualAsync(await subject.stateAdapter.participantsCount, 0)
        await assertEqualAsync(await subject.stateAdapter.anonymousCount, 0)
        await assertEqualAsync(await subject.stateAdapter.participantPins, [])
    }

    // MARK: - leave

    func test_leave_coordinatorReleasedBeforeStageRuns_completesTeardown() async throws {
        try await assertTeardownAfterReleasingCoordinator(stageID: .leaving)
    }

    func test_cleanUp_coordinatorReleasedBeforeStageRuns_completesTeardown() async throws {
        try await assertTeardownAfterReleasingCoordinator(stageID: .cleanUp)
    }

    func test_leave_shouldTransitionStateMachineToLeaving() async throws {
        try await connectToCall()

        await assertTransitionToStage(.leaving) {
            self.subject.leave(reason: nil)
        } handler: { _ in }
    }

    // MARK: - applicationWillTerminate

    func test_applicationWillTerminate_inCall_sendsLeaveRequestAndDisconnects() async throws {
        try await connectToCall()
        let sessionId = await subject.stateAdapter.sessionID
        mockSFUStack.setConnectionState(to: .connected(healthCheckInfo: .init()))

        mockApplicationTerminationAdapter.simulateApplicationWillTerminate()

        let webSocket = mockSFUStack.webSocket
        // The joining stage can record a join request before the leave.
        let leaveRequest = webSocket
            .recordedInputPayload(
                Stream_Video_Sfu_Event_SfuRequest.self,
                for: .send
            )?
            .first {
                if case .leaveCallRequest = $0.requestPayload { return true }
                return false
            }?
            .leaveCallRequest
        XCTAssertEqual(leaveRequest?.sessionID, sessionId)
        XCTAssertEqual(
            leaveRequest?.reason,
            Call.LeaveReason.appTerminated.rawValue
        )
        XCTAssertEqual(webSocket.timesCalled(.disconnectAsync), 1)
    }

    // MARK: - changeCameraMode

    func test_changeCameraMode_shouldUpdateCameraPosition() async throws {
        try await prepareAsConnected()
        let mockPublisher = try await XCTAsyncUnwrap(
            await subject
                .stateAdapter
                .publisher as? MockRTCPeerConnectionCoordinator
        )

        let expected = await subject.stateAdapter.callSettings.cameraPosition.next()
        try await subject.changeCameraMode(position: expected)

        await fulfillment {
            let cameraPosition = await self.subject.stateAdapter.callSettings.cameraPosition
            return cameraPosition == expected
        }

        XCTAssertEqual(
            mockPublisher.recordedInputPayload(
                AVCaptureDevice.Position.self,
                for: .didUpdateCameraPosition
            )?.last,
            (expected == .front) ? .front : .back
        )
    }

    // MARK: - changeAudioState

    func test_changeAudioState_shouldUpdateAudioState() async throws {
        await subject.stateAdapter.enqueueOwnCapabilities { [.sendAudio, .sendVideo] }
        await subject.changeAudioState(isEnabled: false)

        await fulfillment {
            let currentValue = await self.subject.stateAdapter.callSettings.audioOn
            return currentValue == false
        }
    }

    // MARK: - changeSoundState

    func test_changeSoundState_shouldUpdateAudioOutputState() async throws {
        await subject.stateAdapter.enqueueOwnCapabilities { [.sendAudio, .sendVideo] }
        await subject.changeSoundState(isEnabled: false)

        await fulfillment {
            let currentValue = await self.subject.stateAdapter.callSettings.audioOutputOn
            return currentValue == false
        }
    }

    // MARK: - changeSpeakerState

    func test_changeSpeakerState_shouldUpdateSpeakerState() async throws {
        await subject.stateAdapter.enqueueOwnCapabilities { [.sendAudio, .sendVideo] }

        await subject.changeSpeakerState(isEnabled: false)

        await fulfillment {
            let currentValue = await self.subject.stateAdapter.callSettings.speakerOn
            return currentValue == false
        }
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
                .subject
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
                .subject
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
            await subject
                .stateAdapter
                .publisher as? MockRTCPeerConnectionCoordinator
        )

        await subject.setVideoFilter(expected)

        let actual = try XCTUnwrap(mockPublisher.recordedInputPayload(VideoFilter.self, for: .setVideoFilter)?.last)
        XCTAssertEqual(actual.id, expected.id)
        XCTAssertEqual(actual.name, expected.name)
    }

    // MARK: - startScreensharing

    func test_startScreensharing_typeIsInApp_shouldBeginScreenSharing() async throws {
        try await prepareAsConnected()
        let ownCapabilities = [OwnCapability.createReaction]
        await subject.stateAdapter.enqueueOwnCapabilities { Set(ownCapabilities) }
        let mockPublisher = try await XCTAsyncUnwrap(
            await subject
                .stateAdapter
                .publisher as? MockRTCPeerConnectionCoordinator
        )

        try await subject.startScreensharing(type: .inApp, includeAudio: true)
        await fulfillment { mockPublisher.timesCalled(.beginScreenSharing) == 1 }

        let actual = try XCTUnwrap(
            mockPublisher.recordedInputPayload(
                (ScreensharingType, [OwnCapability], Bool).self,
                for: .beginScreenSharing
            )?.first
        )
        XCTAssertEqual(actual.0, .inApp)
        XCTAssertEqual(actual.1, ownCapabilities)
    }

    func test_startScreensharing_typeIsBroadcast_shouldBeginScreenSharing() async throws {
        try await prepareAsConnected()
        let ownCapabilities = [OwnCapability.createReaction]
        await subject.stateAdapter.enqueueOwnCapabilities { Set(ownCapabilities) }
        let mockPublisher = try await XCTAsyncUnwrap(
            await subject
                .stateAdapter
                .publisher as? MockRTCPeerConnectionCoordinator
        )

        try await subject.startScreensharing(type: .broadcast, includeAudio: true)
        await fulfillment { mockPublisher.timesCalled(.beginScreenSharing) == 1 }

        let actual = try XCTUnwrap(
            mockPublisher.recordedInputPayload(
                (ScreensharingType, [OwnCapability], Bool).self,
                for: .beginScreenSharing
            )?.first
        )
        XCTAssertEqual(actual.0, .broadcast)
        XCTAssertEqual(actual.1, ownCapabilities)
    }

    // MARK: - stopScreensharing

    func test_stopScreensharing_shouldStopScreenSharing() async throws {
        try await prepareAsConnected()
        let mockPublisher = try await XCTAsyncUnwrap(
            await subject
                .stateAdapter
                .publisher as? MockRTCPeerConnectionCoordinator
        )

        try await subject.stopScreensharing()

        await fulfillment {
            mockPublisher.timesCalled(.stopScreenSharing) == 1
        }
    }

    // MARK: - changePinState

    func test_changePinState_isEnabledTrue_shouldUpdateParticipantPin() async throws {
        try await prepareAsConnected()

        try await subject.changePinState(isEnabled: true, sessionId: user.id)

        await fulfillment {
            await self
                .subject
                .stateAdapter
                .participants[self.user.id]?
                .pin?.isLocal == true
        }
    }

    func test_changePinState_isEnabledFalse_shouldUpdateParticipantPin() async throws {
        try await prepareAsConnected()
        try await subject.changePinState(isEnabled: true, sessionId: user.id)

        try await subject.changePinState(isEnabled: false, sessionId: user.id)

        await fulfillment {
            await self
                .subject
                .stateAdapter
                .participants[self.user.id]?
                .pin == nil
        }
    }

    // MARK: - startNoiseCancellation

    func test_startNoiseCancellation_shouldEnableNoiseCancellationForSession() async throws {
        try await prepareAsConnected()

        try await subject.startNoiseCancellation(user.id)

        XCTAssertEqual(
            mockSFUStack.service.startNoiseCancellationWasCalledWithRequest?.sessionID,
            user.id
        )
    }

    // MARK: - stopNoiseCancellation

    func test_stopNoiseCancellation_shouldDisableNoiseCancellationForSession() async throws {
        try await prepareAsConnected()

        try await subject.stopNoiseCancellation(user.id)

        XCTAssertEqual(
            mockSFUStack.service.stopNoiseCancellationWasCalledWithRequest?.sessionID,
            user.id
        )
    }

    // MARK: - focus

    func test_focus_shouldFocusOnSpecifiedPoint() async throws {
        try await prepareAsConnected()
        let mockPublisher = try await XCTAsyncUnwrap(
            await subject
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
            await subject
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
            await subject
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
            await subject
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
            await subject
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
            await subject
                .stateAdapter
                .publisher as? MockRTCPeerConnectionCoordinator
        )

        try await subject.zoom(by: 32)

        await fulfillment {
            mockPublisher.recordedInputPayload(CGFloat.self, for: .zoom)?.last == 32
        }
        XCTAssertEqual(
            mockPublisher.recordedInputPayload(CGFloat.self, for: .zoom)?.last,
            32
        )
    }

    // MARK: - setIncomingVideoQualitySettings

    func test_setIncomingVideoQualitySettings_correctlyUpdatesStateAdapter() async throws {
        try await prepareAsConnected()
        let incomingVideoQualitySettings = IncomingVideoQualitySettings.manual(
            group: .custom(sessionIds: [.unique, .unique]),
            targetSize: .init(
                width: 11,
                height: 10
            )
        )

        await subject.setIncomingVideoQualitySettings(incomingVideoQualitySettings)

        await assertEqualAsync(
            await subject.stateAdapter.incomingVideoQualitySettings,
            incomingVideoQualitySettings
        )
    }

    // MARK: - setDisconnectionTimeout

    func test_setDisconnectionTimeout_correctlyUpdatesStageContext() async throws {
        try await prepareAsConnected()

        subject.setDisconnectionTimeout(11)

        XCTAssertEqual(
            subject.stateMachine.currentStage.context.disconnectionTimeout,
            11
        )
    }

    // MARK: - updatePublishOptions

    func test_updatePublishOptions_shouldCallUpdatePublishOptionsCoordinator() async throws {
        try await prepareAsConnected()

        await subject.updatePublishOptions(
            preferredVideoCodec: .vp9,
            maxBitrate: 1000
        )

        let publishOptions = await subject
            .stateAdapter
            .publishOptions
        XCTAssertEqual(publishOptions.video.count, 1)
        let videoPublishOptions = try XCTUnwrap(publishOptions.video.first)
        XCTAssertEqual(videoPublishOptions.codec, .vp9)
        XCTAssertEqual(videoPublishOptions.bitrate, 1000)
    }

    // MARK: - enableClientCapabilities

    func test_enableClientCapabilities_correctlyUpdatesStateAdapter() async throws {
        await subject.enableClientCapabilities([.subscriberVideoPause])

        await assertEqualAsync(
            await subject.stateAdapter.clientCapabilities,
            [.subscriberVideoPause]
        )
    }

    // MARK: - disableClientCapabilities

    func test_disableClientCapabilities_correctlyUpdatesStateAdapter() async throws {
        await subject.disableClientCapabilities([.subscriberVideoPause])

        await assertEqualAsync(
            await subject.stateAdapter.clientCapabilities,
            []
        )
    }

    // MARK: - Private helpers

    /// A stage that accepts any previous stage, so tests can place the
    /// coordinator in a given stage without running its logic.
    private final class StubStage: WebRTCCoordinator.StateMachine.Stage,
        @unchecked Sendable {
        override func transition(
            from previousStage: WebRTCCoordinator.StateMachine.Stage
        ) -> Self? { self }
    }

    /// Every stage the coordinator entered, because a leave can reach `idle`
    /// before a test observes `leaving`.
    private let visitedStageIDs = Atomic(
        wrappedValue: [WebRTCCoordinator.StateMachine.Stage.ID]()
    )
    private var stageCancellable: AnyCancellable?
    private var previousInternetConnectionObserver: InternetConnectionProtocol?

    private var currentStageID: WebRTCCoordinator.StateMachine.Stage.ID {
        subject.stateMachine.currentStage.id
    }

    /// Prepares the peer connections and keeps the internet offline, so a
    /// disconnected stage stays in place.
    private func preparePublisher() async throws -> MockRTCPeerConnectionCoordinator {
        let internetConnection = MockInternetConnection()
        // Keep the first original, so a second call can't restore a mock.
        if previousInternetConnectionObserver == nil {
            previousInternetConnectionObserver =
                InjectedValues[\.internetConnectionObserver]
        }
        InjectedValues[\.internetConnectionObserver] = internetConnection
        internetConnection.subject.send(.unknown)
        stageCancellable = subject.stateMachine.publisher.sink { [visitedStageIDs] stage in
            visitedStageIDs.mutate { $0.append(stage.id) }
        }
        try await prepareAsConnected(videoFilter: nil)
        return try await XCTAsyncUnwrap(
            await subject.stateAdapter.publisher as? MockRTCPeerConnectionCoordinator
        )
    }

    private func assertDidNotLeave(
        file: StaticString = #file,
        line: UInt = #line
    ) async {
        let failures = await mockClientEventReporter.abortedFailures
        XCTAssertTrue(failures.isEmpty, file: file, line: line)
        XCTAssertFalse(visitedStageIDs.wrappedValue.contains(.leaving), file: file, line: line)
    }

    /// Enters `id` without waiting for it to stay current, because the
    /// coordinator can leave it right away.
    private func enterWithoutWaiting(
        _ id: WebRTCCoordinator.StateMachine.Stage.ID
    ) {
        subject.stateMachine.transition(
            StubStage(id: id, context: subject.stateMachine.currentStage.context)
        )
    }

    /// Lets a task that a stale pending rejection could start run first.
    /// Without a pending rejection, entering `joined` starts no task.
    private func flushNegotiationTasks() async {
        for _ in 0..<50 { await Task.yield() }
    }

    /// Proves a rejection that ends before `joined` requests a rejoin once
    /// the coordinator is `joined`.
    private func assertPendingRejectionRejoinsOnceJoined(
        rejectedIn id: WebRTCCoordinator.StateMachine.Stage.ID
    ) async throws {
        let publisher = try await preparePublisher()
        subject.setMaxConsecutiveNegotiationFailures(2)
        let strategies = Atomic(
            wrappedValue: [WebRTCCoordinator.StateMachine.ReconnectionStrategy]()
        )
        let cancellable = subject.stateMachine.publisher
            .filter { $0.id == .disconnected }
            .sink { stage in
                strategies.mutate { $0.append(stage.context.reconnectionStrategy) }
            }
        defer { cancellable.cancel() }

        await reject(in: id, with: publisher)
        XCTAssertEqual(currentStageID, id)
        enterWithoutWaiting(.joined)

        await fulfillment { self.currentStageID == .disconnected }
        XCTAssertEqual(strategies.wrappedValue, [.rejoin])
        await assertDidNotLeave()
    }

    /// Proves a rejection that ends before `joined` leaves the call once the
    /// coordinator is `joined` and the limit is `1`.
    private func assertPendingRejectionLeavesOnceJoined(
        rejectedIn id: WebRTCCoordinator.StateMachine.Stage.ID
    ) async throws {
        let publisher = try await preparePublisher()
        subject.setMaxConsecutiveNegotiationFailures(1)

        await reject(in: id, with: publisher)
        XCTAssertEqual(currentStageID, id)
        enterWithoutWaiting(.joined)

        await fulfillment { self.visitedStageIDs.wrappedValue.contains(.leaving) }
        await fulfillment {
            await !self.mockClientEventReporter.abortedFailures.isEmpty
        }
        let failures = await mockClientEventReporter.abortedFailures
        let failure = try XCTUnwrap(failures.last)
        XCTAssertEqual(failure.leaveReason, "repeated_negotiation_failures")
        XCTAssertEqual(failure.leaveInitiator, .sdkError)
    }

    private func enter(
        _ id: WebRTCCoordinator.StateMachine.Stage.ID,
        strategy: WebRTCCoordinator.StateMachine.ReconnectionStrategy? = nil
    ) async {
        var context = subject.stateMachine.currentStage.context
        if let strategy { context.reconnectionStrategy = strategy }
        subject.stateMachine.transition(StubStage(id: id, context: context))
        await fulfillment { self.currentStageID == id }
    }

    /// Accepts a negotiation while the coordinator is in `id`.
    private func accept(
        in id: WebRTCCoordinator.StateMachine.Stage.ID,
        with publisher: MockRTCPeerConnectionCoordinator
    ) async {
        await enter(id)
        publisher.stubPublisherNegotiationSubject.send(true)
    }

    /// Proves an acceptance outside the session stages leaves the streak, by
    /// reaching the limit with the next rejection.
    private func assertAcceptanceDoesNotResetStreak(
        in id: WebRTCCoordinator.StateMachine.Stage.ID
    ) async throws {
        let publisher = try await preparePublisher()
        subject.setMaxConsecutiveNegotiationFailures(2)
        await reject(in: .joined, with: publisher)
        await fulfillment { self.currentStageID == .disconnected }

        await accept(in: id, with: publisher)
        await reject(in: .joined, with: publisher)

        await fulfillment { self.visitedStageIDs.wrappedValue.contains(.leaving) }
    }

    /// Rejects a negotiation while the coordinator is in `id`, like the
    /// publisher of a rejoined session does.
    private func reject(
        in id: WebRTCCoordinator.StateMachine.Stage.ID,
        with publisher: MockRTCPeerConnectionCoordinator
    ) async {
        await enter(id)
        publisher.stubPublisherNegotiationSubject.send(false)
    }

    private func assertTeardownAfterReleasingCoordinator(
        stageID: WebRTCCoordinator.StateMachine.Stage.ID
    ) async throws {
        try await prepareAsConnected(videoFilter: nil)
        let stateAdapter = subject.stateAdapter
        let publisher = try await XCTAsyncUnwrap(
            await stateAdapter.publisher as? MockRTCPeerConnectionCoordinator
        )
        let subscriber = try await XCTAsyncUnwrap(
            await stateAdapter.subscriber as? MockRTCPeerConnectionCoordinator
        )
        weak var coordinator = subject
        var context = subject.stateMachine.currentStage.context
        context.sfuEventObserver = .init(
            sfuAdapter: mockSFUStack.adapter,
            stateAdapter: stateAdapter
        )
        let stateMachine = StreamStateMachine<WebRTCCoordinator.StateMachine.Stage>(
            initialStage: .init(id: .joined, context: context)
        )
        let stage: WebRTCCoordinator.StateMachine.Stage = stageID == .leaving
            ? .leaving(context, reason: nil)
            : .cleanUp(context)
        let reachedIdle = expectation(description: "Teardown reached idle")
        let subscription = stateMachine.publisher
            .filter { $0.id == .idle }
            .prefix(1)
            .sink { _ in reachedIdle.fulfill() }
        defer { subscription.cancel() }

        subject = nil
        stateMachine.transition(to: stage)

        await fulfillment(of: [reachedIdle], timeout: defaultTimeout)
        XCTAssertEqual(publisher.timesCalled(.close), 1)
        XCTAssertEqual(subscriber.timesCalled(.close), 1)
        await assertNilAsync(await stateAdapter.sfuAdapter)
        await assertNilAsync(await stateAdapter.statsAdapter)
        await fulfillment { [weak coordinator] in coordinator == nil }
        XCTAssertNil(coordinator)
        await stateAdapter.cleanUp()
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

    private func connectToCall() async throws {
        mockWebRTCAuthenticator
            .stub(
                for: .authenticate,
                with: Result<(SFUAdapter, JoinCallResponse), Error>
                    .success((mockSFUStack.adapter, JoinCallResponse.dummy()))
            )
        mockWebRTCAuthenticator.stub(
            for: .waitForAuthentication,
            with: Result<Void, Error>.success(())
        )

        try await assertTransitionToStage(
            .connected,
            operation: {
                try await self
                    .subject
                    .connect(
                        callSettings: nil,
                        options: nil,
                        ring: true,
                        notify: true,
                        source: .inApp,
                        joinResponseHandler: .init()
                    )
            }
        ) { _ in }
    }

    private func assertTransitionToStage(
        _ id: WebRTCCoordinator.StateMachine.Stage.ID,
        operation: @escaping @Sendable () async throws -> Void,
        handler: @escaping @Sendable (WebRTCCoordinator.StateMachine.Stage) async throws -> Void,
        file: StaticString = #file,
        line: UInt = #line
    ) async rethrows {
        _ = subject
        let transitionExpectation = expectation(description: "WebRTCCoordinator is expected to transition to stage id:\(id).")

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                let target = try await self
                    .subject
                    .stateMachine
                    .publisher
                    .filter { $0.id == id }
                    .nextValue(timeout: defaultTimeout)

                await self.assertNoThrowAsync(
                    try await handler(target),
                    file: file,
                    line: line
                )
                transitionExpectation.fulfill()
            }
            group.addTask {
                await self.wait(for: 0.1)
                try await operation()
            }
            group.addTask {
                await self.fulfillment(of: [transitionExpectation], timeout: defaultTimeout)
            }

            try await group.waitForAll()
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
        mockSFUStack.setConnectionState(to: .connected(healthCheckInfo: .init()))
        let ownCapabilities = Set([OwnCapability.blockUsers, .changeMaxDuration, .sendAudio, .sendVideo])
        let callSettings = CallSettings(cameraPosition: .back)
        await subject.stateAdapter.set(sfuAdapter: mockSFUStack.adapter)
        if let videoFilter {
            await subject.stateAdapter.set(videoFilter: videoFilter)
        }
        await subject.stateAdapter.enqueueOwnCapabilities { ownCapabilities }
        await subject.stateAdapter.enqueueCallSettings { _ in callSettings }
        await subject.stateAdapter.set(sessionID: .unique)
        await subject.stateAdapter.set(token: .unique)
        await subject.stateAdapter.set(participantsCount: 12)
        await subject.stateAdapter.set(anonymousCount: 22)
        await subject.stateAdapter.set(participantPins: [PinInfo(isLocal: true, pinnedAt: .init())])
        await subject.stateAdapter.enqueue { _ in [self.user.id: CallParticipant.dummy(id: self.user.id)] }
        try await subject.stateAdapter.configurePeerConnections()
        let statsAdapter = WebRTCStatsAdapter(
            sessionID: .unique,
            unifiedSessionID: .unique,
            isTracingEnabled: true,
            trackStorage: await subject.stateAdapter.trackStorage
        )
        await subject.stateAdapter.set(statsAdapter: statsAdapter)
    }
}
