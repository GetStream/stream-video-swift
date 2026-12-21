//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import CallKit
import Foundation
import StreamCore
@testable import StreamVideo
@preconcurrency import XCTest

final class CallKitServiceTests: XCTestCase, @unchecked Sendable {

    private var completionError: Error?
    private lazy var subject: CallKitService! = .init()
    private lazy var uuidFactory: MockUUIDFactory! = .init()
    private lazy var callController: MockCXCallController! = .init()
    private lazy var callProvider: MockCXProvider! = .init()
    private lazy var mockApplicationStateAdapter: MockAppStateAdapter! = .init()
    private lazy var user: User! = .init(id: "test")
    private lazy var cid: String! = "default:\(callId)"
    private var callId: String = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10))
    private var localizedCallerName: String! = "Test Caller"
    private var callerId: String! = "test@example.com"
    private var mockAudioStore: MockRTCAudioStore! = .init()
    private lazy var mockPermissions: MockPermissionsStore! = .init()
    private lazy var mockedStreamVideo: MockStreamVideo! = MockStreamVideo(
        stubbedProperty: [
            MockStreamVideo.propertyKey(for: \.state): MockStreamVideo.State(user: user)
        ],
        user: user
    )
    private lazy var defaultGetCallResponse: GetCallResponse! = .dummy(
        call: .dummy(
            cid: cid,
            id: callId,
            settings: .dummy(ring: .dummy(autoCancelTimeoutMs: 10 * 1000)),
            type: .default
        )
    )

    override func setUp() {
        super.setUp()
        _ = mockPermissions
        _ = mockedStreamVideo
        InjectedValues[\.uuidFactory] = uuidFactory
        mockAudioStore.makeShared()
        mockApplicationStateAdapter.makeShared()
        subject.callController = callController
        subject.callProvider = callProvider
        callProvider.setDelegate(subject, queue: nil)
    }

    override func tearDown() async throws {
        // Restore the process-global UUID factory. Tests set a fixed
        // `getResult` on the mock; leaving it injected makes every SDK
        // `Task(disposableBag:)`/`sinkTask` share one identifier, so tasks
        // cancel each other and real joins in the same process time out.
        defer { InjectedValues[\.uuidFactory] = StreamUUIDFactory() }
        subject = nil
        mockApplicationStateAdapter.dismante()
        mockPermissions.dismantle()
        // Restore the process-global audio store. Leaving the mock shared
        // poisons every subsequent real join in the same xctest process
        // (joins stall waiting on the stale store and time out).
        try await mockAudioStore.dismantle()
        uuidFactory = nil
        callController = nil
        callProvider = nil
        user = nil
        cid = nil
        mockedStreamVideo = nil
        localizedCallerName = nil
        callerId = nil
        mockAudioStore = nil
        completionError = nil
        try await super.tearDown()
    }

    // MARK: - participantAutoLeavePolicy

    func test_participantAutoLeavePolicy_hasExpectedDefaultValue() {
        XCTAssertTrue(subject.participantAutoLeavePolicy is LastParticipantAutoLeavePolicy)
    }

    // MARK: - reportIncomingCall

    @MainActor
    func test_reportIncomingCall_getReturnsLocalAccept_keepsAnsweredCall_() async throws {
        try await assertIncomingReportDoesNotEndAnsweredCall(acceptedByCurrentUser: true)
    }

    @MainActor
    func test_reportIncomingCall_getReturnsRingingState_doesNotRestartRinging_() async throws {
        try await assertIncomingReportDoesNotEndAnsweredCall(acceptedByCurrentUser: false)
    }

    @MainActor
    func test_reportIncomingCall_getFailsAfterAnswer_keepsAnsweredCall_() async throws {
        try await assertIncomingReportDoesNotEndAnsweredCall(getFails: true)
    }

    @MainActor
    func test_reportIncomingCall_duplicateBeforeAnswer_keepsOneEntry_() async throws {
        try await assertIncomingReportDoesNotEndAnsweredCall(duplicateBeforeAnswer: true)
    }

    @MainActor
    func test_reportIncomingCall_duplicateAfterAnswer_keepsOneEntry_() async throws {
        try await assertIncomingReportDoesNotEndAnsweredCall(duplicateAfterAnswer: true)
    }

    @MainActor
    func test_reportIncomingCall_hasVideoTrue_callUpdateWasConfiguredCorrectly() throws {
        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: true
        ) { _ in }

        let invocation = try XCTUnwrap(callProvider.invocations.first)

        switch invocation {
        case let .reportNewIncomingCall(_, update, _):
            XCTAssertTrue(update.hasVideo)
        default:
            XCTFail()
        }
    }

    @MainActor
    func test_reportIncomingCall_hasVideoFalse_callUpdateWasConfiguredCorrectly() throws {
        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }

        let invocation = try XCTUnwrap(callProvider.invocations.first)

        switch invocation {
        case let .reportNewIncomingCall(_, update, _):
            XCTAssertFalse(update.hasVideo)
        default:
            XCTFail()
        }
    }

    @MainActor
    func test_reportIncomingCall_withIconTemplateImageData_callUpdateWasConfiguredCorrectly() throws {
        subject = .init()
        let expectedData = String.unique.data(using: .utf8)
        subject.iconTemplateImageData = expectedData

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }

        XCTAssertEqual(subject.callProvider.configuration.iconTemplateImageData, expectedData)
    }

    @MainActor
    func test_reportIncomingCall_withoutIconTemplateImageData_callUpdateWasConfiguredCorrectly() throws {
        subject = .init()

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }

        XCTAssertNil(subject.callProvider.configuration.iconTemplateImageData)
    }

    @MainActor
    func test_reportIncomingCall_withIncludesCallsInRecents_callUpdateWasConfiguredCorrectly() throws {
        subject = .init()

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }

        XCTAssertTrue(subject.callProvider.configuration.includesCallsInRecents)
    }

    @MainActor
    func test_reportIncomingCall_withoutIncludesCallsInRecents_callUpdateWasConfiguredCorrectly() throws {
        subject = .init()
        subject.includesCallsInRecents = false

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }

        XCTAssertFalse(subject.callProvider.configuration.includesCallsInRecents)
    }

    @MainActor
    func test_reportIncomingCall_callProviderWasCalledWithExpectedValues() {
        // Given
        let expectation = self.expectation(description: "Report Incoming Call")

        // When
        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { error in
            self.completionError = error
            expectation.fulfill()
        }

        // Then
        waitForExpectations(timeout: defaultTimeout, handler: nil)
        XCTAssertNil(completionError)

        guard case let .reportNewIncomingCall(_, update, _) = callProvider.invocations.last else {
            return XCTFail()
        }

        XCTAssertEqual(update.localizedCallerName, localizedCallerName)
        XCTAssertEqual(update.remoteHandle?.value, callerId)
    }

    func test_reportIncomingCall_streamVideoIsNil_noCallWasCreatedAndNoActionIsBeingPerformed() async throws {
        try await assertWithoutRequestTransaction {
            subject.reportIncomingCall(
                cid,
                localizedCallerName: localizedCallerName,
                callerId: callerId,
                hasVideo: false
            ) { _ in }
        }
    }

    @MainActor
    func test_reportIncomingCall_streamVideoDisconnectedAndThrowsError_callWasEnded() async throws {
        struct ConnectionError: Error {}
        stubConnectionState(to: .disconnected(error: nil))
        mockedStreamVideo.stub(for: .connect, with: ConnectionError())
        let call = stubCall(response: defaultGetCallResponse)
        subject.streamVideo = mockedStreamVideo

        try await assertRequestTransaction(CXEndCallAction.self) {
            subject.reportIncomingCall(
                cid,
                localizedCallerName: localizedCallerName,
                callerId: callerId,
                hasVideo: false
            ) { _ in }
        }

        await fulfillment { call.timesCalled(.reject) == 1 }

        let reason = try XCTUnwrap(
            call.recordedInputPayload(String.self, for: .reject)?.first
        )
        XCTAssertEqual(
            reason,
            StreamRejectionReasonProvider.HandledCallReason.reportCallFailed.rawValue
        )
    }

    func test_reportIncomingCall_streamVideoReconnectsAndCallIsAccepted_callWasEnded() async throws {
        stubConnectionState(to: .disconnected(error: nil))

        try await assertCallWasHandled(
            wasAccepted: true,
            expectedLeaveReason: "user-responded-elsewhere"
        )
    }

    func test_reportIncomingCall_streamVideoReconnectsAndCallIsRejected_callWasEnded() async throws {
        stubConnectionState(to: .disconnected(error: nil))

        try await assertCallWasHandled(
            wasRejected: true,
            expectedLeaveReason: "user-responded-elsewhere"
        )
    }

    func test_reportIncomingCall_streamVideoReconnectsAndCallIsMissed_callWasEnded() async throws {
        stubConnectionState(to: .disconnected(error: nil))

        try await assertCallWasHandled(
            wasMissed: true,
            expectedLeaveReason: "user-responded-elsewhere"
        )
    }

    func test_reportIncomingCall_streamVideoReconnectsAndCreatorRejects_callWasEnded() async throws {
        stubConnectionState(to: .disconnected(error: nil))

        try await assertCallWasHandled(
            wasRejectedByCreator: true,
            expectedLeaveReason: StreamRejectionReasonProvider
                .HandledCallReason
                .creatorRejected
                .rawValue
        )
    }

    func test_reportIncomingCall_streamVideoReconnectsAndCreatorRejectsAfterAnotherParticipantAccepted_callWasNotEnded(
    ) async throws {
        stubConnectionState(to: .disconnected(error: nil))

        try await assertCreatorRejectionDoesNotEndCallWhenAnotherParticipantAccepted()
    }

    func test_reportIncomingCall_streamVideoReconnectsAndAllOtherParticipantsReject_callWasEnded() async throws {
        stubConnectionState(to: .disconnected(error: nil))

        try await assertCallWasHandled(
            otherParticipantIds: ["participant-1", "participant-2"],
            wereAllOtherParticipantsRejected: true,
            expectedLeaveReason: StreamRejectionReasonProvider
                .HandledCallReason
                .allOtherParticipantsRejected
                .rawValue
        )
    }

    func test_reportIncomingCall_streamVideoReconnectsAndCallHasEndedElsewhere_callWasEnded() async throws {
        stubConnectionState(to: .disconnected(error: nil))

        try await assertCallWasHandled(
            endedAt: .init(),
            expectedLeaveReason: "call-has-ended"
        )
    }

    func test_reportIncomingCall_streamVideoReconnectsCallerDidNotReject_callWasNotEnded() async throws {
        stubConnectionState(to: .disconnected(error: nil))
        await stubCall(
            response: .dummy(
                call: .dummy(
                    session: .dummy(
                        acceptedBy: [:],
                        rejectedBy: [:]
                    ),
                    settings: .dummy(ring: .dummy(autoCancelTimeoutMs: 10 * 1000))
                ),
                members: [.dummy(userId: user.id)]
            )
        )
        subject.streamVideo = mockedStreamVideo

        try await assertNotRequestTransaction(CXEndCallAction.self) {
            subject.reportIncomingCall(
                cid,
                localizedCallerName: localizedCallerName,
                callerId: callerId,
                hasVideo: false
            ) { _ in }
        }
    }

    func test_reportIncomingCall_streamVideoConnectedAndCallIsAccepted_callWasEnded() async throws {
        stubConnectionState(to: .connected)

        try await assertCallWasHandled(
            wasAccepted: true,
            expectedLeaveReason: "user-responded-elsewhere"
        )
    }

    func test_reportIncomingCall_streamVideoConnectedAndCallIsRejected_callWasEnded() async throws {
        stubConnectionState(to: .connected)

        try await assertCallWasHandled(
            wasRejected: true,
            expectedLeaveReason: "user-responded-elsewhere"
        )
    }

    func test_reportIncomingCall_streamVideoConnectedAndCallIsMissed_callWasEnded() async throws {
        stubConnectionState(to: .connected)

        try await assertCallWasHandled(
            wasMissed: true,
            expectedLeaveReason: "user-responded-elsewhere"
        )
    }

    func test_reportIncomingCall_streamVideoConnectedAndCreatorRejects_callWasEnded() async throws {
        stubConnectionState(to: .connected)

        try await assertCallWasHandled(
            wasRejectedByCreator: true,
            expectedLeaveReason: StreamRejectionReasonProvider
                .HandledCallReason
                .creatorRejected
                .rawValue
        )
    }

    func test_reportIncomingCall_streamVideoConnectedAndCreatorRejectsAfterAnotherParticipantAccepted_callWasNotEnded(
    ) async throws {
        stubConnectionState(to: .connected)

        try await assertCreatorRejectionDoesNotEndCallWhenAnotherParticipantAccepted()
    }

    func test_reportIncomingCall_streamVideoConnectedAndAllOtherParticipantsReject_callWasEnded() async throws {
        stubConnectionState(to: .connected)

        try await assertCallWasHandled(
            otherParticipantIds: ["participant-1", "participant-2"],
            wereAllOtherParticipantsRejected: true,
            expectedLeaveReason: StreamRejectionReasonProvider
                .HandledCallReason
                .allOtherParticipantsRejected
                .rawValue
        )
    }

    func test_reportIncomingCall_streamVideoConnectedAndOnlySomeOtherParticipantsReject_callWasNotEnded() async throws {
        stubConnectionState(to: .connected)

        let creatorId = "creator"
        await stubCall(
            response: .dummy(
                call: .dummy(
                    createdBy: .dummy(id: creatorId),
                    session: .dummy(rejectedBy: ["participant-1": Date()]),
                    settings: .dummy(ring: .dummy(autoCancelTimeoutMs: 10 * 1000))
                ),
                members: [
                    .dummy(userId: creatorId),
                    .dummy(userId: "participant-1"),
                    .dummy(userId: "participant-2"),
                    .dummy(userId: user.id)
                ]
            )
        )
        subject.streamVideo = mockedStreamVideo

        try await assertNotRequestTransaction(CXEndCallAction.self) {
            subject.reportIncomingCall(
                cid,
                localizedCallerName: localizedCallerName,
                callerId: callerId,
                hasVideo: false
            ) { _ in }
        }
    }

    func test_reportIncomingCall_streamVideoConnectedAndCallHasEndedElsewhere_callWasEnded() async throws {
        stubConnectionState(to: .connected)

        try await assertCallWasHandled(
            endedAt: .init(),
            expectedLeaveReason: "call-has-ended"
        )
    }

    @MainActor
    func test_reportIncomingCall_ringingTimeElapsed_callWasEnded() async throws {
        let ringingTimeoutSeconds = 1
        stubCall(
            response: .dummy(
                call: .dummy(
                    cid: cid,
                    id: callId,
                    settings: .dummy(
                        ring: .dummy(autoCancelTimeoutMs: ringingTimeoutSeconds * 1000)
                    ),
                    type: .default
                )
            )
        )
        subject.streamVideo = mockedStreamVideo

        try await assertRequestTransaction(CXEndCallAction.self) {
            subject.reportIncomingCall(
                cid,
                localizedCallerName: localizedCallerName,
                callerId: callerId,
                hasVideo: false
            ) { _ in }

            let waitExpectation = self.expectation(description: "Wait expectation")
            waitExpectation.isInverted = true
            wait(for: [waitExpectation], timeout: TimeInterval(ringingTimeoutSeconds * 2))
        }
    }

    @MainActor
    func test_reportIncomingCall_stateIsIdleAndCallWasAlreadyHandled_callWasEnded() async throws {
        stubCall(
            response: .dummy(
                call: .dummy(
                    cid: cid,
                    id: callId,
                    session: .dummy(acceptedBy: [user.id: Date()]),
                    settings: .dummy(ring: .dummy(autoCancelTimeoutMs: 10 * 1000)),
                    type: .default
                ),
                duration: "100",
                members: [],
                ownCapabilities: []
            )
        )
        subject.streamVideo = mockedStreamVideo

        try await assertRequestTransaction(CXEndCallAction.self) {
            subject.reportIncomingCall(
                cid,
                localizedCallerName: localizedCallerName,
                callerId: callerId,
                hasVideo: false
            ) { _ in }
        }
    }

    @MainActor
    func test_reportIncomingCall_stateIsNotIdle_callWasEnded() async throws {
        stubCall(
            response: .dummy(
                call: .dummy(settings: .dummy(ring: .dummy(autoCancelTimeoutMs: 10 * 1000))),
                duration: "100",
                members: [],
                ownCapabilities: []
            )
        )
        subject.streamVideo = mockedStreamVideo

        try await assertWithoutRequestTransaction {
            subject.reportIncomingCall(
                cid,
                localizedCallerName: localizedCallerName,
                callerId: callerId,
                hasVideo: false
            ) { _ in }

            let waitExpectationA = self.expectation(description: "a")
            waitExpectationA.isInverted = true
            wait(for: [waitExpectationA], timeout: 3)

            /// Receive another call while we are ringing the first one
            subject.reportIncomingCall(
                cid,
                localizedCallerName: localizedCallerName,
                callerId: callerId,
                hasVideo: false
            ) { _ in }
        }
    }

    // MARK: missingPermissionPolicy

    @MainActor
    func test_reportIncomingCall_hasNoMicrophonePermission_missingPermissionPolicyIsNone_callWasNotEnded() async throws {
        stubCall(
            response: .dummy(
                call: .dummy(
                    session: .dummy(
                        acceptedBy: [:],
                        rejectedBy: [:]
                    ),
                    settings: .dummy(ring: .dummy(autoCancelTimeoutMs: 10 * 1000))
                ),
                members: [.dummy(userId: user.id)]
            )
        )
        subject.streamVideo = mockedStreamVideo
        subject.missingPermissionPolicy = .none
        mockPermissions.stubMicrophonePermission(.denied)

        try await assertNotRequestTransaction(CXEndCallAction.self) {
            subject.reportIncomingCall(
                cid,
                localizedCallerName: localizedCallerName,
                callerId: callerId,
                hasVideo: false
            ) { _ in }
        }
    }

    @MainActor
    func test_reportIncomingCall_hasNoMicrophonePermission_missingPermissionPolicyIsEndCall_callWasEnded() async throws {
        stubCall(
            response: .dummy(
                call: .dummy(
                    cid: cid,
                    id: callId,
                    type: .default
                )
            )
        )
        subject.streamVideo = mockedStreamVideo
        subject.missingPermissionPolicy = .endCall
        mockPermissions.stubMicrophonePermission(.denied)

        try await assertRequestTransaction(CXEndCallAction.self) {
            self.subject.reportIncomingCall(
                self.cid,
                localizedCallerName: self.localizedCallerName,
                callerId: self.callerId,
                hasVideo: false
            ) { _ in }
        }
    }

    // MARK: - accept

    @MainActor
    func test_accept_callWasJoinedAsExpected() async throws {
        let customCallSettings = CallSettings(audioOn: false, videoOn: true)
        subject.callSettings = customCallSettings

        let firstCallUUID = UUID()
        uuidFactory.getResult = firstCallUUID
        let call = stubCall(response: defaultGetCallResponse)
        subject.streamVideo = mockedStreamVideo

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }

        await waitExpectation(timeout: 1)

        // Accept call
        subject.provider(
            callProvider,
            perform: CXAnswerCallAction(
                call: firstCallUUID
            )
        )

        await waitExpectation(timeout: 1)

        XCTAssertEqual(call.stubbedFunctionInput[.join]?.count, 1)
        let input = try XCTUnwrap(call.stubbedFunctionInput[.join]?.first)
        switch input {
        case let .join(_, _, _, _, callSettings, _):
            XCTAssertEqual(callSettings, customCallSettings)
        case .updateTrackSize:
            XCTFail()
        case .callKitActivated:
            XCTFail()
        case .reject:
            XCTFail()
        case .leave:
            XCTFail()
        case .ring:
            XCTFail()
        case .setVideoFilter:
            XCTFail()
        case .get:
            XCTFail()
        case .updateRingState:
            XCTFail()
        }
    }

    @MainActor
    func test_accept_withJoinInterceptor_interceptorIsForwardedToJoin() async throws {
        let interceptor = StubCallJoinInterceptor()
        subject.callJoinInterceptor = interceptor

        let call = try await acceptIncomingCall()

        let recorded = try XCTUnwrap(call.recordedJoinInterceptors.first ?? nil)
        XCTAssertIdentical(recorded as AnyObject, interceptor)
    }

    @MainActor
    func test_accept_withoutJoinInterceptor_joinReceivesNilInterceptor() async throws {
        let call = try await acceptIncomingCall()

        XCTAssertEqual(call.recordedJoinInterceptors.count, 1)
        XCTAssertNil(call.recordedJoinInterceptors.first ?? nil)
    }

    @MainActor
    func test_accept_joinFailsAfterActionWasFulfilled_callIsReportedEndedToCallKit() async throws {
        let firstCallUUID = UUID()
        uuidFactory.getResult = firstCallUUID
        let call = stubCall(response: defaultGetCallResponse)
        call.waitForJoinToResume = true
        call.stubbedJoinError = ClientError("join failed")
        subject.streamVideo = mockedStreamVideo

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }

        await waitExpectation(timeout: 1)

        let action = RecordingAnswerCallAction(call: firstCallUUID)
        subject.provider(callProvider, perform: action)

        await fulfillment { call.timesCalled(.join) == 1 }

        // Fulfil the action through the joinSource hook while the join is
        // still suspended, mirroring the joining stage invoking the hook
        // right before the join flow throws (e.g. delivery timeout).
        guard
            case let .callKit(completion) = try XCTUnwrap(call.state.joinSource)
        else {
            return XCTFail("Expected the joinSource to be set to .callKit.")
        }
        completion.complete()
        await fulfillment { action.fulfillWasCalled }

        call.resumeJoin()

        await fulfillment {
            self.callProvider.invocations.contains {
                switch $0 {
                case let .reportCall(uuid, _, reason):
                    return uuid == firstCallUUID && reason == .failed
                default:
                    return false
                }
            }
        }
        XCTAssertFalse(action.failWasCalled)
        XCTAssertEqual(call.stubbedFunctionInput[.leave]?.count, 1)
    }

    @MainActor
    func test_accept_actionIsFulfilledOnlyWhenJoinSourceHookIsInvoked() async throws {
        try await assertAnswerActionFulfilledOnlyViaJoinSourceHook()
    }

    @MainActor
    func test_accept_appStateIsBackground_actionIsFulfilledOnlyWhenJoinSourceHookIsInvoked() async throws {
        mockApplicationStateAdapter.stubbedState = .background

        try await assertAnswerActionFulfilledOnlyViaJoinSourceHook()
    }

    @MainActor
    func test_accept_appStateIsForeground_actionIsFulfilledOnlyWhenJoinSourceHookIsInvoked() async throws {
        mockApplicationStateAdapter.stubbedState = .foreground

        try await assertAnswerActionFulfilledOnlyViaJoinSourceHook()
    }

    @MainActor
    func test_accept_joinFails_actionIsFailedAndCallIsNotReportedEnded() async throws {
        let firstCallUUID = UUID()
        uuidFactory.getResult = firstCallUUID
        let call = stubCall(response: defaultGetCallResponse)
        call.stubbedJoinError = ClientError("join failed")
        subject.streamVideo = mockedStreamVideo

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }

        await waitExpectation(timeout: 1)

        let action = RecordingAnswerCallAction(call: firstCallUUID)
        subject.provider(callProvider, perform: action)

        await fulfillment { action.failWasCalled }
        XCTAssertFalse(action.fulfillWasCalled)
        XCTAssertEqual(call.stubbedFunctionInput[.leave]?.count, 1)

        // The cleanup removes the call entry after the report decision, so
        // once the entry is gone we can assert no report was made.
        await fulfillment { self.subject.callCount == 0 }
        XCTAssertFalse(
            callProvider.invocations.contains {
                switch $0 {
                case .reportCall:
                    return true
                default:
                    return false
                }
            }
        )
    }

    @MainActor
    func test_accept_acceptFails_callIsNotJoinedAndBridgeResets() async throws {
        let firstCallUUID = UUID()
        uuidFactory.getResult = firstCallUUID
        let call = stubCall(response: defaultGetCallResponse)
        // A timeout is the case the join-failure path does not leave for.
        call.onAccept = { throw TimeOutError() }
        subject.streamVideo = mockedStreamVideo

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }

        await waitExpectation(timeout: 1)

        let action = RecordingAnswerCallAction(call: firstCallUUID)
        subject.provider(callProvider, perform: action)

        await fulfillment { self.subject.callCount == 0 }
        XCTAssertEqual(call.timesCalled(.join), 0)
        XCTAssertTrue(action.failWasCalled)
        XCTAssertFalse(action.fulfillWasCalled)
        XCTAssertEqual(
            call.recordedInputPayload(String.self, for: .leave),
            ["CXAnswerCallAction.failed"]
        )
        XCTAssertEqual(call.leaveInitiators, [.callkit])
        await fulfillment {
            if case .idle = self.subject.eventPipelineSubject.value {
                return true
            } else {
                return false
            }
        }
        XCTAssertFalse(
            callProvider.invocations.contains {
                switch $0 {
                case .reportCall:
                    return true
                default:
                    return false
                }
            }
        )
    }

    @MainActor
    func test_accept_callEndsWhileAccepting_callIsNotJoined() async throws {
        let firstCallUUID = UUID()
        uuidFactory.getResult = firstCallUUID
        let call = stubCall(response: defaultGetCallResponse)
        let (acceptGate, acceptContinuation) = AsyncStream<Void>.makeStream()
        defer { acceptContinuation.finish() }
        let (acceptStarted, acceptStartedContinuation) = AsyncStream<Void>.makeStream()
        call.onAccept = {
            acceptStartedContinuation.yield()
            for await _ in acceptGate {}
        }
        subject.streamVideo = mockedStreamVideo

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }

        await waitExpectation(timeout: 1)
        // Task identifiers come from the same factory. Keep them unique so
        // the end task does not replace the answer task in the bag.
        uuidFactory.getResult = nil

        let action = RecordingAnswerCallAction(call: firstCallUUID)
        subject.provider(callProvider, perform: action)
        for await _ in acceptStarted { break }
        subject.provider(callProvider, perform: CXEndCallAction(call: firstCallUUID))

        await fulfillment { self.subject.callCount == 0 }
        acceptContinuation.finish()

        await fulfillment { action.failWasCalled }
        XCTAssertEqual(call.timesCalled(.join), 0)
        XCTAssertFalse(action.fulfillWasCalled)
        XCTAssertEqual(
            call.recordedInputPayload(String.self, for: .leave),
            ["CXEndCallAction"]
        )
        XCTAssertFalse(
            callProvider.invocations.contains {
                switch $0 {
                case .reportCall:
                    return true
                default:
                    return false
                }
            }
        )
    }

    // MARK: - timedOutPerforming

    @MainActor
    func test_timedOutPerformingAnswerAction_whileJoining_joinIsAbortedAndBridgeResets() async throws {
        let firstCallUUID = UUID()
        uuidFactory.getResult = firstCallUUID
        let call = stubCall(response: defaultGetCallResponse)
        call.waitForJoinToResume = true
        subject.streamVideo = mockedStreamVideo

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }

        await waitExpectation(timeout: 1)

        let action = RecordingAnswerCallAction(call: firstCallUUID)
        subject.provider(callProvider, perform: action)
        await fulfillment { call.timesCalled(.join) == 1 }

        subject.provider(callProvider, timedOutPerforming: action)

        await fulfillment { call.timesCalled(.leave) == 1 }
        XCTAssertEqual(
            call.recordedInputPayload(String.self, for: .leave)?.first,
            "callkit.join.timeout"
        )
        XCTAssertEqual(call.leaveInitiators.first, .callkit)
        XCTAssertEqual(subject.callCount, 0)
        await fulfillment {
            if case .idle = self.subject.eventPipelineSubject.value {
                return true
            } else {
                return false
            }
        }
        // The timeout path never touches the dead action.
        XCTAssertFalse(action.fulfillWasCalled)
        XCTAssertFalse(action.failWasCalled)

        // Resume the suspended join: it throws because the timeout's leave
        // cancelled it, and the catch must not report the call as failed
        // (the no-op fail on the dead action is tolerated) nor overwrite
        // the timeout leave reason.
        call.resumeJoin()

        await fulfillment { action.failWasCalled }
        XCTAssertFalse(action.fulfillWasCalled)
        let leaveReasons = try XCTUnwrap(
            call.recordedInputPayload(String.self, for: .leave)
        )
        XCTAssertEqual(leaveReasons.first, "callkit.join.timeout")
        XCTAssertTrue(leaveReasons.dropFirst().allSatisfy {
            $0 == "CXAnswerCallAction.failed"
        })
        XCTAssertFalse(
            callProvider.invocations.contains {
                switch $0 {
                case .reportCall:
                    return true
                default:
                    return false
                }
            }
        )
    }

    // MARK: - mute

    @MainActor
    func test_mute_hasMicrophonePermission_callWasMutedAsExpected() async throws {
        mockApplicationStateAdapter.stubbedState = .background
        let customCallSettings = CallSettings(audioOn: true, videoOn: true)
        subject.callSettings = customCallSettings
        let firstCallUUID = UUID()
        uuidFactory.getResult = firstCallUUID
        let mockCallController = MockCallController()
        let call = MockCall(.dummy(callId: callId, callController: mockCallController))
        call.stub(for: .get, with: defaultGetCallResponse)
        call.stub(
            for: .join,
            with: JoinCallResponse.dummy(
                call: .dummy(
                    cid: cid,
                    id: callId,
                    type: .default
                )
            )
        )
        call.stub(for: .accept, with: AcceptCallResponse(duration: "0"))
        call.stub(for: .reject, with: RejectCallResponse(duration: "0"))
        call.stub(for: \.state, with: .init(.dummy()))
        mockedStreamVideo.stub(for: .call, with: call)
        subject.streamVideo = mockedStreamVideo
        subject.missingPermissionPolicy = .none

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }
        await waitExpectation(timeout: 1)
        // Accept call
        subject.provider(
            callProvider,
            perform: CXAnswerCallAction(call: firstCallUUID)
        )
        await waitExpectation(timeout: 1)
        await fulfillment { self.subject.callId == self.callId }
        XCTAssertEqual(call.stubbedFunctionInput[.join]?.count, 1)
        let input = try XCTUnwrap(call.stubbedFunctionInput[.join]?.first)
        switch input {
        case let .join(_, _, _, _, callSettings, _):
            XCTAssertEqual(callSettings, customCallSettings)
        case .updateTrackSize:
            XCTFail()
        case .callKitActivated:
            XCTFail()
        case .reject:
            XCTFail()
        case .leave:
            XCTFail()
        case .ring:
            XCTFail()
        case .setVideoFilter:
            XCTFail()
        case .get:
            XCTFail()
        case .updateRingState:
            XCTFail()
        }
        XCTAssertEqual(call.microphone.status, .enabled)

        // Once we have joined the call
        subject.provider(
            callProvider,
            perform: CXSetMutedCallAction(call: firstCallUUID, muted: true)
        )

        await fulfillment {
            mockCallController.timesCalled(.changeAudioState) == 1
        }
        XCTAssertEqual(
            mockCallController.recordedInputPayload(Bool.self, for: .changeAudioState)?.last,
            false
        )
    }

    @MainActor
    func test_mute_noMicrophonePermission_attemptsToUnmute_actionFails() async throws {
        let firstCallUUID = UUID()
        uuidFactory.getResult = firstCallUUID
        let call = stubCall(
            response: defaultGetCallResponse,
            initialCallSettings: .init(audioOn: false)
        )
        subject.streamVideo = mockedStreamVideo
        subject.missingPermissionPolicy = .none
        let callStateWithMicOff = CallState(.dummy())
        callStateWithMicOff.callSettings = .init(audioOn: false)
        call.stub(for: \.state, with: callStateWithMicOff)
        mockPermissions.stubMicrophonePermission(.denied)

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }

        await waitExpectation(timeout: 1)
        XCTAssertEqual(call.state.callSettings.audioOn, false)

        // Once we have joined the call
        subject.provider(
            callProvider,
            perform: CXSetMutedCallAction(call: firstCallUUID, muted: false)
        )

        await waitExpectation(timeout: 1)
        XCTAssertEqual(call.state.callSettings.audioOn, false)
    }

    /// Both fixtures answer a call with an enabled microphone and receive the
    /// same mute request. The foreground service stays alive until the end.
    @MainActor
    func test_mute_appIsInForeground_requestIsIgnoredAndInBackgroundMicrophoneIsDisabledOnce() async throws {
        let foreground = try await answerIncomingCall(appState: .foreground)
        subject.provider(
            callProvider,
            perform: CXSetMutedCallAction(call: foreground.callUUID, muted: true)
        )
        await waitExpectation(timeout: 1, description: "Wait for the debounce.")

        let background = try await answerIncomingCall(appState: .background)
        subject.provider(
            callProvider,
            perform: CXSetMutedCallAction(call: background.callUUID, muted: true)
        )
        await fulfillment { background.callController.timesCalled(.changeAudioState) == 1 }

        XCTAssertEqual(
            foreground.callController.recordedInputPayload(Bool.self, for: .changeAudioState) ?? [],
            []
        )
        XCTAssertEqual(
            background.callController.recordedInputPayload(Bool.self, for: .changeAudioState) ?? [],
            [false]
        )
        withExtendedLifetime(foreground.service) {}
    }

    // MARK: - callAccepted

    @MainActor
    func test_callAccepted_expectedTransactionWasRequested() async throws {
        stubCall(response: defaultGetCallResponse)
        subject.streamVideo = mockedStreamVideo

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }

        await assertReportCallEnded(.answeredElsewhere) {
            subject.callAccepted(
                .dummy(
                    call: .dummy(
                        cid: cid,
                        id: callId,
                        type: .default
                    ),
                    callCid: cid,
                    user: .dummy(id: user.id)
                )
            )
        }
    }

    @MainActor
    func test_callAccepted_fromAnotherUser_expectedTransactionWasRequested() async throws {
        stubCall(response: defaultGetCallResponse)
        subject.streamVideo = mockedStreamVideo

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }

        await assertNoAction {
            subject.callAccepted(
                .dummy(
                    call: .dummy(
                        cid: cid,
                        id: callId,
                        type: .default
                    ),
                    callCid: cid
                )
            )
        }
    }

    // MARK: - callRejected

    @MainActor
    func test_callRejected_expectedTransactionWasRequested() async throws {
        stubCall(response: defaultGetCallResponse)
        subject.streamVideo = mockedStreamVideo

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }

        await assertReportCallEnded(.declinedElsewhere) {
            subject.callRejected(
                .dummy(
                    call: .dummy(id: callId),
                    callCid: cid,
                    user: .dummy(id: user.id)
                )
            )
        }
    }

    @MainActor
    func test_callRejected_fromAnotherUser_expectedTransactionWasRequested() async throws {
        stubCall(response: defaultGetCallResponse)
        subject.streamVideo = mockedStreamVideo

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }

        await assertNoAction {
            subject.callRejected(
                .dummy(
                    call: .dummy(id: callId),
                    callCid: cid
                )
            )
        }
    }

    @MainActor
    func test_callRejected_whileInCall_expectedTransactionWasRequestedAndRemainsInCall() async throws {
        let firstCallUUID = UUID()
        uuidFactory.getResult = firstCallUUID
        stubCall(response: defaultGetCallResponse)
        subject.streamVideo = mockedStreamVideo

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }

        subject.provider(
            callProvider,
            perform: CXAnswerCallAction(
                call: firstCallUUID
            )
        )

        await waitExpectation()

        XCTAssertEqual(subject.callCount, 1)

        // Stub with the new call
        let secondCallUUID = UUID()
        uuidFactory.getResult = secondCallUUID
        let secondCallId = "default:test-call-2"
        stubCall(overrideCallId: secondCallId, response: .dummy(
            call: .dummy(
                cid: callCid(from: secondCallId, callType: .default),
                id: secondCallId,
                settings: .dummy(ring: .dummy(autoCancelTimeoutMs: 10 * 1000)),
                type: .default
            )
        ))

        subject.reportIncomingCall(
            secondCallId,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }

        XCTAssertEqual(subject.callCount, 2)

        subject.provider(
            callProvider,
            perform: CXEndCallAction(
                call: secondCallUUID
            )
        )

        await fulfillment { [weak subject] in subject?.callCount == 1 }

        XCTAssertEqual(subject.callCount, 1)
    }

    // MARK: - callEnded

    @MainActor
    func test_callEnded_expectedTransactionWasRequested() async throws {
        stubCall(response: defaultGetCallResponse)
        subject.streamVideo = mockedStreamVideo

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }

        try await assertRequestTransaction(CXEndCallAction.self) {
            subject.callEnded(cid, ringingTimedOut: false)
        }
    }

    @MainActor
    func test_callEnded_calledFromTheProviderReportCompletion_expectedReasonIsForwardedToReject() async throws {
        let call = stubCall(response: defaultGetCallResponse)
        subject.streamVideo = mockedStreamVideo
        let service: CallKitService = subject
        let cid: String = cid

        try await assertRequestTransaction(CXEndCallAction.self) {
            service.reportIncomingCall(
                cid,
                localizedCallerName: self.localizedCallerName,
                callerId: self.callerId,
                hasVideo: false
            ) { _ in
                service.callEnded(
                    cid,
                    ringingTimedOut: false,
                    leaveReason: "call-has-ended"
                )
            }
        }

        await fulfillment { call.timesCalled(.reject) == 1 }

        let reason = try XCTUnwrap(
            call.recordedInputPayload(String.self, for: .reject)?.first
        )
        XCTAssertEqual(reason, "call-has-ended")
    }

    @MainActor
    func test_callEnded_ringingTimedOutTrue_expectedTransactionWasRequested() async throws {
        let call = stubCall(response: defaultGetCallResponse)
        subject.streamVideo = mockedStreamVideo

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }

        try await assertRequestTransaction(CXEndCallAction.self) {
            subject.callEnded(cid, ringingTimedOut: true)
        }

        await fulfillment { call.timesCalled(.reject) == 1 }

        let reason = try XCTUnwrap(call.recordedInputPayload(String.self, for: .reject)?.first)
        XCTAssertEqual(reason, "timeout")
    }

    @MainActor
    func test_callEnded_leaveReasonProvided_expectedReasonIsForwardedToReject() async throws {
        let call = stubCall(response: defaultGetCallResponse)
        subject.streamVideo = mockedStreamVideo

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }

        try await assertRequestTransaction(CXEndCallAction.self) {
            subject.callEnded(
                cid,
                ringingTimedOut: false,
                leaveReason: "call-has-ended"
            )
        }

        await fulfillment { call.timesCalled(.reject) == 1 }

        let reason = try XCTUnwrap(
            call.recordedInputPayload(String.self, for: .reject)?.first
        )
        XCTAssertEqual(reason, "call-has-ended")
    }

    @MainActor
    func test_callEnded_whenAlreadyMarkedEnded_doesNotRequestSecondTransaction()
        async throws {
        let call = stubCall(response: defaultGetCallResponse)
        subject.streamVideo = mockedStreamVideo

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }

        subject.callEnded(cid, ringingTimedOut: true)

        await fulfillment(timeout: defaultTimeout) {
            (self.callController.requestWasCalledWith?.0.actions.last
                as? CXEndCallAction
            ) != nil
        }

        let firstAction = try XCTUnwrap(
            callController.requestWasCalledWith?.0.actions.last as? CXEndCallAction
        )

        callController.reset()
        subject.callEnded(cid, ringingTimedOut: false)

        await waitExpectation(
            timeout: 1,
            description: "Wait for duplicate endCall tasks to complete."
        )

        XCTAssertNil(callController.requestWasCalledWith)

        subject.provider(callProvider, perform: firstAction)

        await fulfillment { call.timesCalled(.reject) == 1 }

        let reason = try XCTUnwrap(
            call.recordedInputPayload(String.self, for: .reject)?.first
        )
        XCTAssertEqual(reason, "timeout")
    }

    func test_checkIfCallWasHandled_streamVideoNil_returnsNotConfiguredReason() {
        let result = subject.checkIfCallWasHandled(callState: defaultGetCallResponse)

        XCTAssertEqual(
            result,
            StreamRejectionReasonProvider.HandledCallReason.notConfigured.rawValue
        )
    }

    @MainActor
    func test_reportIncomingCall_streamVideoNil_callEndedRunsBeforeReturning() {
        let service = RecordingEndedCallService()
        subject = service
        subject.callController = callController
        subject.callProvider = callProvider

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId
        ) { _ in }

        XCTAssertEqual(
            service.leaveReasons,
            [StreamRejectionReasonProvider.HandledCallReason.notConfigured.rawValue]
        )
    }

    // MARK: - callParticipantLeft

    @MainActor
    func test_defaultParticipantAutoLeavePolicy_whenParticipantLeaves_doesNotEndCall() async throws {
        let firstCallUUID = UUID()
        uuidFactory.getResult = firstCallUUID
        let call = stubCall(response: defaultGetCallResponse)
        subject.streamVideo = mockedStreamVideo

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }

        await waitExpectation(timeout: 2)

        // Accept call
        subject.provider(
            callProvider,
            perform: CXAnswerCallAction(
                call: firstCallUUID
            )
        )

        try await assertNotRequestTransaction(CXEndCallAction.self) {
            subject.callParticipantLeft(.dummy(callCid: call.cId))
        }
    }

    @MainActor
    func test_activeCall_whenParticipantAutoLeavePolicyTriggers_endsCall() async throws {
        let firstCallUUID = UUID()
        uuidFactory.getResult = firstCallUUID
        let call = stubCall(response: defaultGetCallResponse)
        let participantAutoLeavePolicy = MockParticipantAutoLeavePolicy()
        subject.participantAutoLeavePolicy = participantAutoLeavePolicy
        subject.streamVideo = mockedStreamVideo

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }

        await waitExpectation(timeout: 2)

        // Accept call
        subject.provider(
            callProvider,
            perform: CXAnswerCallAction(
                call: firstCallUUID
            )
        )

        try await assertRequestTransaction(CXEndCallAction.self) {
            participantAutoLeavePolicy.trigger()
        }

        await fulfillment { call.timesCalled(.leave) == 1 }

        let reason = try XCTUnwrap(
            call.recordedInputPayload(String.self, for: .leave)?.first
        )
        XCTAssertEqual(call.leaveInitiators.first, .app)
        XCTAssertEqual(
            reason,
            StreamRejectionReasonProvider.HandledCallReason.autoLeave.rawValue
        )
    }

    @MainActor
    func test_reportIncomingCall_answeredWhileCheckingCall_ringingTimerIsNotLeftArmed() async throws {
        let callUUID = UUID()
        uuidFactory.getResult = callUUID
        let service = AnswerWhileCheckingCallService()
        subject = service
        subject.callController = callController
        subject.callProvider = callProvider
        stubConnectionState(to: .connected)
        let call = stubCall(response: defaultGetCallResponse)
        call.waitForJoinToResume = true
        defer { call.resumeJoin() }
        subject.streamVideo = mockedStreamVideo
        let callProvider = self.callProvider!
        // Answer after the answered check and before the timer is armed.
        // The wait exits early only if the answer is marked off the main
        // thread.
        service.onCheckIfCallWasHandled = {
            service.provider(callProvider, perform: CXAnswerCallAction(call: callUUID))
            let deadline = Date().addingTimeInterval(0.5)
            while service.callEntry(for: callUUID)?.hasBeenAnswered != true,
                  Date() < deadline {
                Thread.sleep(forTimeInterval: 0.01)
            }
        }

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId
        ) { _ in }

        await fulfillment { service.ringingTimerCallCount == 1 }
        await fulfillment { call.timesCalled(.join) == 1 }
        XCTAssertNil(service.ringingTimerCancellable)
    }

    @MainActor
    func test_reportIncomingCall_callIsRinging_hooksRunOnMainThread() async {
        let service = RecordingIncomingCallService()
        subject = service
        subject.callController = callController
        subject.callProvider = callProvider
        stubConnectionState(to: .connected)
        _ = stubCall(response: defaultGetCallResponse)
        subject.streamVideo = mockedStreamVideo

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId
        ) { _ in }

        await fulfillment { service.ringingTimerCallCount == 1 }
        XCTAssertEqual(service.hooksRanOnMainThread, [true, true])
    }

    @MainActor
    func test_callEnded_remoteEventAfterLocalEnd_preservesFirstCause() async throws {
        let previousDevice = InjectedValues[\.currentDevice]
        let device = CurrentDevice(currentDeviceProvider: { .phone })
        device.didUpdate(.phone)
        InjectedValues[\.currentDevice] = device
        defer { InjectedValues[\.currentDevice] = previousDevice }
        let call = try await acceptIncomingCall()

        subject.callEnded(cid, ringingTimedOut: false, leaveReason: "local-end")
        await fulfillment { self.callController.requestWasCalledWith != nil }
        let action = try XCTUnwrap(
            callController.requestWasCalledWith?.0.actions.first as? CXEndCallAction
        )
        mockedStreamVideo.process(.coordinatorEvent(.typeCallEndedEvent(.init(
            call: .dummy(cid: cid, id: callId),
            callCid: cid,
            createdAt: .init()
        ))))
        subject.provider(callProvider, perform: action)

        await fulfillment { call.timesCalled(.leave) == 1 }
        XCTAssertEqual(call.leaveInitiators.first, .callkit)
        XCTAssertEqual(
            call.recordedInputPayload(String.self, for: .leave)?.first,
            "local-end"
        )
    }

    @MainActor
    func test_callEndedNotification_expectedLeaveReasonIsForwardedToLeave() async throws {
        let firstCallUUID = UUID()
        uuidFactory.getResult = firstCallUUID
        let call = stubCall(response: defaultGetCallResponse)
        subject.streamVideo = mockedStreamVideo

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }

        await waitExpectation(timeout: 2)

        subject.provider(
            callProvider,
            perform: CXAnswerCallAction(call: firstCallUUID)
        )

        await waitExpectation(timeout: 1)

        try await assertRequestTransaction(CXEndCallAction.self) {
            NotificationCenter.default.post(
                name: Notification.Name(CallNotification.callEnded),
                object: call
            )
        }

        await fulfillment { call.timesCalled(.leave) == 1 }

        let reason = try XCTUnwrap(
            call.recordedInputPayload(String.self, for: .leave)?.last
        )
        XCTAssertEqual(
            reason,
            StreamRejectionReasonProvider.HandledCallReason.callEndedLocally.rawValue
        )
    }

    @MainActor
    func test_callEndedEvent_expectedLeaveReasonIsForwardedToReject() async throws {
        let currentDevice = CurrentDevice(currentDeviceProvider: { .phone })
        currentDevice.didUpdate(.phone)
        let simulatorDevice = CurrentDevice(currentDeviceProvider: { .simulator })
        simulatorDevice.didUpdate(.simulator)
        InjectedValues[\.currentDevice] = currentDevice
        defer { InjectedValues[\.currentDevice] = simulatorDevice }

        let call = stubCall(response: defaultGetCallResponse)
        subject.streamVideo = mockedStreamVideo

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }

        await waitExpectation(timeout: 1)

        let event = WrappedEvent.coordinatorEvent(
            .typeCallEndedEvent(
                .init(
                    call: .dummy(cid: cid, id: callId),
                    callCid: cid,
                    createdAt: .init()
                )
            )
        )

        try await assertRequestTransaction(CXEndCallAction.self) {
            mockedStreamVideo.process(event)
        }

        await fulfillment { call.timesCalled(.reject) == 1 }

        let reason = try XCTUnwrap(
            call.recordedInputPayload(String.self, for: .reject)?.last
        )
        XCTAssertEqual(
            reason,
            StreamRejectionReasonProvider.HandledCallReason.callEventReceived.rawValue
        )
    }

    // MARK: - providerDidReset

    @MainActor
    func test_providerDidReset_twoRegisteredCalls_leavesEachOnceAndKeepsBoth() async throws {
        let firstCall = stubCall(response: defaultGetCallResponse)
        subject.streamVideo = mockedStreamVideo
        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId
        ) { _ in }

        let secondCallId = String.unique
        let secondCid = "default:\(secondCallId)"
        let secondCall = stubCall(
            overrideCallId: secondCallId,
            response: .dummy(call: .dummy(cid: secondCid, id: secondCallId, type: .default))
        )
        subject.reportIncomingCall(
            secondCid,
            localizedCallerName: localizedCallerName,
            callerId: callerId
        ) { _ in }
        XCTAssertEqual(subject.callCount, 2)
        let callEndedRecorder = CallEndedNotificationRecorder()

        subject.providerDidReset(callProvider)

        for call in [firstCall, secondCall] {
            XCTAssertEqual(call.timesCalled(.leave), 1)
            XCTAssertEqual(
                call.recordedInputPayload(String.self, for: .leave)?.first,
                Call.LeaveReason.callkitProviderReset.rawValue
            )
        }
        XCTAssertEqual(subject.callCount, 2)

        await fulfillment {
            callEndedRecorder.hasEnded(firstCall) && callEndedRecorder.hasEnded(secondCall)
        }
    }

    // MARK: - End action

    /// The reason provider stays suspended until the action is fulfilled, so
    /// the `.idle` that comes with the fulfilment must precede `.reject`.
    @MainActor
    func test_endAction_ringingCall_sendsIdleBeforeReject() async throws {
        stubCall(response: defaultGetCallResponse)
        let reasonProvider = SuspendedRejectionReasonProvider()
        mockedStreamVideo.rejectionReasonProvider = reasonProvider
        subject.streamVideo = mockedStreamVideo
        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId
        ) { _ in }
        guard case let .reportNewIncomingCall(callUUID, _, _) = try XCTUnwrap(
            callProvider.invocations.last
        ) else {
            return XCTFail("Expected reportNewIncomingCall.")
        }
        let idle = expectation(description: "idle")
        let reject = expectation(description: "reject")
        let cancellable = subject.eventPipeline
            .dropFirst()
            .sink { @Sendable event in
                switch event {
                case .idle: idle.fulfill()
                case .reject: reject.fulfill()
                default: XCTFail("Unexpected event \(event).")
                }
            }
        defer { cancellable.cancel() }

        let action = RecordingEndCallAction(call: callUUID)
        action.onFulfill = { reasonProvider.resume() }
        subject.provider(callProvider, perform: action)

        await safeFulfillment(of: [idle, reject], enforceOrder: true)
    }

    /// The system calls the delegate on the main queue, where the ringing
    /// timer is armed, so the end action clears the timer there.
    @MainActor
    func test_endAction_ringingTimerIsClearedBeforeReturning() {
        subject.ringingTimerCancellable = DefaultTimer
            .publish(every: 60)
            .sink { _ in }

        subject.provider(callProvider, perform: CXEndCallAction(call: .init()))

        XCTAssertNil(subject.ringingTimerCancellable)
    }

    // MARK: - setUpRingingTimer

    /// The first timer has the earlier deadline, so it fires first unless the
    /// second timer replaces it.
    @MainActor
    func test_setUpRingingTimer_secondTimerReplacesFirst_onlySecondFires() async throws {
        let service = RecordingEndedCallService()
        subject = service
        let firstCid = "default:\(String.unique)"
        let secondCid = "default:\(String.unique)"
        let secondTimerFired = expectation(description: "Second timer fired.")
        service.onCallEnded = { @Sendable cId in
            if cId == secondCid {
                secondTimerFired.fulfill()
            } else {
                XCTFail("Unexpected timer for \(cId).")
            }
        }

        service.setUpRingingTimer(for: makeRingingCallResponse(cid: firstCid, autoCancelTimeoutMs: 1000))
        service.setUpRingingTimer(for: makeRingingCallResponse(cid: secondCid, autoCancelTimeoutMs: 2000))

        await safeFulfillment(of: [secondTimerFired])
    }

    // MARK: - End & Accept

    @MainActor
    func test_endAndAcceptTransaction_endThenAnswer_leavesPreviousCallWithActiveCallReplaced() async throws {
        let (callA, uuidA, callB, uuidB) = try await reportAnsweredAndRingingCalls()
        let transaction = CXTransaction(actions: [
            CXEndCallAction(call: uuidA),
            CXAnswerCallAction(call: uuidB)
        ])

        perform(transaction)

        await assertPreviousCallWasReplaced(callA, replacedBy: callB)
    }

    @MainActor
    func test_endAndAcceptTransaction_answerThenEnd_leavesPreviousCallWithActiveCallReplaced() async throws {
        let (callA, uuidA, callB, uuidB) = try await reportAnsweredAndRingingCalls()
        let transaction = CXTransaction(actions: [
            CXAnswerCallAction(call: uuidB),
            CXEndCallAction(call: uuidA)
        ])

        perform(transaction)

        await assertPreviousCallWasReplaced(callA, replacedBy: callB)
    }

    @MainActor
    func test_standaloneEndTransaction_whileAnotherCallRings_leavesWithCXEndCallAction() async throws {
        let (callA, uuidA, callB, _) = try await reportAnsweredAndRingingCalls()
        let transaction = CXTransaction(action: CXEndCallAction(call: uuidA))

        perform(transaction)

        await fulfillment { callA.timesCalled(.leave) == 1 }
        XCTAssertEqual(
            callA.recordedInputPayload(String.self, for: .leave),
            ["CXEndCallAction"]
        )
        XCTAssertEqual(callB.timesCalled(.accept), 0)
        XCTAssertEqual(callB.timesCalled(.join), 0)
    }

    @MainActor
    func test_endAndAnswerSameCallTransaction_leavesWithCXEndCallAction() async throws {
        let callA = try await acceptIncomingCall()
        let uuidA = try XCTUnwrap(uuidFactory.getResult)
        let transaction = CXTransaction(actions: [
            CXEndCallAction(call: uuidA),
            CXAnswerCallAction(call: uuidA)
        ])

        perform(transaction)

        await fulfillment { callA.timesCalled(.leave) == 1 }
        XCTAssertEqual(
            callA.recordedInputPayload(String.self, for: .leave),
            ["CXEndCallAction"]
        )
    }

    @MainActor
    func test_endAndAcceptTransaction_withPriorCallEndedCause_preservesPriorReason() async throws {
        let (callA, uuidA, _, uuidB) = try await reportAnsweredAndRingingCalls()
        callController.reset()
        subject.callEnded(
            cid,
            ringingTimedOut: false,
            leaveReason: StreamRejectionReasonProvider
                .HandledCallReason
                .callEventReceived
                .rawValue
        )
        // `callEnded` stores the reason on the store queue.
        await fulfillment { self.callController.requestWasCalledWith != nil }
        let transaction = CXTransaction(actions: [
            CXEndCallAction(call: uuidA),
            CXAnswerCallAction(call: uuidB)
        ])

        perform(transaction)

        await fulfillment { callA.timesCalled(.leave) == 1 }
        XCTAssertEqual(
            callA.recordedInputPayload(String.self, for: .leave),
            [
                StreamRejectionReasonProvider
                    .HandledCallReason
                    .callEventReceived
                    .rawValue
            ]
        )
        XCTAssertEqual(callA.leaveInitiators, [.remoteEvent])
    }

    @MainActor
    func test_endAndAcceptTransaction_withUntrackedAnswer_leavesWithCXEndCallAction() async throws {
        let (callA, uuidA, _, _) = try await reportAnsweredAndRingingCalls()
        let transaction = CXTransaction(actions: [
            CXEndCallAction(call: uuidA),
            CXAnswerCallAction(call: UUID())
        ])

        perform(transaction)

        await fulfillment { callA.timesCalled(.leave) == 1 }
        XCTAssertEqual(
            callA.recordedInputPayload(String.self, for: .leave),
            ["CXEndCallAction"]
        )
    }

    @MainActor
    func test_endAndAcceptTransaction_withPriorEndedElsewhere_leavesWithCXEndCallAction() async throws {
        let (callA, uuidA, _, uuidB) = try await reportAnsweredAndRingingCalls()
        callController.reset()
        subject.callEnded(cid, ringingTimedOut: false, leaveReason: nil)
        // `callEnded` stores the ended-elsewhere flag on the store queue.
        await fulfillment { self.callController.requestWasCalledWith != nil }
        let transaction = CXTransaction(actions: [
            CXEndCallAction(call: uuidA),
            CXAnswerCallAction(call: uuidB)
        ])

        perform(transaction)

        await fulfillment { callA.timesCalled(.leave) == 1 }
        XCTAssertEqual(
            callA.recordedInputPayload(String.self, for: .leave),
            ["CXEndCallAction"]
        )
    }

    // MARK: - didActivate

    @MainActor
    func test_didActivate_audioSessionWasConfiguredCorrectly() async throws {
        let firstCallUUID = UUID()
        uuidFactory.getResult = firstCallUUID
        _ = stubCall(response: defaultGetCallResponse)
        subject.streamVideo = mockedStreamVideo
        let mockMiddleware = MockMiddleware<RTCAudioStore.Namespace>()
        mockAudioStore.audioStore.add(mockMiddleware)

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }

        await waitExpectation(timeout: 1)
        // Accept call
        subject.provider(
            callProvider,
            perform: CXAnswerCallAction(
                call: firstCallUUID
            )
        )

        await waitExpectation(timeout: 1)
        subject.provider(callProvider, didActivate: AVAudioSession.sharedInstance())

        await fulfillment {
            mockMiddleware.actionsReceived.first {
                switch $0 {
                case let .callKit(.activate(session)) where session === AVAudioSession.sharedInstance():
                    return true
                default:
                    return false
                }
            } != nil
        }
    }

    @MainActor
    func test_didActivate_callSettingsObservationWasSetCorrectly() async throws {
        let firstCallUUID = UUID()
        uuidFactory.getResult = firstCallUUID
        let call = stubCall(response: defaultGetCallResponse)
        let callState = CallState(.dummy())
        callState.callSettings = .init(audioOn: true)
        call.stub(for: \.state, with: callState)
        subject.streamVideo = mockedStreamVideo
        let mockMiddleware = MockMiddleware<RTCAudioStore.Namespace>()
        mockAudioStore.audioStore.add(mockMiddleware)

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }

        await waitExpectation(timeout: 1)
        // Accept call
        subject.provider(
            callProvider,
            perform: CXAnswerCallAction(
                call: firstCallUUID
            )
        )

        await waitExpectation(timeout: 1)
        try await assertRequestTransaction(CXSetMutedCallAction.self) {
            subject.provider(callProvider, didActivate: AVAudioSession.sharedInstance())
        }
    }

    // MARK: - Private Helpers

    @MainActor
    private func assertIncomingReportDoesNotEndAnsweredCall(
        acceptedByCurrentUser: Bool = true,
        getFails: Bool = false,
        duplicateBeforeAnswer: Bool = false,
        duplicateAfterAnswer: Bool = false,
        file: StaticString = #file,
        filePath: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let service = RecordingIncomingCallService()
        subject = service
        subject.callController = callController
        subject.callProvider = callProvider
        stubConnectionState(to: duplicateAfterAnswer ? .connected : .disconnected(error: nil))
        let response = makeGetCallResponse(
            acceptedBy: acceptedByCurrentUser && !duplicateAfterAnswer
                ? [user.id: Date()] : [:]
        )
        let call = stubCall(response: response)
        let (getGate, getContinuation) = AsyncStream<Void>.makeStream()
        defer { getContinuation.finish() }
        call.onGet = {
            for await _ in getGate {}
            if getFails { throw ClientError("GET failed") }
        }
        call.waitForJoinToResume = true
        defer { call.resumeJoin() }
        subject.streamVideo = mockedStreamVideo
        let duplicateReportError = NSError(
            domain: CXErrorDomainIncomingCall,
            code: CXErrorCodeIncomingCallError.Code.callUUIDAlreadyExists.rawValue
        )

        func report() {
            subject.reportIncomingCall(
                cid,
                localizedCallerName: localizedCallerName,
                callerId: callerId
            ) { self.completionError = $0 }
        }

        report()
        guard case let .reportNewIncomingCall(uuid, _, _) = callProvider.invocations.first else {
            return XCTFail("Expected an incoming CallKit report.", file: filePath, line: line)
        }
        await fulfillment(file: file, line: line) { call.timesCalled(.get) == 1 }
        if duplicateBeforeAnswer {
            callProvider.reportNewIncomingCallError = duplicateReportError
            report()
        }
        if duplicateAfterAnswer {
            getContinuation.finish()
            await fulfillment(file: file, line: line) { service.ringingTimerCallCount == 1 }
            call.stub(for: .get, with: makeGetCallResponse(acceptedBy: [user.id: Date()]))
        }

        subject.provider(callProvider, perform: CXAnswerCallAction(call: uuid))
        await fulfillment(file: file, line: line) { call.timesCalled(.join) == 1 }

        try await assertNotRequestTransaction(CXEndCallAction.self) {
            getContinuation.finish()
        }
        if duplicateAfterAnswer {
            callProvider.reportNewIncomingCallError = duplicateReportError
            report()
            try await assertNotRequestTransaction(CXEndCallAction.self) {}
        }

        if duplicateBeforeAnswer || duplicateAfterAnswer {
            XCTAssertEqual(completionError as NSError?, duplicateReportError, file: filePath, line: line)
        }

        XCTAssertEqual(subject.callCount, 1, file: filePath, line: line)
        XCTAssertEqual(subject.callId, callId, file: filePath, line: line)
        XCTAssertEqual(
            service.ringingTimerCallCount,
            duplicateAfterAnswer ? 1 : 0,
            file: filePath,
            line: line
        )
        XCTAssertEqual(call.timesCalled(.leave), 0, file: filePath, line: line)
        XCTAssertEqual(call.timesCalled(.reject), 0, file: filePath, line: line)

        call.resumeJoin()
        await fulfillment {
            if case .joined = service.eventPipelineSubject.value { return true }
            return false
        }
    }

    @MainActor
    private func assertReportCallEnded(
        _ expectedReason: CXCallEndedReason,
        actionBlock: @MainActor @Sendable () -> Void,
        file: StaticString = #file,
        filePath: StaticString = #filePath,
        line: UInt = #line
    ) async {
        callProvider.reset()

        actionBlock()

        await fulfillment(timeout: defaultTimeout, file: file, line: line) {
            if case .reportCall = self.callProvider.invocations.last {
                return true
            } else {
                return false
            }
        }

        guard case let .reportCall(_, _, reason) = callProvider.invocations.last else {
            XCTFail(file: filePath, line: line)
            return
        }

        XCTAssertEqual(expectedReason, reason, file: filePath, line: line)
    }

    @MainActor
    private func assertNoAction(
        actionBlock: @MainActor @Sendable () -> Void,
        filePath: StaticString = #filePath,
        line: UInt = #line
    ) async {
        callProvider.reset()

        actionBlock()

        await wait(for: 1)
        XCTAssertTrue(callProvider.invocations.isEmpty, file: filePath, line: line)
    }

    @MainActor
    private func assertRequestTransaction<T>(
        _ expected: T.Type,
        actionBlock: @MainActor @Sendable () -> Void,
        file: StaticString = #file,
        filePath: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        callController.reset()

        actionBlock()

        await fulfillment(timeout: defaultTimeout, file: file, line: line) {
            (self.callController.requestWasCalledWith?.0.actions.last as? T) != nil
        }

        let action = try XCTUnwrap(
            callController.requestWasCalledWith?.0.actions.last,
            file: filePath,
            line: line
        )
        XCTAssertTrue(
            action is T,
            "Action type is \(String(describing: type(of: action))) instead of \(String(describing: T.self))",
            file: filePath,
            line: line
        )

        if let answerAction = action as? CXAnswerCallAction {
            subject.provider(callProvider, perform: answerAction)
        } else if let endAction = action as? CXEndCallAction {
            subject.provider(callProvider, perform: endAction)
        }
    }

    private func assertNotRequestTransaction<T>(
        _ expected: T.Type,
        actionBlock: @Sendable () -> Void,
        file: StaticString = #file,
        line: UInt = #line
    ) async throws {
        callProvider.reset()

        actionBlock()

        await waitExpectation(timeout: 1, description: "Wait for internal async tasks to complete.")

        if let record = callController.requestWasCalledWith {
            let action = try XCTUnwrap(record.0.actions.first)
            XCTAssertFalse(
                action is T,
                "Action type is \(String(describing: type(of: action))) instead of \(String(describing: T.self))"
            )
        }
    }

    @MainActor
    private func assertWithoutRequestTransaction(
        actionBlock: @MainActor @Sendable () -> Void,
        file: StaticString = #file,
        line: UInt = #line
    ) async throws {
        actionBlock()

        await waitExpectation(timeout: 1, description: "Wait for internal async tasks to complete.")

        let action = callController.requestWasCalledWith?.0.actions.first
        XCTAssertNil(
            action,
            "Action type is \(String(describing: type(of: action))) instead of nil)"
        )
    }

    /// Builds a `GetCallResponse` with three explicit participant groups
    /// because `checkIfCallWasHandled(callState:)` evaluates them differently:
    /// - the current user
    /// - the creator
    /// - every other participant that is neither the current user nor the creator
    ///
    /// Keeping those groups explicit in the tests makes the handled-call
    /// conditions easier to read and keeps the fixture aligned with the
    /// production rules agreed with the team.
    @MainActor
    private func assertCallWasHandled(
        creatorId: String = "creator",
        includeCreatorInMembers: Bool = true,
        otherParticipantIds: [String] = [],
        wasAccepted: Bool = false,
        wasRejected: Bool = false,
        wasMissed: Bool = false,
        wasRejectedByCreator: Bool = false,
        wereAllOtherParticipantsRejected: Bool = false,
        endedAt: Date? = nil,
        expectedLeaveReason: String
    ) async throws {
        let acceptedBy = wasAccepted ? [user.id: Date()] : [:]
        let missedBy = wasMissed ? [user.id: Date()] : [:]
        let otherParticipants = otherParticipantIds
            .filter { $0 != user.id && $0 != creatorId }
            .map { MemberResponse.dummy(userId: $0) }
        let rejectedBy: [String: Date] = {
            if wasRejected {
                return [user.id: Date()]
            }
            var rejectedParticipantIds: [String] = []
            if wasRejectedByCreator {
                rejectedParticipantIds.append(creatorId)
            }
            if wereAllOtherParticipantsRejected {
                rejectedParticipantIds.append(contentsOf: otherParticipants.map(\.userId))
            }
            return rejectedParticipantIds.reduce(into: [String: Date]()) {
                partialResult,
                    participantId in
                partialResult[participantId] = .init()
            }
        }()
        let creatorMember = includeCreatorInMembers && creatorId != user.id
            ? [MemberResponse.dummy(userId: creatorId)]
            : []
        let call = stubCall(
            response: .dummy(
                call: .dummy(
                    cid: cid,
                    createdBy: .dummy(id: creatorId),
                    endedAt: endedAt,
                    id: callId,
                    session: .dummy(
                        acceptedBy: acceptedBy,
                        missedBy: missedBy,
                        rejectedBy: rejectedBy
                    )
                ),
                members: creatorMember + otherParticipants + [.dummy(userId: user.id)]
            )
        )
        subject.streamVideo = mockedStreamVideo

        try await assertRequestTransaction(CXEndCallAction.self) {
            subject.reportIncomingCall(
                cid,
                localizedCallerName: localizedCallerName,
                callerId: callerId,
                hasVideo: false
            ) { _ in }
        }

        await fulfillment { call.timesCalled(MockCall.MockCallFunctionKey.reject) == 1 }

        let reason = try XCTUnwrap(
            call.recordedInputPayload(
                String.self,
                for: MockCall.MockCallFunctionKey.reject
            )?.first
        )
        XCTAssertEqual(reason, expectedLeaveReason)
    }

    @MainActor
    private func assertCreatorRejectionDoesNotEndCallWhenAnotherParticipantAccepted() async throws {
        let creatorId = "creator"
        let acceptedParticipantId = "participant-1"
        let response: GetCallResponse = .dummy(
            call: .dummy(
                cid: cid,
                createdBy: .dummy(id: creatorId),
                id: callId,
                session: .dummy(
                    acceptedBy: [acceptedParticipantId: Date()],
                    rejectedBy: [creatorId: Date()]
                ),
                settings: .dummy(ring: .dummy(autoCancelTimeoutMs: 10 * 1000))
            ),
            members: [
                .dummy(userId: creatorId),
                .dummy(userId: acceptedParticipantId),
                .dummy(userId: user.id)
            ]
        )

        stubCall(
            response: response
        )
        subject.streamVideo = mockedStreamVideo
        XCTAssertNil(subject.checkIfCallWasHandled(callState: response))

        try await assertNotRequestTransaction(CXEndCallAction.self) {
            subject.reportIncomingCall(
                cid,
                localizedCallerName: localizedCallerName,
                callerId: callerId,
                hasVideo: false
            ) { _ in }
        }
    }

    @MainActor
    private func assertParticipantLeft(
        remainingParticipants: Int = 0
    ) async throws {
        stubCall(
            response: .dummy(
                members: (0...remainingParticipants)
                    .map { _ in MemberResponse.dummy() } + [.dummy(userId: user.id)]
            )
        )
        subject.streamVideo = mockedStreamVideo
    }

    private func waitExpectation(
        timeout: TimeInterval = defaultTimeout,
        description: String = "Wait expectation"
    ) async {
        let waitExpectation = expectation(description: description)
        waitExpectation.isInverted = true
        await safeFulfillment(of: [waitExpectation], timeout: timeout)
    }

    private func stubConnectionState(
        to status: ConnectionStatus
    ) {
        let mockedState = mockedStreamVideo.state
        mockedState.connection = status
        mockedStreamVideo.stub(for: \.state, with: mockedState)
    }

    /// Answers an incoming call and asserts the deferred-fulfil contract:
    /// the answer action stays pending while the join is running and is
    /// fulfilled only when the joinSource `.callKit` hook is invoked.
    @MainActor
    private func assertAnswerActionFulfilledOnlyViaJoinSourceHook(
        file: StaticString = #file,
        line: UInt = #line
    ) async throws {
        let firstCallUUID = UUID()
        uuidFactory.getResult = firstCallUUID
        let call = stubCall(response: defaultGetCallResponse)
        subject.streamVideo = mockedStreamVideo

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }

        await waitExpectation(timeout: 1)

        let action = RecordingAnswerCallAction(call: firstCallUUID)
        subject.provider(callProvider, perform: action)

        await fulfillment(file: file, line: line) { call.timesCalled(.join) == 1 }
        XCTAssertFalse(action.fulfillWasCalled, file: file, line: line)

        guard
            case let .callKit(completion) = try XCTUnwrap(
                call.state.joinSource,
                file: file,
                line: line
            )
        else {
            return XCTFail(
                "Expected the joinSource to be set to .callKit.",
                file: file,
                line: line
            )
        }
        completion.complete()

        await fulfillment(file: file, line: line) { action.fulfillWasCalled }
        XCTAssertFalse(action.failWasCalled, file: file, line: line)
    }

    /// Reports an incoming call and answers it, returning the stubbed call so
    /// tests can assert on the recorded join inputs.
    @MainActor
    private func acceptIncomingCall() async throws -> MockCall {
        let firstCallUUID = UUID()
        uuidFactory.getResult = firstCallUUID
        let call = stubCall(response: defaultGetCallResponse)
        subject.streamVideo = mockedStreamVideo

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }

        await waitExpectation(timeout: 1)

        subject.provider(
            callProvider,
            perform: CXAnswerCallAction(call: firstCallUUID)
        )

        await fulfillment { call.recordedJoinInterceptors.count == 1 }

        return call
    }

    /// Reports call A (answered) and call B (still ringing).
    @MainActor
    private func reportAnsweredAndRingingCalls() async throws
        -> (MockCall, UUID, MockCall, UUID) {
        let callA = try await acceptIncomingCall()
        let uuidA = try XCTUnwrap(uuidFactory.getResult)
        let callIdB = "default:test-call-2"
        let uuidB = UUID()
        uuidFactory.getResult = uuidB
        let callB = stubCall(overrideCallId: callIdB, response: .dummy(
            call: .dummy(
                cid: callCid(from: callIdB, callType: .default),
                id: callIdB,
                settings: .dummy(ring: .dummy(autoCancelTimeoutMs: 10 * 1000)),
                type: .default
            )
        ))
        subject.reportIncomingCall(
            callIdB,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: false
        ) { _ in }
        XCTAssertEqual(subject.callCount, 2)
        // Task identifiers come from the same factory. Keep them unique.
        uuidFactory.getResult = nil
        return (callA, uuidA, callB, uuidB)
    }

    /// Performs the actions in order. CallKit keeps the transaction in
    /// `pendingTransactions` until all of its actions are fulfilled.
    private func perform(_ transaction: CXTransaction) {
        callProvider.stubbedPendingTransactions = [transaction]
        for action in transaction.actions {
            if let action = action as? CXEndCallAction {
                subject.provider(callProvider, perform: action)
            } else if let action = action as? CXAnswerCallAction {
                subject.provider(callProvider, perform: action)
            }
        }
        // Keep the stub until the provider resets. The store fulfills later.
    }

    private func assertPreviousCallWasReplaced(
        _ previous: MockCall,
        replacedBy next: MockCall
    ) async {
        await fulfillment {
            previous.timesCalled(.leave) == 1 && next.timesCalled(.join) == 1
        }
        XCTAssertEqual(
            previous.recordedInputPayload(String.self, for: .leave),
            [Call.LeaveReason.activeCallReplaced.rawValue]
        )
        XCTAssertEqual(previous.leaveInitiators, [.callkit])
        XCTAssertEqual(previous.timesCalled(.reject), 0)
    }

    /// Answers an incoming call on a fresh service and call whose microphone
    /// is enabled, with the app in the given state.
    @MainActor
    private func answerIncomingCall(
        appState: ApplicationState
    ) async throws -> (service: CallKitService, callUUID: UUID, callController: MockCallController) {
        mockApplicationStateAdapter.stubbedState = appState
        subject = .init()
        subject.callController = callController
        subject.callProvider = callProvider
        callProvider.setDelegate(subject, queue: nil)
        subject.callSettings = CallSettings(audioOn: true, videoOn: true)
        subject.streamVideo = mockedStreamVideo

        let mockCallController = MockCallController()
        let call = MockCall(.dummy(callId: callId, callController: mockCallController))
        call.stub(for: .get, with: defaultGetCallResponse)
        call.stub(
            for: .join,
            with: JoinCallResponse.dummy(call: .dummy(cid: cid, id: callId, type: .default))
        )
        call.stub(for: .accept, with: AcceptCallResponse(duration: "0"))
        call.stub(for: .reject, with: RejectCallResponse(duration: "0"))
        call.stub(for: \.state, with: .init(.dummy()))
        mockedStreamVideo.stub(for: .call, with: call)

        subject.reportIncomingCall(
            cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId
        ) { _ in }
        guard case let .reportNewIncomingCall(callUUID, _, _) = try XCTUnwrap(
            callProvider.invocations.last
        ) else {
            XCTFail("Expected reportNewIncomingCall.")
            return (subject, UUID(), mockCallController)
        }
        await fulfillment { call.timesCalled(.get) == 1 }
        subject.provider(callProvider, perform: CXAnswerCallAction(call: callUUID))
        await fulfillment { call.timesCalled(.join) == 1 }
        await fulfillment { self.subject.callId == self.callId }
        XCTAssertEqual(call.microphone.status, .enabled)
        return (subject, callUUID, mockCallController)
    }

    private func makeRingingCallResponse(
        cid: String,
        autoCancelTimeoutMs: Int
    ) -> GetCallResponse {
        .dummy(
            call: .dummy(
                cid: cid,
                id: cid.components(separatedBy: ":")[1],
                settings: .dummy(ring: .dummy(autoCancelTimeoutMs: autoCancelTimeoutMs)),
                type: .default
            )
        )
    }

    private func makeGetCallResponse(acceptedBy: [String: Date]) -> GetCallResponse {
        .dummy(
            call: .dummy(
                cid: cid,
                id: callId,
                session: .dummy(acceptedBy: acceptedBy),
                settings: .dummy(ring: .dummy(autoCancelTimeoutMs: 10 * 1000)),
                type: .default
            )
        )
    }

    /// - Parameter initialCallSettings: What the call controller mirrors to
    ///   the call state, whenever its observation starts.
    @MainActor
    @discardableResult
    private func stubCall(
        overrideCallId: String? = nil,
        response: GetCallResponse,
        initialCallSettings: CallSettings = .default
    ) -> MockCall {
        let callId = overrideCallId ?? callId
        let call = MockCall(
            .dummy(
                callId: callId,
                callController: .dummy(
                    callId: callId,
                    initialCallSettings: initialCallSettings
                )
            )
        )
        call.stub(for: .get, with: response)
        call.stub(
            for: .join,
            with: JoinCallResponse.dummy(
                call: .dummy(
                    cid: cid,
                    id: callId,
                    type: .default
                )
            )
        )
        call.stub(for: .accept, with: AcceptCallResponse(duration: "0"))
        call.stub(for: .reject, with: RejectCallResponse(duration: "0"))
        call.stub(for: \.state, with: .init(.dummy()))
        mockedStreamVideo.stub(for: .call, with: call)
        return call
    }
}

private class MockUUIDFactory: UUIDProviding {
    var getResult: UUID?

    func get() -> UUID {
        getResult ?? .init()
    }
}

private final class RecordingIncomingCallService: CallKitService, @unchecked Sendable {
    @Atomic var ringingTimerCallCount = 0
    private(set) var hooksRanOnMainThread: [Bool] = []

    override func checkIfCallWasHandled(callState: GetCallResponse) -> String? {
        hooksRanOnMainThread.append(Thread.isMainThread)
        return super.checkIfCallWasHandled(callState: callState)
    }

    override func setUpRingingTimer(for callState: GetCallResponse) {
        hooksRanOnMainThread.append(Thread.isMainThread)
        ringingTimerCallCount += 1
        super.setUpRingingTimer(for: callState)
    }
}

/// Runs a closure while the incoming call flow checks the fetched call.
private final class AnswerWhileCheckingCallService: CallKitService, @unchecked Sendable {
    @Atomic var ringingTimerCallCount = 0
    var onCheckIfCallWasHandled: (() -> Void)?

    override func checkIfCallWasHandled(callState: GetCallResponse) -> String? {
        onCheckIfCallWasHandled?()
        return nil
    }

    override func setUpRingingTimer(for callState: GetCallResponse) {
        super.setUpRingingTimer(for: callState)
        ringingTimerCallCount += 1
    }
}

/// Records `fulfill`/`fail` invocations because `CXAction.isComplete` doesn't
/// update for actions that aren't part of a system-delivered transaction.
private final class RecordingAnswerCallAction: CXAnswerCallAction, @unchecked Sendable {
    private(set) var fulfillWasCalled = false
    private(set) var failWasCalled = false

    override func fulfill() {
        fulfillWasCalled = true
        super.fulfill()
    }

    override func fail() {
        failWasCalled = true
        super.fail()
    }
}

private final class RecordingEndedCallService: CallKitService, @unchecked Sendable {
    var onCallEnded: (@Sendable (String) -> Void)?
    private(set) var leaveReasons: [String?] = []

    override func callEnded(
        _ cId: String,
        ringingTimedOut: Bool,
        leaveReason: String? = nil
    ) {
        leaveReasons.append(leaveReason)
        onCallEnded?(cId)
    }
}

/// Suspends `reason(for:ringTimeout:)` until ``resume()`` is called.
private final class SuspendedRejectionReasonProvider: RejectionReasonProviding, @unchecked Sendable {
    private let gate = AsyncStream<Void>.makeStream()

    func resume() { gate.continuation.yield() }

    func reason(for callCid: String, ringTimeout: Bool) async -> String? {
        for await _ in gate.stream { break }
        return nil
    }
}

/// Runs a closure when fulfilled, because `CXAction.isComplete` doesn't
/// update for actions that aren't part of a system-delivered transaction.
private final class RecordingEndCallAction: CXEndCallAction, @unchecked Sendable {
    var onFulfill: (@Sendable () -> Void)?

    override func fulfill() {
        onFulfill?()
        super.fulfill()
    }
}

private final class MockParticipantAutoLeavePolicy:
    ParticipantAutoLeavePolicy,
    @unchecked Sendable {
    var onPolicyTriggered: (() -> Void)?

    func trigger() {
        onPolicyTriggered?()
    }
}

private final class StubCallJoinInterceptor: CallJoinIntercepting, @unchecked Sendable {
    func callReadyToJoin(_ call: Call) async throws { /* No-op */ }
}
