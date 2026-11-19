//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
@testable import StreamVideo
import XCTest

final class WebRTCCoordinatorStateMachine_ConnectingStageTests: XCTestCase, @unchecked Sendable {

    private nonisolated(unsafe) static var videoConfig: VideoConfig! = .dummy()

    private lazy var allOtherStages: [WebRTCCoordinator.StateMachine.Stage]! = WebRTCCoordinator
        .StateMachine
        .Stage
        .ID
        .allCases
        .filter { $0 != subject.id }
        .map { WebRTCCoordinator.StateMachine.Stage(id: $0, context: .init()) }
    private lazy var validStages: Set<WebRTCCoordinator.StateMachine.Stage.ID>! = [.idle, .rejoining]
    private lazy var subject: WebRTCCoordinator.StateMachine.Stage! = .connecting(
        .init(),
        create: true,
        options: nil,
        ring: true,
        notify: false
    )
    private lazy var mockCoordinatorStack: MockWebRTCCoordinatorStack! = .init(
        videoConfig: Self.videoConfig
    )

    // MARK: - Lifecycle

    override class func tearDown() {
        Self.videoConfig = nil
        super.tearDown()
    }

    override func tearDown() {
        allOtherStages = nil
        validStages = nil
        subject = nil
        mockCoordinatorStack = nil
        super.tearDown()
    }

    // MARK: - init

    func test_init() {
        XCTAssertEqual(subject.id, .connecting)
    }

    // MARK: - transition

    func test_transition() {
        for nextStage in allOtherStages {
            if validStages.contains(nextStage.id) {
                XCTAssertNotNil(subject.transition(from: nextStage))
            } else {
                XCTAssertNil(subject.transition(from: nextStage))
            }
        }
    }

    // MARK: - transition from `.idle`

    func test_willTransitionAway_pendingAuthentication_discardsLateResponse() async throws {
        let authenticationStarted = expectation(description: "Authentication started")
        let gate = AuthenticationGate()
        let transitions = CurrentValueSubject<WebRTCCoordinator.StateMachine.Stage?, Never>(nil)
        subject.context.coordinator = mockCoordinatorStack.coordinator
        subject.context.authenticator = mockCoordinatorStack.webRTCAuthenticator
        mockCoordinatorStack.webRTCAuthenticator.stub(
            for: .authenticate,
            with: Result<(SFUAdapter, JoinCallResponse), Error>
                .success((mockCoordinatorStack.sfuStack.adapter, .dummy()))
        )
        mockCoordinatorStack.webRTCAuthenticator.stub(
            for: .waitForAuthentication,
            with: Result<Void, Error>.success(())
        )
        mockCoordinatorStack.webRTCAuthenticator.onAuthenticate = {
            await gate.wait { authenticationStarted.fulfill() }
            XCTAssertTrue(Task.isCancelled)
        }
        subject.transition = { transitions.send($0) }
        _ = subject.transition(from: .idle(subject.context))
        await fulfillment(of: [authenticationStarted], timeout: defaultTimeout)

        subject.willTransitionAway()
        gate.resume()

        let target = try await transitions.compactMap { $0 }
            .nextValue(timeout: defaultTimeout)
        XCTAssertEqual(target.id, .error)
        XCTAssertTrue(
            (target as? WebRTCCoordinator.StateMachine.Stage.ErrorStage)?
                .error is CancellationError
        )
        XCTAssertEqual(
            mockCoordinatorStack.webRTCAuthenticator.timesCalled(.waitForAuthentication),
            0
        )
        XCTAssertNil(subject.context.initialJoinCallResponse)
        XCTAssertNil(subject.context.sfuFullObserver)
        let sfuAdapter = await mockCoordinatorStack.coordinator.stateAdapter.sfuAdapter
        XCTAssertNil(sfuAdapter)
    }

    func test_willTransitionAway_completingAuthentication_discardsResponse() async throws {
        let subject = try XCTUnwrap(subject)
        let transitions = CurrentValueSubject<WebRTCCoordinator.StateMachine.Stage?, Never>(nil)
        subject.context.coordinator = mockCoordinatorStack.coordinator
        subject.context.authenticator = mockCoordinatorStack.webRTCAuthenticator
        mockCoordinatorStack.webRTCAuthenticator.stub(
            for: .authenticate,
            with: Result<(SFUAdapter, JoinCallResponse), Error>
                .success((mockCoordinatorStack.sfuStack.adapter, .dummy()))
        )
        await mockCoordinatorStack.clientEventReporter.setCompleteStageHandler { [weak subject] in
            subject?.willTransitionAway()
        }
        subject.transition = { transitions.send($0) }

        _ = subject.transition(from: .idle(subject.context))

        let target = try await transitions.compactMap { $0 }
            .nextValue(timeout: defaultTimeout)
        XCTAssertTrue(
            (target as? WebRTCCoordinator.StateMachine.Stage.ErrorStage)?
                .error is CancellationError
        )
        XCTAssertNil(subject.context.initialJoinCallResponse)
        XCTAssertNil(subject.context.sfuFullObserver)
        XCTAssertEqual(
            mockCoordinatorStack.webRTCAuthenticator.timesCalled(.waitForAuthentication),
            0
        )
    }

    func test_transition_fromIdleWithoutCoordinator_transitionsToError() async throws {
        try await assertTransition(
            from: .idle,
            expectedTarget: .error,
            subject: subject
        ) { target in
            let errorStage = try XCTUnwrap(target as? WebRTCCoordinator.StateMachine.Stage.ErrorStage)
            XCTAssertNotNil(errorStage.error as? ClientError)
        }
    }

    func test_transition_fromIdle_doesNotUpdateSession() async throws {
        _ = mockCoordinatorStack.coordinator
        let expectedSessionId = try await mockCoordinatorStack
            .coordinator
            .stateAdapter
            .$sessionID
            .filter { !$0.isEmpty }
            .nextValue()
        subject.context.coordinator = mockCoordinatorStack.coordinator

        try await assertTransition(
            from: .idle,
            expectedTarget: .error,
            subject: subject
        ) { [mockCoordinatorStack] _ in
            let actual = await mockCoordinatorStack?.coordinator.stateAdapter.sessionID
            XCTAssertEqual(actual, expectedSessionId)
        }
    }

    func test_transition_fromIdle_withHLSPlaybackEnabled_declaresPlaybackCapabilities() async throws {
        subject = .connecting(
            .init(),
            create: true,
            options: nil,
            ring: true,
            notify: false,
            enableHLSPlayback: true
        )
        subject.context.coordinator = mockCoordinatorStack.coordinator
        subject.context.authenticator = mockCoordinatorStack.webRTCAuthenticator

        try await assertTransition(
            from: .idle,
            expectedTarget: .error,
            subject: subject
        ) { [mockCoordinatorStack] _ in
            XCTAssertEqual(
                mockCoordinatorStack?.webRTCAuthenticator.declaredPlaybackCapabilities,
                [true]
            )
        }
    }

    func test_transition_fromIdle_byDefault_doesNotDeclarePlaybackCapabilities() async throws {
        subject.context.coordinator = mockCoordinatorStack.coordinator
        subject.context.authenticator = mockCoordinatorStack.webRTCAuthenticator

        try await assertTransition(
            from: .idle,
            expectedTarget: .error,
            subject: subject
        ) { [mockCoordinatorStack] _ in
            XCTAssertEqual(
                mockCoordinatorStack?.webRTCAuthenticator.declaredPlaybackCapabilities,
                [false]
            )
        }
    }

    func test_transition_fromIdleAuthenticationFailsCreateFalse_transitionsToDisconnectedWithExpectedInput() async throws {
        subject.context.coordinator = mockCoordinatorStack.coordinator
        subject.context.authenticator = mockCoordinatorStack.webRTCAuthenticator
        let options = CreateCallOptions(team: .unique)

        try await assertTransition(
            from: .idle,
            expectedTarget: .error,
            subject: .connecting(
                subject.context,
                create: false,
                options: options,
                ring: true,
                notify: true
            )
        ) { [mockCoordinatorStack] target in
            let callType = (
                coordinator: WebRTCCoordinator,
                currentSFU: String?,
                migratingFromList: [String]?,
                create: Bool,
                ring: Bool,
                notify: Bool,
                options: CreateCallOptions?,
                declaresPlaybackCapabilities: Bool
            ).self
            let input = try XCTUnwrap(
                mockCoordinatorStack?.webRTCAuthenticator.recordedInputPayload(
                    callType,
                    for: .authenticate
                )?.first
            )
            XCTAssertTrue(input.coordinator === mockCoordinatorStack?.coordinator)
            XCTAssertNil(input.currentSFU)
            XCTAssertNil(input.migratingFromList)
            XCTAssertFalse(input.create)
            XCTAssertTrue(input.ring)
            XCTAssertTrue(input.notify)
            XCTAssertEqual(input.options?.team, options.team)
            XCTAssertTrue((target as? WebRTCCoordinator.StateMachine.Stage.ErrorStage)?.error is ClientError)
        }
    }

    func test_transition_fromIdleAuthenticationFails_transitionsToDisconnectedWithExpectedInput() async throws {
        subject.context.coordinator = mockCoordinatorStack.coordinator
        subject.context.authenticator = mockCoordinatorStack.webRTCAuthenticator
        let options = CreateCallOptions(team: .unique)

        try await assertTransition(
            from: .idle,
            expectedTarget: .error,
            subject: .connecting(
                subject.context,
                create: true,
                options: options,
                ring: true,
                notify: true
            )
        ) { [mockCoordinatorStack] target in
            let callType = (
                coordinator: WebRTCCoordinator,
                currentSFU: String?,
                migratingFromList: [String]?,
                create: Bool,
                ring: Bool,
                notify: Bool,
                options: CreateCallOptions?,
                declaresPlaybackCapabilities: Bool
            ).self
            let input = try XCTUnwrap(
                mockCoordinatorStack?.webRTCAuthenticator.recordedInputPayload(
                    callType,
                    for: .authenticate
                )?.first
            )
            XCTAssertTrue(input.coordinator === mockCoordinatorStack?.coordinator)
            XCTAssertNil(input.currentSFU)
            XCTAssertNil(input.migratingFromList)
            XCTAssertTrue(input.create)
            XCTAssertTrue(input.ring)
            XCTAssertTrue(input.notify)
            XCTAssertEqual(input.options?.team, options.team)
            XCTAssertTrue((target as? WebRTCCoordinator.StateMachine.Stage.ErrorStage)?.error is ClientError)
        }
    }

    func test_transition_fromIdleHLSGrant_transitionsToHLSPlaybackWithoutConnectingToSFU() async throws {
        let response = JoinCallResponse.dummyHLSGrant()
        _ = prepareAudioStore()
        subject.context.coordinator = mockCoordinatorStack.coordinator
        subject.context.authenticator = mockCoordinatorStack.webRTCAuthenticator
        mockCoordinatorStack.webRTCAuthenticator.stub(
            for: .authenticate,
            with: Result<(SFUAdapter?, JoinCallResponse), Error>.success((nil, response))
        )

        try await assertTransition(
            from: .idle,
            expectedTarget: .hlsPlayback,
            subject: subject
        ) { [mockCoordinatorStack] target in
            XCTAssertEqual(target.context.initialJoinCallResponse, response)
            XCTAssertNil(target.context.sfuFullObserver)
            XCTAssertEqual(target.context.currentSFU, "")
            XCTAssertEqual(
                mockCoordinatorStack?.webRTCAuthenticator.timesCalled(.waitForAuthentication),
                0
            )
            let sfuAdapter = await mockCoordinatorStack?.coordinator.stateAdapter.sfuAdapter
            XCTAssertNil(sfuAdapter)
        }
    }

    func test_transition_fromIdleHLSGrant_configuresTheHLSAudioSession() async throws {
        let mockAudioStore = prepareAudioStore()
        subject.context.coordinator = mockCoordinatorStack.coordinator
        subject.context.authenticator = mockCoordinatorStack.webRTCAuthenticator
        mockCoordinatorStack.webRTCAuthenticator.stub(
            for: .authenticate,
            with: Result<(SFUAdapter?, JoinCallResponse), Error>
                .success((nil, .dummyHLSGrant()))
        )

        try await assertTransition(
            from: .idle,
            expectedTarget: .hlsPlayback,
            subject: subject
        ) { [mockCoordinatorStack] _ in
            let identifier = await mockCoordinatorStack?.coordinator.stateAdapter.hlsAudioSession.identifier
            let state = mockAudioStore.audioStore.state
            XCTAssertEqual(state.audioSessionConfiguration.category, .playback)
            XCTAssertEqual(state.activeSessionIdentifier, identifier)
        }
    }

    func test_transition_fromIdleHLSGrant_callKitSource_configuresTheHLSAudioSession() async throws {
        let mockAudioStore = prepareAudioStore()
        subject.context.coordinator = mockCoordinatorStack.coordinator
        subject.context.authenticator = mockCoordinatorStack.webRTCAuthenticator
        subject.context.joinSource = .callKit(.init {})
        mockCoordinatorStack.webRTCAuthenticator.stub(
            for: .authenticate,
            with: Result<(SFUAdapter?, JoinCallResponse), Error>
                .success((nil, .dummyHLSGrant()))
        )

        try await assertTransition(
            from: .idle,
            expectedTarget: .hlsPlayback,
            subject: subject
        ) { [mockCoordinatorStack] _ in
            let identifier = await mockCoordinatorStack?.coordinator.stateAdapter.hlsAudioSession.identifier
            let state = mockAudioStore.audioStore.state
            XCTAssertEqual(state.audioSessionConfiguration.category, .playback)
            XCTAssertEqual(state.activeSessionIdentifier, identifier)
        }
    }

    func test_transition_fromIdleSFUGrant_doesNotConfigureTheHLSAudioSession() async throws {
        let mockAudioStore = prepareAudioStore()
        subject.context.coordinator = mockCoordinatorStack.coordinator
        subject.context.authenticator = mockCoordinatorStack.webRTCAuthenticator
        mockCoordinatorStack.webRTCAuthenticator.stub(
            for: .authenticate,
            with: Result<(SFUAdapter, JoinCallResponse), Error>
                .success((mockCoordinatorStack.sfuStack.adapter, .dummy()))
        )
        mockCoordinatorStack.webRTCAuthenticator.stub(
            for: .waitForAuthentication,
            with: Result<Void, Error>.success(())
        )

        try await assertTransition(
            from: .idle,
            expectedTarget: .connected,
            subject: subject
        ) { [mockCoordinatorStack] _ in
            let identifier = await mockCoordinatorStack?.coordinator.stateAdapter.hlsAudioSession.identifier
            let state = mockAudioStore.audioStore.state
            XCTAssertNotEqual(state.audioSessionConfiguration.category, .playback)
            XCTAssertNotEqual(state.activeSessionIdentifier, identifier)
        }
    }

    func test_transition_fromIdleSFUConnectFails_transitionsToDisconnected() async throws {
        subject.context.coordinator = mockCoordinatorStack.coordinator
        subject.context.authenticator = mockCoordinatorStack.webRTCAuthenticator
        mockCoordinatorStack.webRTCAuthenticator.stub(
            for: .authenticate,
            with: Result<(SFUAdapter, JoinCallResponse), Error>
                .success((mockCoordinatorStack.sfuStack.adapter, .dummy()))
        )

        try await assertTransition(
            from: .idle,
            expectedTarget: .error,
            subject: subject
        ) { [mockCoordinatorStack] target in
            let input = try XCTUnwrap(
                mockCoordinatorStack?
                    .webRTCAuthenticator
                    .recordedInputPayload(SFUAdapter.self, for: .waitForAuthentication)?
                    .first
            )
            XCTAssertTrue(input === mockCoordinatorStack?.sfuStack.adapter)
            XCTAssertTrue((target as? WebRTCCoordinator.StateMachine.Stage.ErrorStage)?.error is ClientError)
        }
    }

    func test_transition_fromIdleSFUConnectedAndStateAdapterUpdated_transitionsToConnected() async throws {
        subject.context.coordinator = mockCoordinatorStack.coordinator
        subject.context.authenticator = mockCoordinatorStack.webRTCAuthenticator
        mockCoordinatorStack.webRTCAuthenticator.stub(
            for: .authenticate,
            with: Result<(SFUAdapter, JoinCallResponse), Error>
                .success((mockCoordinatorStack.sfuStack.adapter, .dummy()))
        )
        mockCoordinatorStack.webRTCAuthenticator.stub(
            for: .waitForAuthentication,
            with: Result<Void, Error>.success(())
        )

        try await assertTransition(
            from: .idle,
            expectedTarget: .connected,
            subject: subject
        ) { [mockCoordinatorStack] _ in
            let stateAdapter = try XCTUnwrap(mockCoordinatorStack?.coordinator.stateAdapter)
            let sfuAdapter = await stateAdapter.sfuAdapter
            XCTAssertTrue(sfuAdapter === mockCoordinatorStack?.sfuStack.adapter)
        }
    }

    func test_transition_fromIdleSFUConnectedContextWasUpdated_transitionsToConnected() async throws {
        subject.context.coordinator = mockCoordinatorStack.coordinator
        subject.context.authenticator = mockCoordinatorStack.webRTCAuthenticator
        mockCoordinatorStack.webRTCAuthenticator.stub(
            for: .authenticate,
            with: Result<
                (SFUAdapter, JoinCallResponse),
                Error
            >
            .success(
                (
                    mockCoordinatorStack.sfuStack.adapter,
                    .dummy(credentials: .dummy(server: .dummy(edgeName: "test-sfu")))
                )
            )
        )
        mockCoordinatorStack.webRTCAuthenticator.stub(
            for: .waitForAuthentication,
            with: Result<Void, Error>.success(())
        )

        try await assertTransition(
            from: .idle,
            expectedTarget: .connected,
            subject: subject
        ) { target in
            XCTAssertEqual(target.context.currentSFU, "test-sfu")
        }
    }

    func test_transition_fromIdle_successfulAuthenticationCreatesSFUFullObserver() async throws {
        subject.context.coordinator = mockCoordinatorStack.coordinator
        subject.context.authenticator = mockCoordinatorStack.webRTCAuthenticator
        mockCoordinatorStack.webRTCAuthenticator.stub(
            for: .authenticate,
            with: Result<(SFUAdapter, JoinCallResponse), Error>
                .success((mockCoordinatorStack.sfuStack.adapter, .dummy()))
        )
        mockCoordinatorStack.webRTCAuthenticator.stub(
            for: .waitForAuthentication,
            with: Result<Void, Error>.success(())
        )

        try await assertTransition(
            from: .idle,
            expectedTarget: .connected,
            subject: subject
        ) { target in
            XCTAssertEqual(
                target.context.sfuFullObserver?.hostname,
                self.mockCoordinatorStack.sfuStack.adapter.hostname
            )
        }
    }

    func test_transition_fromIdle_successfulAuthenticationStoresInitialJoinCallResponse() async throws {
        let expectedJoinResponse = JoinCallResponse.dummy(call: .dummy(cid: "test-cid"))
        subject.context.coordinator = mockCoordinatorStack.coordinator
        subject.context.authenticator = mockCoordinatorStack.webRTCAuthenticator
        mockCoordinatorStack.webRTCAuthenticator.stub(
            for: .authenticate,
            with: Result<
                (SFUAdapter, JoinCallResponse),
                Error
            >
            .success(
                (
                    mockCoordinatorStack.sfuStack.adapter,
                    expectedJoinResponse
                )
            )
        )
        mockCoordinatorStack.webRTCAuthenticator.stub(
            for: .waitForAuthentication,
            with: Result<Void, Error>.success(())
        )

        try await assertTransition(
            from: .idle,
            expectedTarget: .connected,
            subject: subject
        ) { target in
            XCTAssertEqual(target.context.initialJoinCallResponse?.call.cid, expectedJoinResponse.call.cid)
        }
    }

    // MARK: - transition from `.rejoining`

    func test_transition_fromRejoiningWithoutCoordinator_transitionsToDisconnected() async throws {
        try await assertTransition(
            from: .rejoining,
            expectedTarget: .disconnected,
            subject: subject
        ) { target in
            XCTAssertNotNil(target.context.flowError as? ClientError)
        }
    }

    func test_transition_fromRejoining_updatesSession() async throws {
        subject.context.coordinator = mockCoordinatorStack.coordinator
        let expectedSessionId = await mockCoordinatorStack
            .coordinator
            .stateAdapter
            .sessionID

        try await assertTransition(
            from: .rejoining,
            expectedTarget: .disconnected,
            subject: subject
        ) { [mockCoordinatorStack] _ in
            let actual = await mockCoordinatorStack?.coordinator.stateAdapter.sessionID
            XCTAssertNotEqual(actual, expectedSessionId)
        }
    }

    func test_transition_fromRejoiningAuthenticationFails_transitionsToDisconnectedWithExpectedInput() async throws {
        subject.context.coordinator = mockCoordinatorStack.coordinator
        subject.context.authenticator = mockCoordinatorStack.webRTCAuthenticator
        let options = CreateCallOptions(team: .unique)
        try await assertTransition(
            from: .rejoining,
            expectedTarget: .disconnected,
            subject: .connecting(
                subject.context,
                create: true,
                options: options,
                ring: true,
                notify: true
            )
        ) { [mockCoordinatorStack] target in
            let callType = (
                coordinator: WebRTCCoordinator,
                currentSFU: String?,
                migratingFromList: [String]?,
                create: Bool,
                ring: Bool,
                notify: Bool,
                options: CreateCallOptions?,
                declaresPlaybackCapabilities: Bool
            ).self
            let input = try XCTUnwrap(
                mockCoordinatorStack?.webRTCAuthenticator.recordedInputPayload(
                    callType,
                    for: .authenticate
                )?.first
            )
            XCTAssertTrue(input.coordinator === mockCoordinatorStack?.coordinator)
            XCTAssertNil(input.currentSFU)
            XCTAssertNil(input.migratingFromList)
            XCTAssertFalse(input.create)
            XCTAssertFalse(input.ring)
            XCTAssertFalse(input.notify)
            XCTAssertEqual(input.options?.team, options.team)
            XCTAssertTrue(target.context.flowError is ClientError)
        }
    }

    func test_transition_fromRejoiningWithHighScaleHint_forwardsReceivedOptions() async throws {
        subject.context.coordinator = mockCoordinatorStack.coordinator
        subject.context.authenticator = mockCoordinatorStack.webRTCAuthenticator
        let options = CreateCallOptions(
            team: .unique,
            highScaleLivestreamPublisherHint: true
        )

        try await assertTransition(
            from: .rejoining,
            expectedTarget: .disconnected,
            subject: .connecting(
                subject.context,
                create: true,
                options: options,
                ring: true,
                notify: true
            )
        ) { [mockCoordinatorStack] _ in
            let callType = (
                coordinator: WebRTCCoordinator,
                currentSFU: String?,
                migratingFromList: [String]?,
                create: Bool,
                ring: Bool,
                notify: Bool,
                options: CreateCallOptions?,
                declaresPlaybackCapabilities: Bool
            ).self
            let input = try XCTUnwrap(
                mockCoordinatorStack?.webRTCAuthenticator.recordedInputPayload(
                    callType,
                    for: .authenticate
                )?.first
            )
            XCTAssertFalse(input.create)
            XCTAssertFalse(input.ring)
            XCTAssertFalse(input.notify)
            XCTAssertEqual(input.options?.team, options.team)
            XCTAssertEqual(input.options?.highScaleLivestreamPublisherHint, true)
        }
    }

    func test_transition_fromRejoining_doesNotDeclarePlaybackCapabilities() async throws {
        subject = .connecting(
            .init(),
            create: true,
            options: nil,
            ring: true,
            notify: false,
            enableHLSPlayback: true
        )
        subject.context.coordinator = mockCoordinatorStack.coordinator
        subject.context.authenticator = mockCoordinatorStack.webRTCAuthenticator

        try await assertTransition(
            from: .rejoining,
            expectedTarget: .disconnected,
            subject: subject
        ) { [mockCoordinatorStack] _ in
            XCTAssertEqual(
                mockCoordinatorStack?.webRTCAuthenticator.declaredPlaybackCapabilities,
                [false]
            )
        }
    }

    func test_transition_fromRejoiningSFUConnectFails_transitionsToDisconnected() async throws {
        subject.context.coordinator = mockCoordinatorStack.coordinator
        subject.context.authenticator = mockCoordinatorStack.webRTCAuthenticator
        mockCoordinatorStack.webRTCAuthenticator.stub(
            for: .authenticate,
            with: Result<(SFUAdapter, JoinCallResponse), Error>
                .success((mockCoordinatorStack.sfuStack.adapter, .dummy()))
        )

        try await assertTransition(
            from: .rejoining,
            expectedTarget: .disconnected,
            subject: subject
        ) { [mockCoordinatorStack] target in
            let input = try XCTUnwrap(
                mockCoordinatorStack?
                    .webRTCAuthenticator
                    .recordedInputPayload(SFUAdapter.self, for: .waitForAuthentication)?
                    .first
            )
            XCTAssertTrue(input === mockCoordinatorStack?.sfuStack.adapter)
            XCTAssertTrue(target.context.flowError is ClientError)
        }
    }

    func test_transition_fromRejoiningSFUConnectedAndStateAdapterUpdated_transitionsToConnected() async throws {
        subject.context.coordinator = mockCoordinatorStack.coordinator
        subject.context.authenticator = mockCoordinatorStack.webRTCAuthenticator
        mockCoordinatorStack.webRTCAuthenticator.stub(
            for: .authenticate,
            with: Result<(SFUAdapter, JoinCallResponse), Error>
                .success((mockCoordinatorStack.sfuStack.adapter, .dummy()))
        )
        mockCoordinatorStack.webRTCAuthenticator.stub(
            for: .waitForAuthentication,
            with: Result<Void, Error>.success(())
        )

        try await assertTransition(
            from: .rejoining,
            expectedTarget: .connected,
            subject: subject
        ) { [mockCoordinatorStack] _ in
            let stateAdapter = try XCTUnwrap(mockCoordinatorStack?.coordinator.stateAdapter)
            let sfuAdapter = await stateAdapter.sfuAdapter
            XCTAssertTrue(sfuAdapter === mockCoordinatorStack?.sfuStack.adapter)
        }
    }

    func test_transition_fromRejoiningSFUConnectedContextWasUpdated_transitionsToConnected() async throws {
        subject.context.coordinator = mockCoordinatorStack.coordinator
        subject.context.authenticator = mockCoordinatorStack.webRTCAuthenticator
        mockCoordinatorStack.webRTCAuthenticator.stub(
            for: .authenticate,
            with: Result<
                (SFUAdapter, JoinCallResponse),
                Error
            >
            .success(
                (
                    mockCoordinatorStack.sfuStack.adapter,
                    .dummy(credentials: .dummy(server: .dummy(edgeName: "test-sfu")))
                )
            )
        )
        mockCoordinatorStack.webRTCAuthenticator.stub(
            for: .waitForAuthentication,
            with: Result<Void, Error>.success(())
        )

        try await assertTransition(
            from: .rejoining,
            expectedTarget: .connected,
            subject: subject
        ) { target in
            XCTAssertEqual(target.context.currentSFU, "test-sfu")
        }
    }

    // MARK: - Private helpers

    /// Replaces the shared audio store for the test and restores it after.
    private func prepareAudioStore() -> MockRTCAudioStore {
        let mockAudioStore = MockRTCAudioStore()
        mockAudioStore.makeShared()
        addTeardownBlock {
            await self.mockCoordinatorStack.coordinator.stateAdapter.cleanUp()
            try await mockAudioStore.dismantle()
        }
        return mockAudioStore
    }

    private func assertTransition(
        from: WebRTCCoordinator.StateMachine.Stage.ID,
        expectedTarget: WebRTCCoordinator.StateMachine.Stage.ID,
        subject: WebRTCCoordinator.StateMachine.Stage,
        validator: @escaping @Sendable (WebRTCCoordinator.StateMachine.Stage) async throws -> Void,
        file: StaticString = #file,
        line: UInt = #line
    ) async throws {
        let transitionExpectation =
            expectation(description: "Stage id:\(subject.id) is expected to transition to id:\(expectedTarget).")
        subject.transition = { [validator] target in
            guard target.id == expectedTarget else {
                return
            }
            Task {
                do {
                    try await validator(target)
                    transitionExpectation.fulfill()
                } catch {
                    XCTFail(file: file, line: line)
                }
            }
        }
        _ = subject.transition(from: .init(id: from, context: subject.context))

        await fulfillment(of: [transitionExpectation], timeout: defaultTimeout)
    }
}

private final class AuthenticationGate: @unchecked Sendable {
    @Atomic private var continuation: CheckedContinuation<Void, Never>?

    func wait(onStarted: @Sendable () -> Void) async {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            onStarted()
        }
    }

    func resume() {
        continuation?.resume()
        continuation = nil
    }
}
