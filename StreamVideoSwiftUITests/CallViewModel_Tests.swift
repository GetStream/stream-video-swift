//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
import Foundation
@testable import StreamVideo
@testable import StreamVideoSwiftUI
import StreamWebRTC
import XCTest

@MainActor
final class CallViewModel_Tests: XCTestCase, @unchecked Sendable {

    private lazy var firstUser: Member! = Member(user: StreamVideo.mockUser, updatedAt: .now)
    private lazy var secondUser: Member! = Member(user: User(id: "test2"), updatedAt: .now)
    private lazy var thirdUser: Member! = Member(user: User(id: "test3"), updatedAt: .now)
    private lazy var callType: String! = .default
    private lazy var callId: String! = UUID().uuidString
    private lazy var participants: [Member]! = [firstUser, secondUser]
    private var streamVideo: MockStreamVideo! = .init()
    private lazy var mockCoordinatorClient: MockDefaultAPI! = .init()
    private lazy var mockCall: MockCall! = .init(
        .dummy(
            callType: callType,
            callId: callId,
            coordinatorClient: mockCoordinatorClient
        )
    )

    private var subject: CallViewModel!

    private var cId: String { callCid(from: callId, callType: callType) }

    override func tearDown() async throws {
        InjectedValues[\.callKitService] = .init()
        subject = nil
        participants = nil
        callId = nil
        callType = nil
        thirdUser = nil
        secondUser = nil
        firstUser = nil
        mockCoordinatorClient = nil
        try await super.tearDown()
    }

    func test_error_apiError_setsToastMessage() {
        let message = "Token generation failed with error"
        subject = .init()

        subject.error = APIError(
            code: 0,
            details: [],
            duration: "",
            message: message,
            moreInfo: "",
            statusCode: 500
        )

        XCTAssertEqual(subject.toast?.message, message)
        XCTAssertTrue(subject.errorAlertShown)
    }

    @MainActor
    func test_startCall_withoutLocalCallSettingsAndRingTrue_respectsDashboardSettings() async throws {
        // Given
        let mockCall = MockCall(.dummy(callType: .default, callId: callId))
        await streamVideo?.disconnect()
        streamVideo = nil
        let mockStreamVideo = MockStreamVideo()
        mockStreamVideo.stub(for: .call, with: mockCall)
        let callViewModel = CallViewModel()

        // When
        callViewModel.startCall(
            callType: .default,
            callId: callId,
            members: participants,
            ring: true
        )

        // Then
        XCTAssertEqual(mockStreamVideo.timesCalled(.call), 1)
        let (
            recordedCallType,
            recordedCallId,
            recordedCallSettings
        ) = try XCTUnwrap(
            mockStreamVideo
                .recordedInputPayload((String, String, CallSettings?).self, for: .call)?.first
        )
        XCTAssertEqual(recordedCallType, callType)
        XCTAssertEqual(recordedCallId, callId)
        XCTAssertNil(recordedCallSettings)
    }

    @MainActor
    func test_startCall_withLocalCallSettingsAndRingTrue_respectsLocalSettings() async throws {
        // Given
        let mockCall = MockCall(.dummy(callType: .default, callId: callId))
        await streamVideo?.disconnect()
        streamVideo = nil
        let mockStreamVideo = MockStreamVideo()
        mockStreamVideo.stub(for: .call, with: mockCall)
        let callViewModel = CallViewModel(callSettings: .init(audioOn: false, audioOutputOn: false))

        // When
        callViewModel.startCall(
            callType: .default,
            callId: callId,
            members: participants,
            ring: true
        )

        // Then
        XCTAssertEqual(mockStreamVideo.timesCalled(.call), 1)
        let (
            recordedCallType,
            recordedCallId,
            recordedCallSettings
        ) = try XCTUnwrap(
            mockStreamVideo
                .recordedInputPayload((String, String, CallSettings?).self, for: .call)?.first
        )
        XCTAssertEqual(recordedCallType, callType)
        XCTAssertEqual(recordedCallId, callId)
        XCTAssertFalse(recordedCallSettings?.audioOn ?? true)
        XCTAssertFalse(recordedCallSettings?.audioOutputOn ?? true)
    }

    @MainActor
    func test_startCall_joiningState() {
        // Given
        let callViewModel = CallViewModel()

        // When
        callViewModel.startCall(callType: .default, callId: callId, members: participants)

        // Then
        XCTAssert(callViewModel.outgoingCallMembers == participants)
        XCTAssert(callViewModel.callingState == .joining)
    }

    @MainActor
    func test_startCall_outgoingState() {
        // Given
        let callViewModel = CallViewModel()

        // When
        callViewModel.startCall(callType: .default, callId: callId, members: participants, ring: true)

        // Then
        XCTAssert(callViewModel.outgoingCallMembers == participants)
        XCTAssert(callViewModel.callingState == .outgoing)
    }

    func test_startCall_callJoinInterceptor_passesInterceptorToCall() async {
        let interceptor = CallJoinInterceptor_Mock()

        await prepare()
        subject.callJoinInterceptor = interceptor

        subject.startCall(
            callType: callType,
            callId: callId,
            members: participants
        )

        await fulfilmentInMainActor { self.mockCall.recordedJoinInterceptors.count == 1 }

        let recordedInterceptor = mockCall.recordedJoinInterceptors.first as? CallJoinInterceptor_Mock
        XCTAssertTrue(recordedInterceptor === interceptor)
    }

    func test_callKitJoiningEventOnInit_setsCallingStateToJoiningAndAssignsCall() async {
        // Given
        let callKitService = MockCallKitService()
        InjectedValues[\.callKitService] = callKitService
        callKitService.send(.joining(mockCall))

        // When
        subject = .init()

        // Then
        await assertCallingState(.joining)
        await fulfilmentInMainActor { self.subject.call?.cId == self.mockCall.cId }
    }

    func test_participantsUpdate_whileCallKitJoinIsInProgress_keepsCallingStateJoining() async {
        // Given
        let callKitService = MockCallKitService()
        InjectedValues[\.callKitService] = callKitService
        callKitService.send(.joining(mockCall))
        subject = .init()
        await assertCallingState(.joining)

        // When
        let remoteParticipant = CallParticipant.dummy(id: "remote-participant")
        subject.call?.state.participantsMap = [remoteParticipant.id: remoteParticipant]

        // Then
        await fulfilmentInMainActor {
            self.subject.callParticipants[remoteParticipant.id] != nil
        }
        await assertCallingState(.joining)
    }

    func test_callKitJoin_whenActiveCallIsRestoredBeforeCallKitFinishes_thenJoinedEventTransitionsCallingStateToInCall() async {
        // Given
        let callKitService = MockCallKitService()
        InjectedValues[\.callKitService] = callKitService
        callKitService.send(.joining(mockCall))
        subject = .init()
        await assertCallingState(.joining)

        // When
        let remoteParticipant = CallParticipant.dummy(id: "remote-participant")
        subject.call?.state.participantsMap = [remoteParticipant.id: remoteParticipant]

        // Then
        await fulfilmentInMainActor {
            self.subject.callParticipants[remoteParticipant.id] != nil
        }
        await assertCallingState(.joining)

        // When
        subject.setActiveCall(mockCall)

        // Then
        await assertCallingState(.joining)

        // When
        callKitService.send(.joined)

        // Then
        await assertCallingState(.inCall)
    }

    func test_setActiveCallNil_whileCallKitJoinIsInProgress_keepsCallingStateJoining() async {
        // Given
        let callKitService = MockCallKitService()
        InjectedValues[\.callKitService] = callKitService
        callKitService.send(.joining(mockCall))
        subject = .init()
        await assertCallingState(.joining)

        // When
        subject.setActiveCall(nil)

        // Then
        await assertCallingState(.joining)
        await fulfilmentInMainActor { self.subject.call?.cId == self.mockCall.cId }
    }

    func test_callKitJoin_idleAfterActiveCallWasCleared_resetsCallingStateAndCall() async {
        let callKitService = MockCallKitService()
        InjectedValues[\.callKitService] = callKitService
        callKitService.send(.joining(mockCall))
        subject = .init()
        await assertCallingState(.joining)

        subject.setActiveCall(nil)
        XCTAssertEqual(subject.callingState, .joining)
        XCTAssertNil(streamVideo.state.activeCall)

        callKitService.send(.idle)

        await assertCallingState(.idle)
        await fulfilmentInMainActor { self.subject.call == nil }
    }

    func test_reconnectionStatusMigratingThenConnected_keepsCallingStateJoining() async {
        // Given
        await prepareMediaScenario()

        // When
        subject.call?.state.reconnectionStatus = .migrating

        // Then
        await assertCallingState(.reconnecting)

        // When
        subject.call?.state.reconnectionStatus = .connected

        // Then
        await assertCallingState(.inCall)
    }

    func test_reconnectingCall_whenParticipantsUpdate_thenCallingStateRemainsReconnectingUntilConnectionRestores() async {
        // Given
        await prepareMediaScenario()
        subject.call?.state.reconnectionStatus = .migrating
        await assertCallingState(.reconnecting)

        // When
        let remoteParticipant = CallParticipant.dummy(id: "remote-participant")
        subject.call?.state.participantsMap = [remoteParticipant.id: remoteParticipant]

        // Then
        await fulfilmentInMainActor {
            self.subject.callParticipants[remoteParticipant.id] != nil
        }
        await assertCallingState(.reconnecting)

        // When
        subject.call?.state.reconnectionStatus = .connected

        // Then
        await assertCallingState(.inCall)
    }

    @MainActor
    func test_outgoingCall_rejectedEvent() async throws {
        // Given
        await prepare()
        subject.startCall(
            callType: .default,
            callId: callId,
            members: participants,
            ring: true
        )
        await assertCallingState(.outgoing)

        // When
        streamVideo.process(
            .coordinatorEvent(
                .typeCallRejectedEvent(.dummy(
                    call: .dummy(
                        cid: cId,
                        session: .dummy(
                            rejectedBy: [secondUser.userId: Date()]
                        )
                    ),
                    callCid: cId,
                    createdAt: Date(),
                    user: secondUser.user.toUserResponse()
                ))
            )
        )

        // Then
        await assertCallingState(.idle)
    }

    func test_outgoingCall_whenParticipantsUpdateBeforeAcceptedEvent_thenCallingStateRemainsOutgoingUntilJoinCompletes(
    ) async throws {
        // Given
        await prepare()
        subject.startCall(
            callType: .default,
            callId: callId,
            members: participants,
            ring: true
        )
        await assertCallingState(.outgoing)

        // When
        let remoteParticipant = CallParticipant.dummy(id: "remote-participant")
        subject.call?.state.participantsMap = [remoteParticipant.id: remoteParticipant]

        // Then
        await fulfilmentInMainActor {
            self.subject.callParticipants[remoteParticipant.id] != nil
        }
        await assertCallingState(.outgoing)

        // When
        streamVideo.process(
            .coordinatorEvent(
                .typeCallAcceptedEvent(
                    .dummy(
                        callCid: cId,
                        user: secondUser.user.toUserResponse()
                    )
                )
            )
        )

        // Then
        await assertCallingState(.inCall)
    }

    func test_outgoingCall_acceptedJoinFails_resumesRingingAndRetriesOnNextAccept(
    ) async throws {
        await prepare()
        subject.startCall(
            callType: .default,
            callId: callId,
            members: participants,
            ring: true
        )
        await assertCallingState(.outgoing)
        streamVideo.state.ringingCall = mockCall
        mockCall.stubbedJoinError = ClientError("join failed")
        mockCall.state.session = .dummy(acceptedBy: [secondUser.id: .now])

        processAcceptedEvent()

        await fulfilmentInMainActor {
            self.mockCall.timesCalled(.join) == 1
        }
        await assertCallingState(.outgoing)
        XCTAssertNil(subject.error)

        mockCall.stubbedJoinError = nil
        processAcceptedEvent()

        await assertCallingState(.inCall)
    }

    func test_outgoingCall_acceptedJoinFailsAfterDeadline_doesNotRestartRinging() async {
        await prepare(ringTimeOut: 3000)
        let applicationStateAdapter = MockAppStateAdapter()
        applicationStateAdapter.makeShared()
        let endedAfterBackgrounding = expectation(description: "Expired recovery must not end the session")
        endedAfterBackgrounding.isInverted = true
        let ringingController = OutgoingRingingController(streamVideo: streamVideo, callCiD: cId) {
            endedAfterBackgrounding.fulfill()
        }
        defer {
            withExtendedLifetime(ringingController) {}
            applicationStateAdapter.dismante()
        }
        mockCall.stubbedJoinError = ClientError("join failed")
        mockCall.waitForJoinToResume = true
        subject.startCall(callType: .default, callId: callId, members: participants, ring: true)
        await assertCallingState(.outgoing)
        streamVideo.state.ringingCall = mockCall
        mockCall.state.session = .dummy(acceptedBy: [secondUser.id: .now])

        processAcceptedEvent()
        await fulfilmentInMainActor { self.mockCall.timesCalled(.join) == 1 }
        let deadlinePassed = expectation(description: "Original ring deadline passed")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.1) { deadlinePassed.fulfill() }
        await fulfillment(of: [deadlinePassed], timeout: 4)
        mockCall.waitForJoinToResume = false
        mockCall.resumeJoin()

        await assertCallingState(.idle, timeout: 2)
        XCTAssertNotNil(subject.error)
        XCTAssertEqual(mockCall.timesCalled(.join), 1)
        XCTAssertEqual(mockCall.timesCalled(.reject), 0)
        XCTAssertEqual(mockCall.timesCalled(.leave), 1)
        XCTAssertEqual(mockCall.leaveInitiators, [.sdkError])
        XCTAssertEqual(mockCall.recordedInputPayload(String.self, for: .leave), ["joinFailed"])
        XCTAssertNil(subject.call)
        await fulfilmentInMainActor { self.streamVideo.state.ringingCall == nil }

        applicationStateAdapter.stubbedState = .background
        await fulfillment(of: [endedAfterBackgrounding], timeout: 0.2)
        subject.hangUp()
        await fulfilmentInMainActor { self.streamVideo.state.ringingCall == nil }
    }

    func test_outgoingCall_firstSessionAssignedDuringHangUp_stillLeaves() async {
        await prepare()
        mockCall.state.session = nil
        subject.setActiveCall(mockCall)
        subject.setCallingState(.outgoing)

        subject.hangUp()
        // Create can publish the first session before the hang-up task runs.
        mockCall.state.session = .dummy(id: "first-session")

        await assertCallingState(.idle)
        XCTAssertEqual(mockCall.timesCalled(.leave), 1)
        XCTAssertEqual(mockCall.timesCalled(.reject), 1)
        subject.hangUp()
        await assertCallingState(.idle)
    }

    func test_outgoingCall_hangUpAfterAcceptance_leavesWithoutRejectingOrJoining() async {
        await prepare()
        mockCall.state.createdBy = firstUser.user
        mockCall.state.session = .dummy(acceptedBy: [secondUser.id: .now])
        mockCall.stubbedFunction[.reject] = nil
        subject.setActiveCall(mockCall)
        subject.setCallingState(.outgoing)

        subject.hangUp()

        await assertCallingState(.idle)
        XCTAssertEqual(mockCall.timesCalled(.join), 0)
        XCTAssertEqual(mockCoordinatorClient.timesCalled(.rejectCall), 0)
        XCTAssertEqual(mockCall.timesCalled(.leave), 1)
        XCTAssertEqual(mockCall.leaveInitiators, [.user])
    }

    func test_outgoingCall_hangUpRefreshFindsAcceptance_leavesWithoutRejectingOrJoining() async {
        await prepare()
        mockCall.state.createdBy = firstUser.user
        mockCall.state.session = .dummy(id: "ring-session")
        streamVideo.state.ringingCall = mockCall
        mockCall.stubbedFunction[.reject] = nil
        mockCoordinatorClient.stub(for: .rejectCall, with: RejectCallResponse(duration: "0"))
        mockCall.stub(for: .getRingState, with: GetCallRingStateResponse(
            acceptedBy: [secondUser.id: .now],
            callCid: cId,
            createdByUserId: firstUser.id,
            duration: "0",
            missedBy: [:],
            rejectedBy: [:],
            sessionId: "ring-session"
        ))
        subject.setActiveCall(mockCall)
        subject.setCallingState(.outgoing)

        subject.hangUp()

        await assertCallingState(.idle)
        XCTAssertEqual(mockCall.ringStateRequests, ["ring-session"])
        XCTAssertEqual(mockCoordinatorClient.timesCalled(.rejectCall), 0)
        XCTAssertEqual(mockCall.timesCalled(.join), 0)
        XCTAssertEqual(mockCall.timesCalled(.leave), 1)
        XCTAssertEqual(mockCall.leaveInitiators, [.user])
    }

    func test_outgoingCall_acceptanceStartsJoiningDuringHangUp_stillLeaves() async {
        await prepare()
        let refreshStarted = expectation(description: "Ring refresh started")
        let joinFinished = expectation(description: "Pending join finished")
        let refresh = AsyncStream<Void>.makeStream()
        mockCall.onGetRingState = {
            refreshStarted.fulfill()
            for await _ in refresh.stream {}
        }
        mockCall.state.createdBy = firstUser.user
        mockCall.state.session = .dummy(id: "ring-session")
        mockCall.stubbedFunction[.reject] = nil
        mockCall.waitForJoinToResume = true
        mockCall.onJoinFinished = { joinFinished.fulfill() }
        defer {
            refresh.continuation.finish()
            mockCall.resumeJoin()
            mockCall.onGetRingState = nil
            mockCall.onJoinFinished = nil
        }
        subject.setActiveCall(mockCall)
        subject.setCallingState(.outgoing)

        subject.hangUp()
        await fulfillment(of: [refreshStarted], timeout: 2)
        mockCall.state.session = .dummy(acceptedBy: [secondUser.id: .now], id: "ring-session")
        processAcceptedEvent()
        await fulfilmentInMainActor { self.mockCall.timesCalled(.join) == 1 }
        await assertCallingState(.joining)
        refresh.continuation.finish()

        await assertCallingState(.idle)
        XCTAssertEqual(mockCoordinatorClient.timesCalled(.rejectCall), 0)
        XCTAssertEqual(mockCall.timesCalled(.leave), 1)
        XCTAssertEqual(mockCall.leaveInitiators, [.user])
        subject.hangUp()
        mockCall.resumeJoin()
        await fulfillment(of: [joinFinished], timeout: 2)
    }

    func test_outgoingCall_timeoutAfterAcceptance_joinsWithoutRejecting() async {
        await prepare(ringTimeOut: 1000)
        mockCall.state.session = .dummy(acceptedBy: [secondUser.id: .now])

        subject.startCall(callType: .default, callId: callId, members: participants, ring: true)
        await assertCallingState(.inCall)

        XCTAssertEqual(mockCall.timesCalled(.join), 1)
        XCTAssertEqual(mockCall.timesCalled(.reject), 0)
        XCTAssertEqual(mockCall.timesCalled(.leave), 0)
    }

    func test_outgoingCall_timeoutRefreshFindsAcceptance_joinsWithoutRejecting() async {
        await prepare(ringTimeOut: 1000)
        mockCall.state.createdBy = firstUser.user
        mockCall.state.session = .dummy(id: "ring-session")
        mockCall.stubbedFunction[.reject] = nil
        mockCall.stub(for: .getRingState, with: GetCallRingStateResponse(
            acceptedBy: [secondUser.id: .now],
            callCid: cId,
            createdByUserId: firstUser.id,
            duration: "0",
            missedBy: [:],
            rejectedBy: [:],
            sessionId: "ring-session"
        ))

        subject.startCall(callType: .default, callId: callId, members: participants, ring: true)
        await assertCallingState(.inCall)

        XCTAssertEqual(mockCall.ringStateRequests, ["ring-session"])
        XCTAssertEqual(mockCoordinatorClient.timesCalled(.rejectCall), 0)
        XCTAssertEqual(mockCall.timesCalled(.join), 1)
        XCTAssertEqual(mockCall.timesCalled(.leave), 0)
    }

    func test_outgoingCall_sessionChangesDuringHangUp_doesNotLeaveReplacement() async {
        await prepare()
        defer { mockCall.onGetRingState = nil }
        mockCall.state.createdBy = firstUser.user
        mockCall.state.session = .dummy(id: "ring-session")
        streamVideo.state.ringingCall = mockCall
        mockCall.stubbedFunction[.reject] = nil
        let refreshed = expectation(description: "Ring state refresh completed")
        mockCall.onGetRingState = { [mockCall] in
            await MainActor.run { mockCall?.state.session = .dummy(id: "replacement") }
            refreshed.fulfill()
        }
        subject.setActiveCall(mockCall)
        subject.setCallingState(.outgoing)
        let leftReplacement = expectation(description: "Must not leave replacement session")
        leftReplacement.isInverted = true
        let subscription = subject.$callingState.dropFirst().sink {
            if $0 == .idle { leftReplacement.fulfill() }
        }

        subject.hangUp()

        await fulfillment(of: [refreshed, leftReplacement], timeout: 0.5)
        XCTAssertEqual(mockCall.timesCalled(.leave), 0)
        XCTAssertEqual(mockCall.state.session?.id, "replacement")
        subscription.cancel()
    }

    func test_outgoingCall_rejectedAgainWhileRejecting_rejectsOnce() async throws {
        await prepare()
        subject.startCall(
            callType: .default,
            callId: callId,
            members: participants,
            ring: true
        )
        await assertCallingState(.outgoing)
        mockCall.waitForRejectToResume = true

        processRejectedEvent()
        await fulfilmentInMainActor { self.mockCall.timesCalled(.reject) == 1 }
        processRejectedEvent()
        // Let the second event arrive while the first rejection is pending.
        await wait(for: 0.5)
        mockCall.resumeReject()

        await assertCallingState(.idle)
        XCTAssertEqual(mockCall.timesCalled(.reject), 1)
    }

    func test_outgoingCall_rejectedEventThreeParticipants() async throws {
        // Given
        await prepare()
        let threeParticipants: [Member] = participants + [thirdUser]
        subject.startCall(
            callType: .default,
            callId: callId,
            members: threeParticipants,
            ring: true
        )
        await assertCallingState(.outgoing)

        // When
        streamVideo.process(
            .coordinatorEvent(
                .typeCallRejectedEvent(.dummy(
                    call: .dummy(
                        cid: cId,
                        session: .dummy(
                            rejectedBy: [secondUser.userId: Date()]
                        )
                    ),
                    callCid: cId,
                    createdAt: Date(),
                    user: secondUser.user.toUserResponse()
                ))
            )
        )
        await wait(for: 1.0)
        await assertCallingState(.outgoing)
        streamVideo.process(
            .coordinatorEvent(
                .typeCallRejectedEvent(.dummy(
                    call: .dummy(
                        cid: cId,
                        session: .dummy(
                            rejectedBy: [thirdUser.userId: Date()]
                        )
                    ),
                    callCid: cId,
                    createdAt: Date(),
                    user: secondUser.user.toUserResponse()
                ))
            )
        )

        // Then
        await assertCallingState(.idle)
    }

    func test_outgoingCall_callCreatedPriorToStarting_rejectedEventFromOneParticipantCallRemainsOngoing() async throws {
        // Given
        let memberResponses = (participants + [thirdUser]).map {
            MemberResponse(
                createdAt: .init(),
                custom: [:],
                updatedAt: .init(),
                user: .dummy(id: $0.id),
                userId: $0.userId
            )
        }
        mockCoordinatorClient.stub(
            for: .getOrCreateCall,
            with: GetOrCreateCallResponse(
                call: .dummy(
                    cid: callCid(from: callId, callType: callType),
                    settings: .dummy(ring: .dummy(autoCancelTimeoutMs: 15000))
                ),
                created: true,
                duration: "",
                members: memberResponses,
                ownCapabilities: []
            )
        )
        await prepare()
        mockCall.stub(for: .create, with: ()) // We stub with something irrelevant to cause the mock to forward to super the request
        streamVideo.state.connection = .connected

        subject.startCall(
            callType: .default,
            callId: callId,
            members: [],
            ring: true
        )
        await assertCallingState(.outgoing)

        // When
        streamVideo.process(
            .coordinatorEvent(
                .typeCallRejectedEvent(.dummy(
                    call: .dummy(
                        cid: cId,
                        session: .dummy(
                            rejectedBy: [secondUser.userId: Date()]
                        )
                    ),
                    callCid: cId,
                    createdAt: Date(),
                    user: secondUser.user.toUserResponse()
                ))
            )
        )
        await wait(for: 1.0)
        await assertCallingState(.outgoing)
    }

    func test_outgoingCall_callEndedEvent() async throws {
        // Given
        await prepare()
        subject.startCall(
            callType: .default,
            callId: callId,
            members: participants,
            ring: true
        )
        await assertCallingState(.outgoing)

        // When
        streamVideo.process(
            .coordinatorEvent(
                .typeCallEndedEvent(
                    .init(
                        call: .dummy(cid: cId),
                        callCid: cId,
                        createdAt: .init(),
                        user: .dummy()
                    )
                )
            )
        )

        // Then
        await assertCallingState(.idle)
        XCTAssertEqual(mockCall.leaveInitiators.first, .remoteEvent)
        XCTAssertEqual(
            mockCall.recordedInputPayload(String.self, for: .leave)?.first,
            "call.ended"
        )
    }

    func test_outgoingCall_blockEventCurrentUser() async throws {
        // Given
        await prepare()
        subject.startCall(
            callType: .default,
            callId: callId,
            members: participants,
            ring: true
        )
        await assertCallingState(.outgoing)

        // When
        streamVideo.process(
            .coordinatorEvent(
                .typeBlockedUserEvent(
                    .init(
                        callCid: cId,
                        createdAt: .init(),
                        user: .dummy(id: firstUser.userId)
                    )
                )
            )
        )

        // Then
        await assertCallingState(.idle)
    }

    func test_outgoingCall_blockEventOtherUser() async throws {
        // Given
        await prepare()
        subject.startCall(
            callType: .default,
            callId: callId,
            members: participants,
            ring: true
        )
        await assertCallingState(.outgoing)

        // When
        streamVideo.process(
            .coordinatorEvent(
                .typeBlockedUserEvent(
                    .init(
                        callCid: cId,
                        createdAt: .init(),
                        user: .dummy(id: secondUser.userId)
                    )
                )
            )
        )

        // Then
        await assertCallingState(.outgoing, delay: 1)
    }

    func test_outgoingCall_hangUp() async throws {
        // Given
        await prepare()
        subject.startCall(
            callType: .default,
            callId: callId,
            members: participants,
            ring: true
        )
        await assertCallingState(.outgoing)

        // When
        subject.hangUp()

        // Then
        await assertCallingState(.idle)
    }

    /// Regression for caller hang-up while `create(ring:)` is still in flight:
    /// the callee must still receive a cancel.
    func test_outgoing_call_hang_up_during_create_rejects_after_create_completes() async throws {
        // Given
        await prepare()
        mockCall.waitForCreateToResume = true
        let createStarted = expectation(description: "create started")
        mockCall.onCreateStarted = { @Sendable in createStarted.fulfill() }

        subject.startCall(
            callType: .default,
            callId: callId,
            members: participants,
            ring: true
        )
        await assertCallingState(.outgoing)
        await fulfillment(of: [createStarted], timeout: defaultTimeout)

        // When: hang up while create(ring:) is still in flight. Hang-up defers
        // the cancel to the create path, so nothing is rejected yet and these
        // synchronous checks still observe the outgoing state.
        subject.hangUp()
        // The first session belongs to this create, not a replacement call.
        mockCall.state.session = .dummy(id: "first-session")
        // Even though the reject will fail, the leaveCall should be completed
        await assertCallingState(.idle)
        XCTAssertEqual(
            mockCall.successfulRejectCount,
            0,
            "Reject must not succeed before create finishes."
        )

        mockCall.resumeCreate()

        await fulfilmentInMainActor { self.mockCall.successfulRejectCount == 1 }
        let reason = try XCTUnwrap(
            mockCall.recordedInputPayload(String.self, for: .reject)?.first
        )
        XCTAssertEqual(reason, RejectCallRequest.Reason.cancel)
    }

    func test_outgoingCall_hangUpWithReason_forwardsReasonToCallLeave() async throws {
        // Given
        await prepare()
        subject.startCall(
            callType: .default,
            callId: callId,
            members: participants,
            ring: true
        )
        await assertCallingState(.outgoing)
        let expectedReason = "user-ended"

        // When
        subject.hangUp(reason: expectedReason)

        // Then
        await assertCallingState(.idle)
        XCTAssertEqual(mockCall.leaveInitiators.first, .user)
        XCTAssertEqual(
            mockCall.recordedInputPayload(String.self, for: .leave)?.first,
            expectedReason
        )
    }

    func test_outgoingCall_ringTimeout() async throws {
        // Given
        let ringTimeoutSeconds = 3
        await prepare(ringTimeOut: ringTimeoutSeconds * 1000)
        subject.startCall(
            callType: .default,
            callId: callId,
            members: participants,
            ring: true
        )
        await assertCallingState(.outgoing)

        // Then
        await assertCallingState(.idle, timeout: TimeInterval(ringTimeoutSeconds + 1 * 1000))
        XCTAssertEqual(mockCall.leaveInitiators.first, .sdkError)
        XCTAssertEqual(
            mockCall.recordedInputPayload(String.self, for: .leave)?.first,
            "ringTimeout"
        )
    }

    // MARK: - Incoming

    func test_incomingCall_acceptCall() async throws {
        // Given
        await prepareIncomingCallScenario()

        // When
        subject.acceptCall(callType: callType, callId: callId)

        // Then
        await assertCallingState(.inCall)
    }

    func test_incomingCall_acceptCall_updatesCallingStateToJoiningBeforeInCall() async throws {
        // Given
        await prepareIncomingCallScenario()
        let joiningStateExpectation = expectation(
            description: "CallingState becomes joining"
        )
        joiningStateExpectation.assertForOverFulfill = false
        var cancellable: AnyCancellable?

        // Capture the transient state because `acceptCall` continues into the
        // async `enterCall` flow immediately after the acceptance request.
        cancellable = subject.$callingState
            .dropFirst()
            .sink { state in
                if state == .joining {
                    joiningStateExpectation.fulfill()
                }
            }
        defer { cancellable?.cancel() }

        // When
        subject.acceptCall(callType: callType, callId: callId)

        // Then
        await fulfillment(of: [joiningStateExpectation], timeout: defaultTimeout)
        await assertCallingState(.inCall)
    }

    func test_incomingCall_acceptCall_usesPeerConnectionReadinessAwarePolicy() async throws {
        await prepareIncomingCallScenario()

        subject.acceptCall(callType: callType, callId: callId)

        await assertCallingState(.inCall)

        let recordedInput = try XCTUnwrap(mockCall.stubbedFunctionInput[.join]?.first)
        switch recordedInput {
        case let .join(_, _, _, _, _, policy):
            switch policy {
            case .default:
                XCTFail()
            case .peerConnectionReadinessAware:
                XCTAssertTrue(true)
            }
        default:
            XCTFail()
        }
    }

    func test_incomingCall_acceptedElsewhere_dismissesAndStopsRingingWithoutRejecting_() async throws {
        let ringTimeout: TimeInterval = 2
        await prepareIncomingCallScenario(ringTimeout: ringTimeout)
        XCTAssertNil(subject.call)
        XCTAssertNil(streamVideo.state.activeCall)
        let incomingDismissed = expectation(description: "Incoming UI dismissed")
        let dismissalObservation = subject.$callingState
            .filter { $0 == .idle }
            .first()
            .sink { _ in incomingDismissed.fulfill() }
        defer { dismissalObservation.cancel() }

        streamVideo.process(
            .coordinatorEvent(
                .typeCallAcceptedEvent(
                    .dummy(
                        callCid: cId,
                        user: firstUser.user.toUserResponse()
                    )
                )
            )
        )

        await fulfillment(of: [incomingDismissed], timeout: ringTimeout / 2)

        // A stale ringing timeout would reset the next call's microphone setting.
        subject.toggleMicrophoneEnabled()
        XCTAssertFalse(subject.callSettings.audioOn)
        let timeoutReset = expectation(description: "No ringing timeout after acceptance")
        timeoutReset.isInverted = true
        let observation = subject.$callSettings
            .filter(\.audioOn)
            .first()
            .sink { _ in timeoutReset.fulfill() }
        defer { observation.cancel() }

        await fulfillment(of: [timeoutReset], timeout: ringTimeout + 1)
        XCTAssertEqual(subject.callingState, .idle)
        XCTAssertFalse(subject.callSettings.audioOn)
        XCTAssertEqual(mockCall.timesCalled(.accept), 0)
        XCTAssertEqual(mockCall.timesCalled(.join), 0)
        XCTAssertEqual(mockCall.timesCalled(.reject), 0)
        XCTAssertEqual(mockCall.timesCalled(.leave), 0)
    }

    func test_incomingCall_directJoin_acceptEchoPreservesJoin_() async throws {
        await prepare()
        let callController = MockCallController()
        let call = Call(
            callType: callType,
            callId: callId,
            coordinatorClient: mockCoordinatorClient,
            callController: callController
        )
        streamVideo.stub(for: .call, with: call)
        let response = JoinCallResponse.dummy()
        callController.stub(for: .join, with: response)
        subject.callingState = .incoming(
            .init(
                id: callId,
                caller: secondUser.user,
                type: callType,
                members: participants,
                timeout: 10
            )
        )
        let joinStarted = expectation(description: "Join awaits the interceptor")
        let resumeJoin = CurrentValueSubject<Bool, Never>(false)
        let interceptor = CallJoinInterceptor_Mock { _ in
            joinStarted.fulfill()
            _ = try await resumeJoin.filter { $0 }
                .nextValue(timeout: defaultTimeout * 2)
        }
        defer {
            resumeJoin.send(true)
            call.leave()
        }

        let joiningTask = Task {
            try await call.join(joinInterceptor: interceptor)
        }
        await fulfillment(of: [joinStarted], timeout: defaultTimeout)
        XCTAssertNil(streamVideo.state.activeCall)

        let incomingDismissed = expectation(description: "Incoming UI dismissed")
        let observation = subject.$callingState
            .filter { $0 == .idle }
            .first()
            .sink { _ in incomingDismissed.fulfill() }
        defer { observation.cancel() }

        streamVideo.process(
            .coordinatorEvent(
                .typeCallAcceptedEvent(
                    .dummy(
                        callCid: cId,
                        user: firstUser.user.toUserResponse()
                    )
                )
            )
        )

        await fulfillment(
            of: [incomingDismissed],
            timeout: defaultTimeout / 2
        )
        XCTAssertEqual(subject.callingState, .idle)
        resumeJoin.send(true)
        let joinedResponse = try await joiningTask.value
        XCTAssertEqual(joinedResponse, response)
        XCTAssertTrue(streamVideo.state.activeCall === call)
        XCTAssertEqual(callController.timesCalled(.join), 1)
        XCTAssertEqual(callController.timesCalled(.leave), 0)
    }

    func test_incomingCall_sameUserAcceptedAnotherCall_callingStateShouldRemainIncoming() async throws {
        // Given
        await prepareIncomingCallScenario()
        let callingState = subject.callingState

        // When
        streamVideo.process(
            .coordinatorEvent(
                .typeCallAcceptedEvent(
                    .dummy(
                        callCid: "\(callType):\(String.unique)",
                        user: firstUser.user.toUserResponse()
                    )
                )
            )
        )

        // Then
        await assertCallingState(callingState, delay: 1)
    }

    func test_incomingCall_anotherUserAcceptedThisCall_callingStateShouldRemainIncoming() async throws {
        // Given
        await prepareIncomingCallScenario()
        let callingState = subject.callingState

        // When
        streamVideo.process(
            .coordinatorEvent(
                .typeCallAcceptedEvent(
                    .dummy(
                        callCid: cId,
                        user: Member(userId: .unique).user.toUserResponse()
                    )
                )
            )
        )

        // Then
        await assertCallingState(callingState, delay: 1)
    }

    func test_incomingCall_acceptedAnotherCallElsewhere_callingStateShouldRemainInCall() async throws {
        // Given
        await prepareIncomingCallScenario()
        let callingState = subject.callingState

        // When
        streamVideo.process(
            .coordinatorEvent(
                .typeCallAcceptedEvent(
                    .dummy(
                        callCid: "\(callType):\(String.unique)",
                        user: Member(userId: .unique).user.toUserResponse()
                    )
                )
            )
        )

        // Then
        await assertCallingState(callingState, delay: 1)
    }

    func test_incomingCall_rejectCall() async throws {
        // Given
        await prepareIncomingCallScenario()
        mockCall.stub(for: .reject, with: RejectCallResponse(duration: "0"))

        // When
        subject.rejectCall(callType: callType, callId: callId)

        // Then
        await assertCallingState(.idle)
    }

    func test_incomingCall_endCall() async throws {
        // Given
        await prepareIncomingCallScenario()

        // When
        streamVideo.process(
            .coordinatorEvent(
                .typeCallEndedEvent(
                    .init(
                        call: .dummy(cid: cId),
                        callCid: cId,
                        createdAt: .init(),
                        user: .dummy()
                    )
                )
            )
        )

        // Then
        await assertCallingState(.idle)
    }

    func test_incomingCall_creatorRejectsWhileAccepting_doesNotJoinAndReturnsToIdle() async throws {
        await prepareIncomingCallScenario()
        let (acceptGate, acceptContinuation) = AsyncStream<Void>.makeStream()
        defer { acceptContinuation.finish() }
        let acceptStarted = expectation(description: "Accept started")
        let acceptFinished = expectation(description: "Accept finished")
        mockCall.onAccept = {
            acceptStarted.fulfill()
            for await _ in acceptGate {}
            acceptFinished.fulfill()
        }

        subject.acceptCall(callType: callType, callId: callId)
        await fulfillment(of: [acceptStarted], timeout: defaultTimeout)

        processCreatorRejectedEvent()

        await assertCallingState(.idle)
        XCTAssertEqual(mockCall.timesCalled(.leave), 1)

        acceptContinuation.finish()
        await fulfillment(of: [acceptFinished], timeout: defaultTimeout)
        await flushMainQueue()

        XCTAssertEqual(mockCall.timesCalled(.join), 0)
        XCTAssertEqual(subject.callingState, .idle)
        XCTAssertNil(subject.call)
    }

    func test_incomingCall_creatorRejectsWhileAcceptingAfterAnotherInviteeAccepted_joinContinues() async throws {
        await prepareIncomingCallScenario()
        let (acceptGate, acceptContinuation) = AsyncStream<Void>.makeStream()
        defer { acceptContinuation.finish() }
        let acceptStarted = expectation(description: "Accept started")
        mockCall.onAccept = {
            acceptStarted.fulfill()
            for await _ in acceptGate {}
        }

        subject.acceptCall(callType: callType, callId: callId)
        await fulfillment(of: [acceptStarted], timeout: defaultTimeout)

        processCreatorRejectedEvent(acceptedBy: [thirdUser.id: Date()])
        await flushMainQueue()

        XCTAssertEqual(mockCall.timesCalled(.leave), 0)

        acceptContinuation.finish()
        await assertCallingState(.inCall)
        XCTAssertEqual(mockCall.timesCalled(.join), 1)
        XCTAssertEqual(mockCall.timesCalled(.leave), 0)
    }

    func test_incomingCall_secondAcceptOfSameCallCancelsStaleAccept() async throws {
        await prepareIncomingCallScenario()
        let (firstGate, firstContinuation) = AsyncStream<Void>.makeStream()
        let (secondGate, secondContinuation) = AsyncStream<Void>.makeStream()
        defer {
            firstContinuation.finish()
            secondContinuation.finish()
        }
        let firstStarted = expectation(description: "First accept started")
        let firstFinished = expectation(description: "First accept finished")
        let secondStarted = expectation(description: "Second accept started")
        mockCall.onAccept = {
            firstStarted.fulfill()
            for await _ in firstGate {}
            firstFinished.fulfill()
        }

        subject.acceptCall(callType: callType, callId: callId)
        await fulfillment(of: [firstStarted], timeout: defaultTimeout)

        mockCall.onAccept = {
            secondStarted.fulfill()
            for await _ in secondGate {}
        }
        subject.acceptCall(callType: callType, callId: callId)
        await fulfillment(of: [secondStarted], timeout: defaultTimeout)

        // Unblock the stale first accept; it must not join while the second
        // accept is still in flight on the same cached Call instance.
        firstContinuation.finish()
        await fulfillment(of: [firstFinished], timeout: defaultTimeout)
        await flushMainQueue()
        XCTAssertEqual(mockCall.timesCalled(.join), 0)

        secondContinuation.finish()
        await assertCallingState(.inCall)
        XCTAssertEqual(mockCall.timesCalled(.join), 1)
    }

    func test_incomingCall_creatorRejectsWhileJoining_leavesCallAndReturnsToIdle() async throws {
        await prepareIncomingCallScenario()
        mockCall.waitForJoinToResume = true
        let joinFinished = expectation(description: "Join finished")
        mockCall.onJoinFinished = { joinFinished.fulfill() }
        defer { mockCall.resumeJoin() }

        subject.acceptCall(callType: callType, callId: callId)
        await assertCallingState(.joining)
        await fulfilmentInMainActor { self.mockCall.timesCalled(.join) == 1 }

        processCreatorRejectedEvent(acceptedBy: [firstUser.id: Date()])

        await assertCallingState(.idle)
        XCTAssertEqual(mockCall.timesCalled(.leave), 1)
        XCTAssertNil(subject.call)

        mockCall.resumeJoin()
        await fulfillment(of: [joinFinished], timeout: defaultTimeout)
        await flushMainQueue()

        XCTAssertEqual(subject.callingState, .idle)
        XCTAssertNil(subject.call)
    }

    func test_incomingCall_creatorRejectsWhileJoiningAfterAnotherInviteeAccepted_joinContinues() async throws {
        await prepareIncomingCallScenario()
        mockCall.waitForJoinToResume = true
        defer { mockCall.resumeJoin() }

        subject.acceptCall(callType: callType, callId: callId)
        await assertCallingState(.joining)
        await fulfilmentInMainActor { self.mockCall.timesCalled(.join) == 1 }

        processCreatorRejectedEvent(
            acceptedBy: [thirdUser.id: Date(), firstUser.id: Date()]
        )
        await flushMainQueue()

        XCTAssertEqual(subject.callingState, .joining)
        XCTAssertEqual(mockCall.timesCalled(.leave), 0)

        mockCall.resumeJoin()
        await assertCallingState(.inCall)
        XCTAssertEqual(mockCall.timesCalled(.leave), 0)
    }

    func test_callKitJoin_creatorRejectsWhileJoining_callViewModelDoesNotLeaveCall() async throws {
        let callKitService = MockCallKitService()
        InjectedValues[\.callKitService] = callKitService
        callKitService.send(.joining(mockCall))
        subject = .init()
        await assertCallingState(.joining)

        processCreatorRejectedEvent()
        await flushMainQueue()

        XCTAssertEqual(subject.callingState, .joining)
        XCTAssertEqual(mockCall.timesCalled(.leave), 0)

        callKitService.send(.idle)
        await assertCallingState(.idle)
        await fulfilmentInMainActor { self.subject.call == nil }
    }

    // MARK: - Join

    func test_joinCall_success() async throws {
        // Given
        await prepare()

        // When
        subject.joinCall(callType: callType, callId: callId)

        // Then
        await assertCallingState(.inCall)
    }

    func test_joinCall_withHLSPlaybackEnabled_forwardsTheOptIn() async throws {
        await prepare()
        mockCall.resetRecords(for: .join)
        mockCall.recordedEnableHLSPlayback = []

        subject.joinCall(callType: callType, callId: callId, enableHLSPlayback: true)

        await fulfilmentInMainActor { self.mockCall.recordedEnableHLSPlayback == [true] }
    }

    func test_startCall_forwardsHighScalePublisherHint() async throws {
        await prepare()
        mockCall.resetRecords(for: .join)

        subject.startCall(
            callType: callType,
            callId: callId,
            members: participants,
            highScaleLivestreamPublisherHint: true
        )

        await fulfilmentInMainActor { self.mockCall.timesCalled(.join) == 1 }

        let joinPayload = try XCTUnwrap(
            mockCall
                .recordedInputPayload(
                    (
                        Bool,
                        CreateCallOptions?,
                        Bool,
                        Bool,
                        CallSettings?,
                        WebRTCJoinPolicy
                    ).self,
                    for: .join
                )?
                .last
        )

        XCTAssertEqual(joinPayload.1?.highScaleLivestreamPublisherHint, true)
    }

    func test_startCall_forwardsEncryptionSettings() async throws {
        await prepare()
        mockCall.resetRecords(for: .join)

        subject.startCall(
            callType: callType,
            callId: callId,
            members: participants,
            encryption: EncryptionSettingsRequest(mode: .autoOn)
        )

        await fulfilmentInMainActor { self.mockCall.timesCalled(.join) == 1 }

        let joinPayload = try XCTUnwrap(
            mockCall
                .recordedInputPayload(
                    (
                        Bool,
                        CreateCallOptions?,
                        Bool,
                        Bool,
                        CallSettings?,
                        WebRTCJoinPolicy
                    ).self,
                    for: .join
                )?
                .last
        )

        XCTAssertEqual(joinPayload.1?.settings?.encryption?.mode, .autoOn)
    }

    func test_joinCall_whenHangingUpWhileJoinIsInProgress_thenCallingStateDoesNotBecomeInCall() async throws {
        let joinStartedExpectation = expectation(
            description: "Join flow should start before hang up."
        )
        joinStartedExpectation.assertForOverFulfill = false

        let inCallExpectation = expectation(
            description: "CallingState should not become inCall after hang up."
        )
        inCallExpectation.isInverted = true
        inCallExpectation.assertForOverFulfill = false

        let delayedCall = MockCall(
            .dummy(
                callType: callType,
                callId: callId,
                coordinatorClient: mockCoordinatorClient
            )
        )
        delayedCall.waitForJoinToResume = true
        delayedCall.onJoinStarted = {
            joinStartedExpectation.fulfill()
        }
        delayedCall.onJoinResumed = { [weak self] call in
            await MainActor.run {
                self?.streamVideo.state.activeCall = call
            }
        }

        await prepare(call: delayedCall)

        var activeCallCancellable: AnyCancellable?
        var callingStateCancellable: AnyCancellable?

        activeCallCancellable = streamVideo
            .state
            .$activeCall
            .sink { [weak self] call in
                Task { @MainActor [weak self] in
                    self?.subject.setActiveCall(call)
                }
            }

        callingStateCancellable = subject
            .$callingState
            .dropFirst()
            .sink { state in
                if state == .inCall {
                    inCallExpectation.fulfill()
                }
            }

        defer {
            activeCallCancellable?.cancel()
            callingStateCancellable?.cancel()
        }

        subject.joinCall(callType: callType, callId: callId)

        await fulfillment(of: [joinStartedExpectation], timeout: defaultTimeout)

        subject.hangUp()
        await assertCallingState(.idle)

        delayedCall.resumeJoin()

        await fulfillment(of: [inCallExpectation], timeout: 1)
        await fulfilmentInMainActor { delayedCall.timesCalled(.leave) == 1 }
        await assertCallingState(.idle)
    }

    func test_joinAndRingCall_hangUpDuringJoin_reportsUserInitiator() async {
        await prepare()
        mockCall.waitForJoinToResume = true
        let joinStarted = expectation(description: "Join started")
        mockCall.onJoinStarted = { joinStarted.fulfill() }

        subject.joinAndRingCall(
            callType: callType,
            callId: callId,
            members: participants
        )
        await fulfillment(of: [joinStarted], timeout: defaultTimeout)

        subject.hangUp()

        XCTAssertEqual(mockCall.leaveInitiators.first, .user)
        mockCall.resumeJoin()
        await assertCallingState(.idle)
    }

    func test_joinAndRingCall_cancelledJoinCompletes_preservesNextJoin() async {
        await assertCancelledJoinPreservesNextJoin { callId in
            subject.joinAndRingCall(
                callType: callType,
                callId: callId,
                members: participants
            )
        }
    }

    func test_joinCall_cancelledJoinCompletes_preservesNextJoin() async {
        await assertCancelledJoinPreservesNextJoin { callId in
            subject.joinCall(callType: callType, callId: callId)
        }
    }

    func test_joinAndRingCall_joinsAndRingsMembers() async throws {
        // Given
        await prepare()
        mockCall.resetRecords(for: .join)
        mockCall.resetRecords(for: .ring)
        let thirdParticipant = try XCTUnwrap(thirdUser)
        let recipients: [Member] = participants + [thirdParticipant]
        let team = "test-team"
        let startsAt = Date(timeIntervalSince1970: 1_700_000_000)
        let maxDuration = 600
        let maxParticipants = 8
        let customData: [String: RawJSON] = ["topic": .string("demo")]
        let expectedOptions = CreateCallOptions(
            members: recipients.map(\.toMemberRequest),
            custom: customData,
            settings: CallSettingsRequest(
                limits: LimitsSettingsRequest(
                    maxDurationSeconds: maxDuration,
                    maxParticipants: maxParticipants
                )
            ),
            startsAt: startsAt,
            team: team
        )

        // When
        subject.joinAndRingCall(
            callType: callType,
            callId: callId,
            members: recipients,
            team: team,
            maxDuration: maxDuration,
            maxParticipants: maxParticipants,
            startsAt: startsAt,
            customData: customData,
            video: true
        )

        // Then
        XCTAssertEqual(subject.callingState, .outgoing)
        XCTAssertEqual(subject.outgoingCallMembers, recipients)

        await fulfilmentInMainActor { self.mockCall.timesCalled(.join) == 1 }
        let joinPayload = try XCTUnwrap(
            mockCall
                .recordedInputPayload(
                    (
                        Bool,
                        CreateCallOptions?,
                        Bool,
                        Bool,
                        CallSettings?,
                        WebRTCJoinPolicy
                    ).self,
                    for: .join
                )?
                .last
        )
        let (
            createFlag,
            options,
            ringFlag,
            notifyFlag,
            forwardedCallSettings,
            _
        ) = joinPayload
        XCTAssertTrue(createFlag)
        XCTAssertEqual(options, expectedOptions)
        XCTAssertFalse(ringFlag)
        XCTAssertFalse(notifyFlag)
        XCTAssertNil(forwardedCallSettings)

        await fulfilmentInMainActor { self.mockCall.timesCalled(.ring) == 1 }
        let ringRequest = try XCTUnwrap(
            mockCall
                .recordedInputPayload(RingCallRequest.self, for: .ring)?
                .last
        )
        XCTAssertEqual(
            ringRequest,
            RingCallRequest(
                membersIds: [secondUser.id, thirdParticipant.id],
                video: true
            )
        )
    }

    func test_joinAndRingCall_callJoinInterceptor_passesInterceptorToCall() async {
        let interceptor = CallJoinInterceptor_Mock()

        await prepare()
        subject.callJoinInterceptor = interceptor

        subject.joinAndRingCall(
            callType: callType,
            callId: callId,
            members: participants
        )

        await fulfilmentInMainActor { self.mockCall.recordedJoinInterceptors.count == 1 }

        let recordedInterceptor = mockCall.recordedJoinInterceptors.first as? CallJoinInterceptor_Mock
        XCTAssertTrue(recordedInterceptor === interceptor)
    }

    func test_joinAndRingCall_usesLocalCallSettingsOverrides() async throws {
        // Given
        await prepare()
        mockCall.resetRecords(for: .join)
        mockCall.resetRecords(for: .ring)
        subject.toggleMicrophoneEnabled()
        await fulfilmentInMainActor { self.subject.callSettings.audioOn == false }
        let expectedCallSettings = subject.callSettings

        // When
        subject.joinAndRingCall(
            callType: callType,
            callId: callId,
            members: participants
        )

        // Then
        XCTAssertEqual(subject.callingState, .outgoing)
        await fulfilmentInMainActor { self.mockCall.timesCalled(.join) == 1 }
        let joinPayload = try XCTUnwrap(
            mockCall
                .recordedInputPayload(
                    (
                        Bool,
                        CreateCallOptions?,
                        Bool,
                        Bool,
                        CallSettings?,
                        WebRTCJoinPolicy
                    ).self,
                    for: .join
                )?
                .last
        )
        let (_, _, _, _, forwardedCallSettings, _) = joinPayload
        XCTAssertEqual(forwardedCallSettings, expectedCallSettings)
        XCTAssertEqual(
            joinPayload.1?.members,
            participants.map(\.toMemberRequest)
        )

        await fulfilmentInMainActor { self.mockCall.timesCalled(.ring) == 1 }
    }

    // MARK: - EnterLobby

    func test_enterLobby_joinCall() async throws {
        // Given
        await prepare()

        // When
        subject.enterLobby(
            callType: callType,
            callId: callId,
            members: participants
        )
        await assertCallingState(
            .lobby(
                .init(
                    callId: callId,
                    callType: callType,
                    participants: participants
                )
            )
        )
        subject.joinCall(callType: callType, callId: callId)

        // Then
        await assertCallingState(.inCall)
    }

    func test_enterLobby_leaveCall() async throws {
        // Given
        await prepare()

        // When
        subject.enterLobby(
            callType: callType,
            callId: callId,
            members: participants
        )
        await assertCallingState(
            .lobby(
                .init(
                    callId: callId,
                    callType: callType,
                    participants: participants
                )
            )
        )
        subject.hangUp()

        // Then
        await assertCallingState(.idle)
    }

    // MARK: - Toggle media state

    func test_callSettings_toggleCamera() async throws {
        // Given
        await prepareMediaScenario()
        XCTAssertTrue(subject.callSettings.videoOn)

        // When
        subject.toggleCameraEnabled()

        // Then
        await fulfilmentInMainActor { self.subject.callSettings.videoOn == false }
    }

    func test_callSettings_toggleAudio() async throws {
        // Given
        await prepareMediaScenario()
        XCTAssertTrue(subject.callSettings.audioOn)

        // When
        subject.toggleMicrophoneEnabled()

        // Then
        await fulfilmentInMainActor { self.subject.callSettings.audioOn == false }
    }

    func test_callSettings_toggleCameraPosition() async throws {
        // Given
        await prepareMediaScenario()
        XCTAssertEqual(subject.callSettings.cameraPosition, .front)

        // When
        subject.toggleCameraPosition()

        // Then
        await fulfilmentInMainActor { self.subject.callSettings.cameraPosition == .back }
    }

    // MARK: - Events

    func test_inCall_participantEvents() async throws {
        // Given
        await prepare()
        subject.startCall(callType: callType, callId: callId, members: participants)
        await assertCallingState(.inCall)

        // When
        streamVideo.process(
            .coordinatorEvent(
                .typeCallSessionParticipantJoinedEvent(
                    .init(
                        callCid: cId,
                        createdAt: .init(),
                        participant: .dummy(userSessionId: "123"),
                        sessionId: "123"
                    )
                )
            )
        )

        // Then
        await fulfilmentInMainActor { self.subject.participantEvent != nil }
        await fulfilmentInMainActor { self.subject.participantEvent == nil }
    }

    func test_inCall_ringingCallEnds_activeCallRemainsJoined() async throws {
        // Given
        await prepare()
        subject.startCall(callType: callType, callId: callId, members: participants)
        await assertCallingState(.inCall)

        let newCallId = String.unique
        let cid = callCid(from: newCallId, callType: .default)
        // When
        streamVideo.process(
            .coordinatorEvent(
                .typeCallRingEvent(
                    .init(
                        call: .dummy(cid: cid),
                        callCid: cid,
                        createdAt: .init(),
                        members: [],
                        sessionId: .unique,
                        user: .dummy(),
                        video: true
                    )
                )
            )
        )
        streamVideo.process(
            .coordinatorEvent(
                .typeCallEndedEvent(
                    .init(
                        call: .dummy(cid: cid),
                        callCid: cid,
                        createdAt: .init()
                    )
                )
            )
        )

        // Then
        await assertCallingState(.inCall)
    }

    func test_inCall_participantJoinedAndLeft() async throws {
        // Given
        await prepare()
        subject.startCall(callType: callType, callId: callId, members: participants)
        await assertCallingState(.inCall)
        let newParticipant = CallParticipant.dummy()
        mockCall.state.participantsMap[newParticipant.sessionId] = newParticipant
        await fulfilmentInMainActor { self.subject.participants.first { $0.sessionId == newParticipant.sessionId } != nil }

        // When
        mockCall.state.participantsMap[newParticipant.sessionId] = nil

        // Then
        await fulfilmentInMainActor { self.subject.participants.first { $0.sessionId == newParticipant.sessionId } == nil }
    }

    func test_inCall_changeTrackVisibility() async throws {
        // Given
        await prepare()
        subject.startCall(callType: callType, callId: callId, members: participants)
        await assertCallingState(.inCall)
        await fulfilmentInMainActor {
            self
                .subject
                .participants
                .first { $0.sessionId == self.secondUser.id && $0.showTrack == false } == nil
        }

        // When
        subject.changeTrackVisibility(for: .dummy(userId: secondUser.id, sessionId: secondUser.id), isVisible: true)

        // Then
        await fulfilmentInMainActor {
            self
                .subject
                .participants
                .first { $0.sessionId == self.secondUser.id && $0.showTrack == true } == nil
        }
    }

    func test_pinParticipant_manualLayoutChange() async throws {
        // Given
        await prepare()
        subject.startCall(callType: callType, callId: callId, members: participants)
        await assertCallingState(.inCall)
        XCTAssertEqual(subject.participantsLayout, .grid)

        // When
        subject.update(participantsLayout: .fullScreen)

        // Then
        await fulfilmentInMainActor {
            self.subject.participantsLayout == .fullScreen
        }
    }

    // MARK: - Participants

    func test_participants_layoutIsGrid_validateAllVariants() async throws {
        try await assertParticipantScenarios([
            .init(
                callParticipantsCount: 2,
                participantsLayout: .grid,
                isLocalScreenSharing: false,
                isRemoteScreenSharing: false,
                expectedCount: 1
            ),
            .init(
                callParticipantsCount: 2,
                participantsLayout: .grid,
                isLocalScreenSharing: true,
                isRemoteScreenSharing: false,
                expectedCount: 1
            ),
            .init(
                callParticipantsCount: 2,
                participantsLayout: .grid,
                isLocalScreenSharing: false,
                isRemoteScreenSharing: true,
                expectedCount: 1
            ),

            .init(
                callParticipantsCount: 3,
                participantsLayout: .grid,
                isLocalScreenSharing: false,
                isRemoteScreenSharing: false,
                expectedCount: 2
            ),
            .init(
                callParticipantsCount: 3,
                participantsLayout: .grid,
                isLocalScreenSharing: true,
                isRemoteScreenSharing: false,
                expectedCount: 2
            ),
            .init(
                callParticipantsCount: 3,
                participantsLayout: .grid,
                isLocalScreenSharing: false,
                isRemoteScreenSharing: true,
                expectedCount: 2
            ),

            .init(
                callParticipantsCount: 4,
                participantsLayout: .grid,
                isLocalScreenSharing: false,
                isRemoteScreenSharing: false,
                expectedCount: 4
            ),
            .init(
                callParticipantsCount: 4,
                participantsLayout: .grid,
                isLocalScreenSharing: true,
                isRemoteScreenSharing: false,
                expectedCount: 4
            ),
            .init(
                callParticipantsCount: 4,
                participantsLayout: .grid,
                isLocalScreenSharing: false,
                isRemoteScreenSharing: true,
                expectedCount: 4
            )
        ])
    }

    func test_participants_layoutIsSpotlight_validateAllVariants() async throws {
        try await assertParticipantScenarios([
            .init(
                callParticipantsCount: 2,
                participantsLayout: .spotlight,
                isLocalScreenSharing: false,
                isRemoteScreenSharing: false,
                expectedCount: 2
            ),
            .init(
                callParticipantsCount: 2,
                participantsLayout: .spotlight,
                isLocalScreenSharing: true,
                isRemoteScreenSharing: false,
                expectedCount: 2
            ),
            .init(
                callParticipantsCount: 2,
                participantsLayout: .spotlight,
                isLocalScreenSharing: false,
                isRemoteScreenSharing: true,
                expectedCount: 2
            ),

            .init(
                callParticipantsCount: 3,
                participantsLayout: .spotlight,
                isLocalScreenSharing: false,
                isRemoteScreenSharing: false,
                expectedCount: 3
            ),
            .init(
                callParticipantsCount: 3,
                participantsLayout: .spotlight,
                isLocalScreenSharing: true,
                isRemoteScreenSharing: false,
                expectedCount: 3
            ),
            .init(
                callParticipantsCount: 3,
                participantsLayout: .spotlight,
                isLocalScreenSharing: false,
                isRemoteScreenSharing: true,
                expectedCount: 3
            ),

            .init(
                callParticipantsCount: 4,
                participantsLayout: .spotlight,
                isLocalScreenSharing: false,
                isRemoteScreenSharing: false,
                expectedCount: 4
            ),
            .init(
                callParticipantsCount: 4,
                participantsLayout: .spotlight,
                isLocalScreenSharing: true,
                isRemoteScreenSharing: false,
                expectedCount: 4
            ),
            .init(
                callParticipantsCount: 4,
                participantsLayout: .spotlight,
                isLocalScreenSharing: false,
                isRemoteScreenSharing: true,
                expectedCount: 4
            )
        ])
    }

    func test_participants_layoutIsFullscreen_validateAllVariants() async throws {
        try await assertParticipantScenarios([
            .init(
                callParticipantsCount: 2,
                participantsLayout: .fullScreen,
                isLocalScreenSharing: false,
                isRemoteScreenSharing: false,
                expectedCount: 2
            ),
            .init(
                callParticipantsCount: 2,
                participantsLayout: .fullScreen,
                isLocalScreenSharing: true,
                isRemoteScreenSharing: false,
                expectedCount: 2
            ),
            .init(
                callParticipantsCount: 2,
                participantsLayout: .fullScreen,
                isLocalScreenSharing: false,
                isRemoteScreenSharing: true,
                expectedCount: 2
            ),

            .init(
                callParticipantsCount: 3,
                participantsLayout: .fullScreen,
                isLocalScreenSharing: false,
                isRemoteScreenSharing: false,
                expectedCount: 3
            ),
            .init(
                callParticipantsCount: 3,
                participantsLayout: .fullScreen,
                isLocalScreenSharing: true,
                isRemoteScreenSharing: false,
                expectedCount: 3
            ),
            .init(
                callParticipantsCount: 3,
                participantsLayout: .fullScreen,
                isLocalScreenSharing: false,
                isRemoteScreenSharing: true,
                expectedCount: 3
            ),

            .init(
                callParticipantsCount: 4,
                participantsLayout: .fullScreen,
                isLocalScreenSharing: false,
                isRemoteScreenSharing: false,
                expectedCount: 4
            ),
            .init(
                callParticipantsCount: 4,
                participantsLayout: .fullScreen,
                isLocalScreenSharing: true,
                isRemoteScreenSharing: false,
                expectedCount: 4
            ),
            .init(
                callParticipantsCount: 4,
                participantsLayout: .fullScreen,
                isLocalScreenSharing: false,
                isRemoteScreenSharing: true,
                expectedCount: 4
            )
        ])
    }

    // MARK: - Move to foreground

    func test_applicationDidBecomeActive_activatesAllTracksRequired() async throws {
        // Given
        let mockApplicationStateAdapter: MockAppStateAdapter! = .init()
        InjectedValues[\.applicationStateAdapter] = mockApplicationStateAdapter
        await prepare()
        subject.startCall(callType: callType, callId: callId, members: participants)
        await assertCallingState(.inCall)
        let peerConnectionFactory = PeerConnectionFactory.build(
            audioProcessingModule: MockAudioProcessingModule.shared
        )
        let trackA = try XCTUnwrap(
            RTCVideoTrack.dummy(
                kind: .video,
                peerConnectionFactory: peerConnectionFactory
            ) as? RTCVideoTrack
        )
        let trackB = try XCTUnwrap(
            RTCVideoTrack.dummy(
                kind: .video,
                peerConnectionFactory: peerConnectionFactory
            ) as? RTCVideoTrack
        )
        let trackC = try XCTUnwrap(
            RTCVideoTrack.dummy(
                kind: .video,
                peerConnectionFactory: peerConnectionFactory
            ) as? RTCVideoTrack
        )
        trackA.isEnabled = false
        trackB.isEnabled = false
        trackC.isEnabled = false

        mockCall.state.participantsMap = [
            CallParticipant.dummy(id: mockCall.state.sessionId), // Local participant
            CallParticipant.dummy(hasVideo: true, track: trackA),
            CallParticipant.dummy(hasVideo: true, track: trackB),
            CallParticipant.dummy(hasVideo: false, track: trackC)
        ].reduce(into: [String: CallParticipant]()) { $0[$1.id] = $1 }
        await fulfilmentInMainActor { self.subject.participants.count == 4 }

        // When
        mockApplicationStateAdapter.stubbedState = .background
        mockApplicationStateAdapter.stubbedState = .foreground

        // Then
        await fulfillment { trackA.isEnabled && trackB.isEnabled && !trackC.isEnabled }
    }

    // MARK: - startScreensharing

    func test_startScreensharing_broadcast_pictureInPictureRemainsActive() async {
        // Given
        await prepare()
        subject.isPictureInPictureEnabled = true

        // When
        subject.startScreensharing(type: .broadcast)

        // Then
        await wait(for: 0.5)
        XCTAssertTrue(subject.isPictureInPictureEnabled)
    }

    func test_startScreensharing_inApp_pictureInPictureGetsDisabled() async {
        // Given
        await prepare()
        subject.isPictureInPictureEnabled = true

        // When
        subject.startScreensharing(type: .inApp)

        // Then
        await wait(for: 0.5)
        XCTAssertFalse(subject.isPictureInPictureEnabled)
    }

    // MARK: - leaveCall

    func test_leaveCall_resetsCallSettings() async {
        // Given
        await prepare()
        subject.startCall(
            callType: callType,
            callId: callId,
            members: participants
        )
        await assertCallingState(.inCall)
        subject.toggleMicrophoneEnabled()
        await fulfilmentInMainActor { self.subject.callSettings.audioOn == false }
        subject.toggleAudioOutput()
        await fulfilmentInMainActor { self.subject.callSettings.audioOutputOn == false }

        // When
        subject.hangUp()

        // Then
        await assertCallingState(.idle)
        XCTAssertTrue(subject.callSettings.audioOn)
        XCTAssertTrue(subject.callSettings.audioOutputOn)
        XCTAssertFalse(subject.localCallSettingsChange)
    }

    // MARK: - Private helpers

    private func processAcceptedEvent() {
        streamVideo.process(
            .coordinatorEvent(
                .typeCallAcceptedEvent(
                    .dummy(
                        callCid: cId,
                        user: secondUser.user.toUserResponse()
                    )
                )
            )
        )
    }

    private func processCreatorRejectedEvent(
        acceptedBy: [String: Date] = [:]
    ) {
        streamVideo.process(
            .coordinatorEvent(
                .typeCallRejectedEvent(
                    .dummy(
                        call: .dummy(
                            cid: cId,
                            createdBy: secondUser.user.toUserResponse(),
                            id: callId,
                            session: .dummy(
                                acceptedBy: acceptedBy,
                                rejectedBy: [secondUser.userId: Date()]
                            ),
                            type: callType
                        ),
                        callCid: cId,
                        user: secondUser.user.toUserResponse()
                    )
                )
            )
        )
    }

    private func flushMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    private func processRejectedEvent() {
        streamVideo.process(
            .coordinatorEvent(
                .typeCallRejectedEvent(.dummy(
                    call: .dummy(
                        cid: cId,
                        session: .dummy(
                            rejectedBy: [secondUser.userId: Date()]
                        )
                    ),
                    callCid: cId,
                    createdAt: Date(),
                    user: secondUser.user.toUserResponse()
                ))
            )
        )
    }

    private func assertCancelledJoinPreservesNextJoin(
        startJoin: (String) -> Void
    ) async {
        await prepare()
        let nextCall = MockCall(.dummy(callId: .unique))
        defer {
            nextCall.leave()
            nextCall.resumeJoin()
        }
        mockCall.waitForJoinToResume = true
        nextCall.waitForJoinToResume = true
        let firstJoinStarted = expectation(description: "First join started")
        let nextJoinStarted = expectation(description: "Next join started")
        mockCall.onJoinStarted = { firstJoinStarted.fulfill() }
        nextCall.onJoinStarted = { nextJoinStarted.fulfill() }

        startJoin(mockCall.callId)
        await fulfillment(of: [firstJoinStarted], timeout: defaultTimeout)
        subject.hangUp()
        streamVideo.stub(for: .call, with: nextCall)
        startJoin(nextCall.callId)
        await fulfillment(of: [nextJoinStarted], timeout: defaultTimeout)

        let becameIdle = expectation(description: "Next join was cleared")
        becameIdle.isInverted = true
        let cancellable = subject.$callingState
            .dropFirst()
            .filter { $0 == .idle }
            .sink { _ in becameIdle.fulfill() }

        mockCall.resumeJoin()
        await fulfillment(of: [becameIdle], timeout: 1)
        cancellable.cancel()

        subject.hangUp(reason: "next-hangup")
        XCTAssertEqual(nextCall.leaveInitiators, [.user])
        XCTAssertEqual(
            nextCall.recordedInputPayload(String.self, for: .leave)?.first,
            "next-hangup"
        )
        await assertCallingState(.idle)
    }

    private func prepare(
        call: MockCall? = nil,
        ringTimeOut: Int = (Int(defaultTimeout) + 1) * 1000,
        file: StaticString = #file,
        line: UInt = #line
    ) async {
        let call = call ?? mockCall!

        call.stub(
            for: .join,
            with: JoinCallResponse.dummy(
                call: .dummy(
                    cid: cId,
                    id: callId,
                    settings: .dummy(
                        ring: .dummy(autoCancelTimeoutMs: ringTimeOut)
                    ),
                    type: callType
                )
            )
        )
        call.stub(
            for: .create,
            with: CallResponse.dummy(
                cid: cId,
                id: callId,
                settings: .dummy(
                    ring: .dummy(autoCancelTimeoutMs: ringTimeOut)
                ),
                type: callType
            )
        )
        call.stub(
            for: .get,
            with: GetCallResponse.dummy(
                call: CallResponse.dummy(
                    cid: cId,
                    id: callId,
                    settings: .dummy(
                        ring: .dummy(autoCancelTimeoutMs: ringTimeOut)
                    ),
                    type: callType
                )
            )
        )
        call.stub(for: .reject, with: RejectCallResponse(duration: "0"))
        call.stub(
            for: .ring,
            with: RingCallResponse(
                duration: "0",
                membersIds: participants.map(\.id)
            )
        )

        streamVideo = .init(stubbedProperty: [:], stubbedFunction: [
            .call: call
        ])
        streamVideo.state.user = firstUser.user

        subject = .init()
    }

    private func prepareIncomingCallScenario(
        ringTimeout: TimeInterval = 10,
        file: StaticString = #file,
        line: UInt = #line
    ) async {
        // Given
        await prepare(file: file, line: line)
        mockCall.stub(for: .accept, with: AcceptCallResponse(duration: "0"))

        let ringEvent = CallRingEvent(
            call: .dummy(
                cid: cId,
                createdBy: secondUser.user.toUserResponse(),
                id: callId,
                settings: .dummy(ring: .dummy(autoCancelTimeoutMs: Int(ringTimeout * 1000))),
                type: callType
            ),
            callCid: cId,
            createdAt: .init(),
            members: [
                .init(createdAt: .init(), custom: [:], updatedAt: .init(), user: .dummy(id: firstUser.id), userId: firstUser.id)
            ],
            sessionId: .unique,
            user: secondUser.user.toUserResponse(),
            video: false
        )
        streamVideo.process(
            .coordinatorEvent(
                .typeCallRingEvent(
                    ringEvent
                )
            )
        )
        await assertCallingState(
            .incoming(
                .init(
                    id: callId,
                    caller: secondUser.user,
                    type: callType,
                    members: [firstUser, secondUser],
                    timeout: ringTimeout
                )
            ),
            file: file,
            line: line
        )
    }

    private func prepareMediaScenario(
        file: StaticString = #file,
        line: UInt = #line
    ) async {
        await prepare(file: file, line: line)
        subject.startCall(
            callType: callType,
            callId: callId,
            members: participants
        )

        await assertCallingState(.inCall, file: file, line: line)
    }

    private struct ParticipantsScenario {
        var callParticipantsCount: Int
        var participantsLayout: ParticipantsLayout
        var isLocalScreenSharing: Bool
        var isRemoteScreenSharing: Bool
        var expectedCount: Int
    }

    private func assertParticipantScenarios(
        _ scenarios: [ParticipantsScenario],
        file: StaticString = #file,
        line: UInt = #line
    ) async throws {
        for scenario in scenarios {
            try await assertParticipants(
                callParticipantsCount: scenario.callParticipantsCount,
                participantsLayout: scenario.participantsLayout,
                isLocalScreenSharing: scenario.isLocalScreenSharing,
                isRemoteScreenSharing: scenario.isRemoteScreenSharing,
                expectedCount: scenario.expectedCount,
                file: file,
                line: line
            )
        }
    }

    private func assertParticipants(
        callParticipantsCount: Int,
        participantsLayout: ParticipantsLayout,
        isLocalScreenSharing: Bool,
        isRemoteScreenSharing: Bool,
        expectedCount: Int,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        await prepare(file: file, line: line)
        subject.startCall(callType: callType, callId: callId, members: participants)
        await assertCallingState(.inCall)
        let call = try XCTUnwrap(subject.call, file: file, line: line)

        let localParticipant = CallParticipant.dummy(
            id: call.state.sessionId,
            isScreenSharing: isLocalScreenSharing
        )

        let remoteCallParticipants = (0..<(callParticipantsCount - 1))
            .map { CallParticipant.dummy(id: "test-participant-\($0)") }

        if isLocalScreenSharing {
            subject.call?.state.screenSharingSession = .init(
                track: nil,
                participant: localParticipant
            )
        } else if isRemoteScreenSharing, let firstRemoteCallParticipant = remoteCallParticipants.first {
            subject.call?.state.screenSharingSession = .init(
                track: nil,
                participant: firstRemoteCallParticipant
            )
        }

        subject.update(participantsLayout: participantsLayout)
        subject.call?.state.participantsMap = ([localParticipant] + remoteCallParticipants)
            .reduce(into: [String: CallParticipant]()) { $0[$1.id] = $1 }

        await fulfilmentInMainActor(file: file, line: line) { self.subject.participants.count == expectedCount }
    }

    @MainActor
    private func assertCallingState(
        _ expected: CallingState,
        timeout: TimeInterval = defaultTimeout,
        delay: TimeInterval? = nil,
        file: StaticString = #file,
        line: UInt = #line
    ) async {
        if let delay {
            await wait(for: delay)
        }
        #if compiler(>=6.0)
        let message = "CallViewModel.callingState expected:\(expected) actual: \(subject.callingState)"
        await fulfilmentInMainActor(
            timeout: timeout,
            message,
            file: file,
            line: line
        ) { self.subject.callingState == expected }
        #else
        await fulfilmentInMainActor(
            timeout: timeout,
            file: file,
            line: line
        ) { self.subject.callingState == expected }
        #endif
    }
}

private final class CallJoinInterceptor_Mock: CallJoinIntercepting, @unchecked Sendable {
    private let onCallReadyToJoin: @Sendable (Call) async throws -> Void

    init(
        onCallReadyToJoin: @escaping @Sendable (Call) async throws -> Void = { _ in }
    ) {
        self.onCallReadyToJoin = onCallReadyToJoin
    }

    func callReadyToJoin(_ call: Call) async throws {
        try await onCallReadyToJoin(call)
    }
}

extension User {
    func toUserResponse() -> UserResponse {
        UserResponse(
            blockedUserIds: [],
            createdAt: Date(),
            custom: customData,
            id: id,
            image: imageURL?.absoluteString,
            language: "en",
            name: name,
            role: role,
            teams: [],
            updatedAt: Date()
        )
    }
}

extension Member {
    var userId: String { id }
}
