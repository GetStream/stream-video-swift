//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Combine
import Foundation
@testable import StreamVideo
@preconcurrency import XCTest

@MainActor
final class Call_Tests: StreamVideoTestCase, @unchecked Sendable {

    let callType = "default"
    let callId = "123"
    let callCid = "default:123"
    let userId = "test"
    let mockResponseBuilder = MockResponseBuilder()

    func test_reject_validationFails_doesNotSendReject() async {
        let (subject, coordinator) = makeOutgoingRing()
        let validator = MockOutgoingRingCancellationValidator()
        let expectedError = NSError(domain: "Validation", code: 1)
        validator.stub(for: .validate, with: expectedError)
        subject.outgoingRingCancellationValidator = validator
        defer { subject.outgoingRingCancellationValidator = OutgoingRingCancellationValidator() }

        do {
            try await subject.reject(reason: RejectCallRequest.Reason.cancel)
            XCTFail("A failed validation must prevent rejection.")
        } catch {
            XCTAssertEqual(error as NSError, expectedError)
        }

        XCTAssertEqual(validator.timesCalled(.validate), 1)
        XCTAssertEqual(coordinator.timesCalled(.rejectCall), 0)
        XCTAssertTrue(subject.ringStateRequests.isEmpty)
    }

    func test_reject_cancelRefreshFindsAcceptance_doesNotSendReject() async {
        let (subject, coordinator) = makeOutgoingRing(acceptedBy: ["callee": .now])

        do {
            try await subject.reject(reason: RejectCallRequest.Reason.cancel)
            XCTFail("An accepted outgoing call must not be cancelled.")
        } catch {
            XCTAssertTrue(error is ClientError)
        }

        XCTAssertEqual(coordinator.timesCalled(.rejectCall), 0)
        XCTAssertNotNil(subject.state.session?.acceptedBy["callee"])
    }

    func test_reject_nilReasonWithKnownAcceptance_doesNotSendReject() async {
        let (subject, coordinator) = makeOutgoingRing()
        subject.state.session = .dummy(acceptedBy: ["callee": .now], id: "ring-session")

        do {
            try await subject.reject()
            XCTFail("A missing reason must not bypass the acceptance check.")
        } catch {
            XCTAssertTrue(error is ClientError)
        }

        XCTAssertEqual(coordinator.timesCalled(.rejectCall), 0)
        XCTAssertTrue(subject.ringStateRequests.isEmpty)
    }

    func test_reject_sessionChangesDuringRefresh_doesNotSendReject() async {
        let (subject, coordinator) = makeOutgoingRing()
        defer { subject.onGetRingState = nil }
        subject.onGetRingState = {
            await MainActor.run { subject.state.session = .dummy(id: "replacement") }
        }

        do {
            try await subject.reject(reason: RejectCallRequest.Reason.cancel)
            XCTFail("An old cancellation must not reject a replacement session.")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }

        XCTAssertEqual(coordinator.timesCalled(.rejectCall), 0)
        XCTAssertEqual(subject.state.session?.id, "replacement")
    }

    func test_reject_acceptanceArrivesDuringRefresh_doesNotSendReject() async {
        let (subject, coordinator) = makeOutgoingRing()
        defer { subject.onGetRingState = nil }
        subject.onGetRingState = {
            await MainActor.run {
                subject.state.session = .dummy(acceptedBy: ["callee": .now], id: "ring-session")
            }
        }

        do {
            try await subject.reject(reason: RejectCallRequest.Reason.cancel)
            XCTFail("A stale ring response must not erase an acceptance.")
        } catch {
            XCTAssertTrue(error is ClientError)
        }

        XCTAssertEqual(coordinator.timesCalled(.rejectCall), 0)
        XCTAssertNotNil(subject.state.session?.acceptedBy["callee"])
    }

    func test_reject_callLeavesDuringRefresh_doesNotSendReject() async {
        let (subject, coordinator) = makeOutgoingRing()
        defer { subject.onGetRingState = nil }
        let didLeave = expectation(
            forNotification: Notification.Name(CallNotification.callEnded),
            object: subject
        )
        subject.onGetRingState = {
            subject.leave()
            await self.fulfillment(of: [didLeave], timeout: 2)
        }

        do {
            try await subject.reject(reason: RejectCallRequest.Reason.cancel)
            XCTFail("A pending cancellation must not outlive the call.")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }

        XCTAssertEqual(coordinator.timesCalled(.rejectCall), 0)
    }

    func test_reject_noCalleeAccepted_sendsCancel() async throws {
        let (subject, coordinator) = makeOutgoingRing()

        try await subject.reject(reason: RejectCallRequest.Reason.cancel)

        XCTAssertEqual(coordinator.timesCalled(.rejectCall), 1)
        let input = try XCTUnwrap(
            coordinator.recordedInputPayload((String, String, RejectCallRequest).self, for: .rejectCall)?.first
        )
        XCTAssertEqual(input.2.reason, RejectCallRequest.Reason.cancel)
    }

    private func makeOutgoingRing(acceptedBy: [String: Date] = [:]) -> (MockCall, MockDefaultAPI) {
        let coordinator = MockDefaultAPI()
        coordinator.stub(for: .rejectCall, with: RejectCallResponse(duration: "0"))
        let subject = MockCall(.dummy(coordinatorClient: coordinator))
        subject.state.createdBy = streamVideo.user
        subject.state.session = .dummy(id: "ring-session")
        subject.stub(for: .getRingState, with: GetCallRingStateResponse(
            acceptedBy: acceptedBy,
            callCid: subject.cId,
            createdByUserId: streamVideo.user.id,
            duration: "0",
            missedBy: [:],
            rejectedBy: [:],
            sessionId: "ring-session"
        ))

        return (subject, coordinator)
    }

    func test_reject_overlappingRefreshFinishesWhileRejecting_sharesResponse() async throws {
        try await assertOverlappingRejections(refreshCompletesIn: .rejecting)
    }

    func test_reject_overlappingRefreshFinishesAfterRejected_returnsCachedResponse() async throws {
        try await assertOverlappingRejections(refreshCompletesIn: .rejected)
    }

    private func assertOverlappingRejections(refreshCompletesIn stage: Call.StateMachine.Stage.ID) async throws {
        let (subject, coordinator) = makeOutgoingRing()
        let firstRefreshStarted = expectation(description: "First refresh started")
        let secondRefreshStarted = expectation(description: "Second refresh started")
        let rejectionSent = expectation(description: "Rejection reached coordinator")
        let completedBeforeResponse = stage == .rejecting
            ? expectation(description: "Second rejection must await the shared response")
            : nil
        completedBeforeResponse?.isInverted = true
        let (firstRefresh, releaseFirstRefresh) = AsyncStream<Void>.makeStream()
        let (secondRefresh, releaseSecondRefresh) = AsyncStream<Void>.makeStream()
        let (rejectionResponse, releaseRejectionResponse) = AsyncStream<Void>.makeStream()
        defer {
            releaseFirstRefresh.finish()
            releaseSecondRefresh.finish()
            releaseRejectionResponse.finish()
            subject.onGetRingState = nil
            coordinator.onRejectCall = nil
        }
        subject.onGetRingState = {
            firstRefreshStarted.fulfill()
            for await _ in firstRefresh { break }
        }
        coordinator.onRejectCall = {
            await MainActor.run { rejectionSent.fulfill() }
            for await _ in rejectionResponse { break }
        }
        let first = Task { try await subject.reject(reason: RejectCallRequest.Reason.cancel) }
        await fulfillment(of: [firstRefreshStarted], timeout: 2)
        subject.onGetRingState = {
            secondRefreshStarted.fulfill()
            for await _ in secondRefresh { break }
        }
        var responseReleased = false
        let second = Task {
            defer {
                if !responseReleased { completedBeforeResponse?.fulfill() }
            }
            return try await subject.reject()
        }
        await fulfillment(of: [secondRefreshStarted], timeout: 2)
        releaseFirstRefresh.finish()
        await fulfillment(of: [rejectionSent], timeout: 2)
        if stage == .rejected {
            responseReleased = true
            releaseRejectionResponse.finish()
            _ = await first.result
        }
        releaseSecondRefresh.finish()
        if let completedBeforeResponse {
            await fulfillment(of: [completedBeforeResponse], timeout: 0.2)
            responseReleased = true
            releaseRejectionResponse.finish()
        }
        let firstResult = await first.result
        let secondResult = await second.result

        XCTAssertEqual(try firstResult.get(), try secondResult.get())
        XCTAssertEqual(subject.ringStateRequests, ["ring-session", "ring-session"])
        XCTAssertEqual(coordinator.timesCalled(.rejectCall), 1)
    }

    // MARK: - UpdateState

    func test_updateState_fromCallAcceptedEvent() {
        // Given
        let call = streamVideo?.call(callType: callType, callId: callId)
        let callResponse = mockResponseBuilder.makeCallResponse(
            cid: callCid,
            acceptedBy: [userId: Date()]
        )
        let userResponse = mockResponseBuilder.makeUserResponse()
        let event = CallAcceptedEvent(
            call: callResponse,
            callCid: callCid,
            createdAt: Date(),
            user: userResponse
        )

        // When
        call?.state.updateState(from: .typeCallAcceptedEvent(event))

        // Then
        XCTAssert(call?.cId == callCid)
        XCTAssert(call?.state.session?.acceptedBy[userId] != nil)
        XCTAssert(call?.state.backstage == false)
        XCTAssert(call?.state.egress?.broadcasting == false)
        XCTAssert(call?.state.recordingState == .noRecording)
        XCTAssert(call?.state.session != nil)
    }

    func test_updateState_fromCallRejectedEvent() {
        // Given
        let call = streamVideo?.call(callType: callType, callId: callId)
        let callResponse = mockResponseBuilder.makeCallResponse(
            cid: callCid,
            rejectedBy: [userId: Date()]
        )
        let userResponse = mockResponseBuilder.makeUserResponse()
        let event = CallRejectedEvent(
            call: callResponse,
            callCid: callCid,
            createdAt: Date(),
            user: userResponse
        )

        // When
        call?.state.updateState(from: .typeCallRejectedEvent(event))

        // Then
        XCTAssert(call?.cId == callCid)
        XCTAssert(call?.state.session?.rejectedBy[userId] != nil)
        XCTAssert(call?.state.backstage == false)
        XCTAssert(call?.state.egress?.broadcasting == false)
        XCTAssert(call?.state.recordingState == .noRecording)
        XCTAssert(call?.state.session != nil)
    }

    func test_updateState_fromCallUpdatedEvent() {
        // Given
        let call = streamVideo?.call(callType: callType, callId: callId)
        let callResponse = mockResponseBuilder.makeCallResponse(
            cid: callCid
        )
        let event = CallUpdatedEvent(
            call: callResponse,
            callCid: callCid,
            capabilitiesByRole: [:],
            createdAt: Date()
        )

        // When
        call?.state.updateState(from: .typeCallUpdatedEvent(event))

        // Then
        XCTAssert(call?.cId == callCid)
        XCTAssert(call?.state.backstage == false)
        XCTAssert(call?.state.egress?.broadcasting == false)
        XCTAssert(call?.state.recordingState == .noRecording)
        XCTAssert(call?.state.session != nil)
    }

    func test_updateState_fromCallDeletedEvent() {
        // Given
        let call = streamVideo?.call(callType: callType, callId: callId)
        let endedAt = Date(timeIntervalSince1970: 100)
        let event = CallDeletedEvent(
            call: .dummy(cid: callCid, endedAt: endedAt),
            callCid: callCid,
            createdAt: Date()
        )

        // When
        call?.state.updateState(from: .typeCallDeletedEvent(event))

        // Then
        XCTAssertEqual(call?.state.endedAt, endedAt)
    }

    func test_updateState_fromRecordingStartedEvent() {
        // Given
        let call = streamVideo?.call(callType: callType, callId: callId)
        let event = CallRecordingStartedEvent(
            callCid: callCid,
            createdAt: Date(),
            egressId: "123",
            recordingType: .composite
        )

        // When
        call?.state.updateState(from: .typeCallRecordingStartedEvent(event))

        // Then
        XCTAssert(call?.state.recordingState == .recording)
    }

    func test_updateState_fromRecordingStoppedEvent() {
        // Given
        let call = streamVideo?.call(callType: callType, callId: callId)
        let event = CallRecordingStoppedEvent(
            callCid: callCid,
            createdAt: Date(),
            egressId: "123",
            recordingType: .composite
        )

        // When
        call?.state.updateState(from: .typeCallRecordingStoppedEvent(event))

        // Then
        XCTAssert(call?.state.recordingState == .noRecording)
    }

    func test_updateState_fromPermissionsEvent() {
        // Given
        let videoConfig = VideoConfig.dummy()
        let userResponse = mockResponseBuilder.makeUserResponse(id: "testuser")
        let defaultAPI = DefaultAPI(
            basePath: "https://example.com",
            transport: URLSessionTransport(urlSession: URLSession.shared),
            middlewares: [DefaultParams(apiKey: "key1")]
        )
        let callController = CallController_Mock(
            defaultAPI: defaultAPI,
            user: userResponse.toUser,
            callId: callId,
            callType: callType,
            apiKey: "key1",
            videoConfig: videoConfig,
            initialCallSettings: .default,
            cachedLocation: nil
        )
        let call = Call(
            callType: callType,
            callId: callId,
            coordinatorClient: defaultAPI,
            callController: callController
        )
        let event = UpdatedCallPermissionsEvent(
            callCid: callCid,
            createdAt: Date(),
            ownCapabilities: [.sendAudio],
            user: userResponse
        )

        // When
        call.state.updateState(from: .typeUpdatedCallPermissionsEvent(event))

        // Then
        XCTAssert(call.currentUserHasCapability(.sendAudio) == true)
        XCTAssert(call.currentUserHasCapability(.sendVideo) == false)
    }

    func test_updateState_fromPermissionsEvent_fromDifferentUser_doesNotUpdateOwnCapabilities() {
        let streamVideo = StreamVideo.mock(httpClient: HTTPClient_Mock())
        self.streamVideo = streamVideo
        let call = streamVideo.call(callType: callType, callId: callId)
        call.state.ownCapabilities = [.sendVideo]
        let userResponse = mockResponseBuilder.makeUserResponse(id: "other-user")
        let event = UpdatedCallPermissionsEvent(
            callCid: callCid,
            createdAt: Date(),
            ownCapabilities: [.sendAudio],
            user: userResponse
        )

        // When
        call.state.updateState(from: .typeUpdatedCallPermissionsEvent(event))

        // Then
        XCTAssert(call.state.ownCapabilities == [.sendVideo])
    }

    func test_updateState_fromPermissionsEvent_usesInitialStreamVideoSessionUser() {
        let streamVideo = StreamVideo.mock(httpClient: HTTPClient_Mock())
        self.streamVideo = streamVideo
        let call = streamVideo.call(callType: callType, callId: callId)
        let initialUserId = streamVideo.state.user.id
        let updatedUserId = "updated-user-id"
        streamVideo.state.user = User(id: updatedUserId)

        call.state.ownCapabilities = [.sendVideo]
        let userResponse = mockResponseBuilder.makeUserResponse(id: initialUserId)
        let event = UpdatedCallPermissionsEvent(
            callCid: callCid,
            createdAt: Date(),
            ownCapabilities: [.sendAudio],
            user: userResponse
        )

        // When
        call.state.updateState(from: .typeUpdatedCallPermissionsEvent(event))

        // Then
        XCTAssertEqual(call.state.ownCapabilities, [.sendAudio])
    }

    func test_updateState_fromCallResponse_usesTokenForRtmpStreamKey() {
        let streamVideo = StreamVideo.mock(
            httpClient: HTTPClient_Mock(),
            callController: CallController.dummy()
        )
        self.streamVideo = streamVideo
        let call = streamVideo.call(callType: callType, callId: callId)

        call.state.update(from: mockResponseBuilder.makeCallResponse(cid: callCid))

        XCTAssertEqual(call.state.ingress?.rtmp.streamKey, streamVideo.token.rawValue)
    }

    func test_updateState_fromCallResponse_usesUpdatedSessionTokenForRtmpStreamKey() {
        let tokenSubject = CurrentValueSubject<UserToken, Never>(
            UserToken(rawValue: "initial-stream-session-token")
        )
        let streamSession = StreamVideo.CallSession(
            user: .dummy(),
            token: UserToken(rawValue: "initial-stream-session-token"),
            tokenPublisher: tokenSubject.eraseToAnyPublisher()
        )
        let state = CallState(streamSession)

        state.update(from: mockResponseBuilder.makeCallResponse(cid: callCid))
        XCTAssertEqual(
            state.ingress?.rtmp.streamKey,
            "initial-stream-session-token"
        )

        tokenSubject.send(UserToken(rawValue: "refreshed-stream-session-token"))
        state.update(from: mockResponseBuilder.makeCallResponse(cid: callCid))
        XCTAssertEqual(
            state.ingress?.rtmp.streamKey,
            "refreshed-stream-session-token"
        )
    }

    func test_updateState_fromMemberAddedEvent() {
        // Given
        let call = streamVideo?.call(callType: callType, callId: callId)
        let callResponse = mockResponseBuilder.makeCallResponse(
            cid: callCid
        )
        let userId = "test"
        let member = mockResponseBuilder.makeMemberResponse(id: userId)
        let event = CallMemberAddedEvent(
            call: callResponse,
            callCid: callCid,
            createdAt: Date(),
            members: [member]
        )

        // When
        call?.state.updateState(from: .typeCallMemberAddedEvent(event))

        // Then
        XCTAssert(call?.state.members.first?.id == userId)
    }

    func test_updateState_fromMemberRemovedEvent() {
        // Given
        let userId = "test"
        let call = streamVideo?.call(callType: callType, callId: callId)
        call?.state.members = [Member(user: .init(id: userId), updatedAt: Date())]
        let callResponse = mockResponseBuilder.makeCallResponse(
            cid: callCid
        )
        let event = CallMemberRemovedEvent(
            call: callResponse,
            callCid: callCid,
            createdAt: Date(),
            members: [userId]
        )

        // When
        call?.state.updateState(from: .typeCallMemberRemovedEvent(event))

        // Then
        XCTAssert(call?.state.members.isEmpty == true)
    }

    func test_updateState_fromMemberUpdatedEvent() {
        // Given
        let userId = "test"
        let call = streamVideo?.call(callType: callType, callId: callId)
        let callResponse = mockResponseBuilder.makeCallResponse(
            cid: callCid
        )
        call?.state.members = [Member(user: .init(id: userId), updatedAt: Date())]
        let member = MemberResponse.dummy(
            user: .dummy(id: userId, name: "newname"),
            userId: userId
        )
        let event = CallMemberUpdatedEvent(
            call: callResponse,
            callCid: callCid,
            createdAt: Date(),
            members: [member]
        )

        // When
        call?.state.updateState(from: .typeCallMemberUpdatedEvent(event))

        // Then
        XCTAssert(call?.state.members.first?.user.name == "newname")
    }

    // MARK: - Transcriptions

    func test_updateState_fromTranscriptionStoppedEvent() async throws {
        try await assertUpdateState(
            with: [
                .init(
                    event: .typeCallTranscriptionStoppedEvent(
                        CallTranscriptionStoppedEvent(callCid: callCid, createdAt: .init(), egressId: .unique)
                    ),
                    keyPath: \.state.transcribing,
                    expected: false
                )
            ]
        )
    }

    func test_updateState_fromTranscriptionStartedEvent() async throws {
        try await assertUpdateState(
            with: [
                .init(
                    event: .typeCallTranscriptionStartedEvent(
                        CallTranscriptionStartedEvent(callCid: callCid, createdAt: .init(), egressId: .unique)
                    ),
                    keyPath: \.state.transcribing,
                    expected: true
                )
            ]
        )
    }

    func test_updateState_transcriptionStarted_fromTranscriptionFailedEvent() async throws {
        try await assertUpdateState(
            with: [
                .init(
                    event: .typeCallTranscriptionStartedEvent(
                        CallTranscriptionStartedEvent(callCid: callCid, createdAt: .init(), egressId: .unique)
                    ),
                    keyPath: \.state.transcribing,
                    expected: true
                ),
                .init(
                    event: .typeCallTranscriptionFailedEvent(
                        CallTranscriptionFailedEvent(callCid: callCid, createdAt: .init(), egressId: .unique)
                    ),
                    keyPath: \.state.transcribing,
                    expected: false
                )
            ]
        )
    }

    // MARK: - goLive

    // Deprecated so that calling the deprecated overload does not warn.
    @available(*, deprecated)
    func test_goLive_withStartRtmpBroadcasts_coordinatorWasCalledWithExpectedValues() async throws {
        let (call, mockCoordinatorClient) = makeCallWithMockCoordinator()

        _ = try? await call.goLive(startHls: true, startRtmpBroadcasts: true)

        let input = try XCTUnwrap(
            mockCoordinatorClient
                .recordedInputPayload(
                    (String, String, GoLiveRequest).self,
                    for: .goLive
                )?.first
        )
        XCTAssertEqual(call.callType, input.0)
        XCTAssertEqual(call.callId, input.1)
        XCTAssertEqual(input.2.startHls, true)
    }

    // MARK: - Frame recording

    func test_startFrameRecording_coordinatorWasCalledWithExpectedValues() async throws {
        let mockCoordinatorClient = MockDefaultAPIEndpoints()
        let call = Call(
            from: .init(call: .dummy(), members: [], ownCapabilities: []),
            coordinatorClient: mockCoordinatorClient,
            callController: .dummy(defaultAPI: mockCoordinatorClient)
        )
        let externalStorage = String.unique

        _ = try? await call.startFrameRecording(
            recordingExternalStorage: externalStorage
        )

        let input = try XCTUnwrap(
            mockCoordinatorClient
                .recordedInputPayload(
                    (String, String, StartFrameRecordingRequest).self,
                    for: .startFrameRecording
                )?.first
        )
        XCTAssertEqual(call.callType, input.0)
        XCTAssertEqual(call.callId, input.1)
        XCTAssertEqual(input.2.recordingExternalStorage, externalStorage)
    }

    func test_startFrameRecording_withoutExternalStorage_coordinatorWasCalledWithExpectedValues() async throws {
        let mockCoordinatorClient = MockDefaultAPIEndpoints()
        let call = Call(
            from: .init(call: .dummy(), members: [], ownCapabilities: []),
            coordinatorClient: mockCoordinatorClient,
            callController: .dummy(defaultAPI: mockCoordinatorClient)
        )

        _ = try? await call.startFrameRecording()

        let input = try XCTUnwrap(
            mockCoordinatorClient
                .recordedInputPayload(
                    (String, String, StartFrameRecordingRequest).self,
                    for: .startFrameRecording
                )?.first
        )
        XCTAssertNil(input.2.recordingExternalStorage)
    }

    func test_stopFrameRecording_coordinatorWasCalledWithExpectedValues() async throws {
        let mockCoordinatorClient = MockDefaultAPIEndpoints()
        let call = Call(
            from: .init(call: .dummy(), members: [], ownCapabilities: []),
            coordinatorClient: mockCoordinatorClient,
            callController: .dummy(defaultAPI: mockCoordinatorClient)
        )

        _ = try? await call.stopFrameRecording()

        let input = try XCTUnwrap(
            mockCoordinatorClient
                .recordedInputPayload(
                    (String, String).self,
                    for: .stopFrameRecording
                )?.first
        )
        XCTAssertEqual(call.callType, input.0)
        XCTAssertEqual(call.callId, input.1)
    }

    func test_updateState_fromFrameRecordingStartedEvent() async throws {
        try await assertUpdateState(
            with: [
                .init(
                    event: .typeCallFrameRecordingStartedEvent(
                        .init(
                            call: .dummy(),
                            callCid: callCid,
                            createdAt: .init(),
                            egressId: .unique
                        )
                    ),
                    keyPath: \.state.frameRecordingStatus,
                    expected: true
                )
            ]
        )
    }

    func test_updateState_frameRecordingStarted_fromFrameRecordingStoppedEvent() async throws {
        try await assertUpdateState(
            with: [
                .init(
                    event: .typeCallFrameRecordingStartedEvent(
                        .init(
                            call: .dummy(),
                            callCid: callCid,
                            createdAt: .init(),
                            egressId: .unique
                        )
                    ),
                    keyPath: \.state.frameRecordingStatus,
                    expected: true
                ),
                .init(
                    event: .typeCallFrameRecordingStoppedEvent(
                        .init(
                            call: .dummy(),
                            callCid: callCid,
                            createdAt: .init(),
                            egressId: .unique
                        )
                    ),
                    keyPath: \.state.frameRecordingStatus,
                    expected: false
                )
            ]
        )
    }

    func test_updateState_frameRecordingStarted_fromFrameRecordingFailedEvent() async throws {
        try await assertUpdateState(
            with: [
                .init(
                    event: .typeCallFrameRecordingStartedEvent(
                        .init(
                            call: .dummy(),
                            callCid: callCid,
                            createdAt: .init(),
                            egressId: .unique
                        )
                    ),
                    keyPath: \.state.frameRecordingStatus,
                    expected: true
                ),
                .init(
                    event: .typeCallFrameRecordingFailedEvent(
                        .init(
                            call: .dummy(),
                            callCid: callCid,
                            createdAt: .init(),
                            egressId: .unique
                        )
                    ),
                    keyPath: \.state.frameRecordingStatus,
                    expected: false
                )
            ]
        )
    }

    func test_updateState_frameRecordingStarted_fromFrameReadyEvent_statusRemainsUnchanged() async throws {
        try await assertUpdateState(
            with: [
                .init(
                    event: .typeCallFrameRecordingStartedEvent(
                        .init(
                            call: .dummy(),
                            callCid: callCid,
                            createdAt: .init(),
                            egressId: .unique
                        )
                    ),
                    keyPath: \.state.frameRecordingStatus,
                    expected: true
                ),
                .init(
                    event: .typeCallFrameRecordingFrameReadyEvent(
                        .init(
                            callCid: callCid,
                            capturedAt: .init(),
                            createdAt: .init(),
                            egressId: .unique,
                            sessionId: .unique,
                            trackType: "TRACK_TYPE_VIDEO",
                            url: .unique,
                            users: [:]
                        )
                    ),
                    keyPath: \.state.frameRecordingStatus,
                    expected: true
                )
            ]
        )
    }

    // MARK: - setIncomingVideoQualitySettings

    func test_setIncomingVideoQualitySettings_updatesCallState() async throws {
        let call = streamVideo?.call(callType: callType, callId: callId)
        let incomingVideoQualitySettings = IncomingVideoQualitySettings.manual(
            group: .custom(sessionIds: [.unique, .unique]),
            targetSize: .init(
                width: 11,
                height: 10
            )
        )

        await call?.setIncomingVideoQualitySettings(incomingVideoQualitySettings)

        await fulfilmentInMainActor {
            call?.state.incomingVideoQualitySettings == incomingVideoQualitySettings
        }
    }

    // MARK: - setDisconnectionTimeout

    func test_setDisconnectionTimeout_setDisconnectionTimeoutOnCallController() async throws {
        let mockCallController = MockCallController()
        let call = MockCall(.dummy(callController: mockCallController))
        call.stub(for: \.state, with: .init(.dummy()))

        call.setDisconnectionTimeout(11)

        XCTAssertEqual(
            mockCallController.recordedInputPayload(
                TimeInterval.self,
                for: .setDisconnectionTimeout
            )?.first,
            11
        )
    }

    // MARK: - setVideoCaptureSession

    @MainActor
    func test_setVideoCaptureSession_sessionDoesNotAcceptVideoOutput_throwsAndKeepsTheSession() throws {
        let call = MockCall(.dummy(callController: MockCallController()))
        call.stub(for: \.state, with: .init(.dummy()))
        let captureSession = AVCaptureSession()
        try call.setVideoCaptureSession(captureSession)

        XCTAssertThrowsError(
            try call.setVideoCaptureSession(FullCaptureSession())
        ) { XCTAssertTrue($0 is ClientError) }

        XCTAssertTrue(call.state.videoCaptureSession === captureSession)
    }

    // MARK: - setMaxConsecutiveNegotiationFailures

    func test_setMaxConsecutiveNegotiationFailures_setMaxConsecutiveNegotiationFailuresOnCallController() async throws {
        let mockCallController = MockCallController()
        let call = MockCall(.dummy(callController: mockCallController))
        call.stub(for: \.state, with: .init(.dummy()))

        call.setMaxConsecutiveNegotiationFailures(5)

        XCTAssertEqual(
            mockCallController.recordedInputPayload(
                Int.self,
                for: .setMaxConsecutiveNegotiationFailures
            )?.first,
            5
        )
    }

    func test_leaveReason_repeatedNegotiationFailures_hasExpectedRawValue() {
        XCTAssertEqual(
            Call.LeaveReason.repeatedNegotiationFailures.rawValue,
            "repeated_negotiation_failures"
        )
    }

    // MARK: - ClosedCaptions

    func test_updateState_fromClosedCaptionsStoppedEvent() async throws {
        try await assertUpdateState(
            with: [
                .init(
                    event: .typeCallClosedCaptionsStoppedEvent(
                        CallClosedCaptionsStoppedEvent(callCid: callCid, createdAt: .init())
                    ),
                    keyPath: \.state.captioning,
                    expected: false
                )
            ]
        )
    }

    func test_updateState_fromClosedCaptionsStartedEvent() async throws {
        try await assertUpdateState(
            with: [
                .init(
                    event: .typeCallClosedCaptionsStartedEvent(
                        CallClosedCaptionsStartedEvent(callCid: callCid, createdAt: .init())
                    ),
                    keyPath: \.state.captioning,
                    expected: true
                )
            ]
        )
    }

    func test_updateState_closedCaptionsStarted_fromClosedCaptionsFailedEvent() async throws {
        try await assertUpdateState(
            with: [
                .init(
                    event: .typeCallClosedCaptionsStartedEvent(
                        CallClosedCaptionsStartedEvent(callCid: callCid, createdAt: .init())
                    ),
                    keyPath: \.state.captioning,
                    expected: true
                ),
                .init(
                    event: .typeCallClosedCaptionsFailedEvent(
                        CallClosedCaptionsFailedEvent(callCid: callCid, createdAt: .init())
                    ),
                    keyPath: \.state.captioning,
                    expected: false
                )
            ]
        )
    }

    func test_onEvent_callEnded_clearsTheRingId() async throws {
        let call = try XCTUnwrap(streamVideo?.call(callType: callType, callId: callId))
        call.ringContext.didReceiveRing(ringId: "ring-1")

        await call.onEvent(.coordinatorEvent(.typeCallEndedEvent(.init(
            call: .dummy(cid: callCid),
            callCid: callCid,
            createdAt: Date()
        ))))

        XCTAssertNil(call.ringContext.ringId)
    }

    func test_onEvent_callDeleted_clearsTheRingId() async throws {
        let call = try makeCallWithRingId()

        await call.onEvent(.coordinatorEvent(.typeCallDeletedEvent(.init(
            call: .dummy(cid: callCid),
            callCid: callCid,
            createdAt: Date()
        ))))

        XCTAssertNil(call.ringContext.ringId)
    }

    func test_onEvent_callMissedByCurrentUser_clearsTheRingId() async throws {
        let call = try makeCallWithRingId()

        await call.onEvent(missedEvent(memberId: streamVideo.user.id))

        XCTAssertNil(call.ringContext.ringId)
    }

    func test_onEvent_callMissedByOtherMember_keepsTheRingId() async throws {
        let call = try makeCallWithRingId()

        await call.onEvent(missedEvent(memberId: "other"))

        XCTAssertEqual(call.ringContext.ringId, "ring-1")
    }

    func test_onEvent_callRejectedByCurrentUser_clearsTheRingId() async throws {
        let call = try makeCallWithRingId()

        await call.onEvent(rejectedEvent(userId: streamVideo.user.id))

        XCTAssertNil(call.ringContext.ringId)
    }

    func test_onEvent_callRejectedByOtherMember_keepsTheRingId() async throws {
        let call = try makeCallWithRingId()

        await call.onEvent(rejectedEvent(userId: "other"))

        XCTAssertEqual(call.ringContext.ringId, "ring-1")
    }

    func test_onEvent_callRejectedByCaller_clearsTheRingId() async throws {
        let call = try makeCallWithRingId()

        await call.onEvent(rejectedEvent(userId: "caller"))

        XCTAssertNil(call.ringContext.ringId)
    }

    func test_ring_ringEventBeforeTheResponse_keepsTheNewRingId() async throws {
        let coordinator = MockDefaultAPI()
        let call = Call.dummy(coordinatorClient: coordinator)
        call.ringContext.didReceiveRing(ringId: "ring-1")
        streamVideo.state.connection = .connected
        coordinator.onGetCall = { @MainActor in
            call.ringContext.didReceiveRing(ringId: "ring-2")
            return .dummy()
        }
        defer { coordinator.onGetCall = nil }

        try await call.ring()

        XCTAssertEqual(call.ringContext.ringId, "ring-2")
    }

    func test_ring_withEarlierRingId_clearsTheRingId() async throws {
        let call = try makeCallWithRingId()
        streamVideo.state.connection = .connected
        httpClient.dataResponses = [
            httpClient.decoder.decodingData(for: GetCallResponse.dummy())
        ]

        try await call.ring()

        XCTAssertNil(call.ringContext.ringId)
    }

    func test_get_withoutRing_keepsTheRingId() async throws {
        let call = try makeCallWithRingId()
        httpClient.dataResponses = [
            httpClient.decoder.decodingData(for: GetCallResponse.dummy())
        ]

        _ = try await call.get()

        XCTAssertEqual(call.ringContext.ringId, "ring-1")
    }

    private func makeCallWithRingId() throws -> Call {
        let call = try XCTUnwrap(streamVideo?.call(callType: callType, callId: callId))
        call.ringContext.didReceiveRing(ringId: "ring-1")
        return call
    }

    private func missedEvent(memberId: String) -> WrappedEvent {
        .coordinatorEvent(.typeCallMissedEvent(.init(
            call: .dummy(cid: callCid),
            callCid: callCid,
            createdAt: Date(),
            members: [.dummy(userId: memberId)],
            notifyUser: false,
            sessionId: "session",
            user: .dummy(id: "caller")
        )))
    }

    private func rejectedEvent(userId: String) -> WrappedEvent {
        .coordinatorEvent(.typeCallRejectedEvent(.init(
            call: .dummy(cid: callCid, createdBy: .dummy(id: "caller")),
            callCid: callCid,
            createdAt: Date(),
            user: .dummy(id: userId)
        )))
    }

    func test_create_responseWithRingId_storesTheRingId() async throws {
        let coordinator = MockDefaultAPI()
        coordinator.stub(
            for: .getOrCreateCall,
            with: GetOrCreateCallResponse(
                call: .dummy(cid: callCid),
                created: true,
                duration: "0",
                members: [],
                ownCapabilities: [],
                ringId: "ring-1"
            )
        )
        let call = Call.dummy(coordinatorClient: coordinator)

        try await call.create()

        XCTAssertEqual(call.ringContext.ringId, "ring-1")
    }

    func test_updateState_closedCaptionEventReceived() async throws {
        let expected = CallClosedCaption(
            endTime: .init(),
            id: .unique,
            language: "en",
            speakerId: .unique,
            startTime: .init(),
            text: .unique,
            translated: false,
            user: .dummy()
        )
        try await assertUpdateState(
            with: [
                .init(
                    event: .typeCallClosedCaptionsStartedEvent(
                        CallClosedCaptionsStartedEvent(callCid: callCid, createdAt: .init())
                    ),
                    keyPath: \.state.captioning,
                    expected: true
                ),
                .init(
                    event: .typeClosedCaptionEvent(
                        .init(
                            callCid: callCid,
                            closedCaption: expected,
                            createdAt: .init()
                        )
                    ),
                    keyPath: \.state.closedCaptions,
                    onEventUpdate: true,
                    expected: [expected]
                )
            ]
        )
    }

    func test_startClosedCaptions_withLanguage_updatesTranscriptionLanguage() async throws {
        let mockCoordinatorClient = MockDefaultAPIEndpoints()
        mockCoordinatorClient.stub(
            for: .startClosedCaptions,
            with: StartClosedCaptionsResponse(duration: "0")
        )
        let call = Call(
            from: .init(call: .dummy(), members: [], ownCapabilities: []),
            coordinatorClient: mockCoordinatorClient,
            callController: .dummy(defaultAPI: mockCoordinatorClient)
        )
        await fulfilmentInMainActor { call.state.settings != nil }

        try await call.startClosedCaptions(.init(language: "future-language"))

        XCTAssertEqual(call.state.settings?.transcription.language.rawValue, "future-language")
    }

    func test_startClosedCaptions_withoutLanguage_clearsTranscriptionLanguage() async throws {
        let mockCoordinatorClient = MockDefaultAPIEndpoints()
        mockCoordinatorClient.stub(
            for: .startClosedCaptions,
            with: StartClosedCaptionsResponse(duration: "0")
        )
        let call = Call(
            from: .init(call: .dummy(), members: [], ownCapabilities: []),
            coordinatorClient: mockCoordinatorClient,
            callController: .dummy(defaultAPI: mockCoordinatorClient)
        )
        await fulfilmentInMainActor { call.state.settings != nil }

        try await call.startClosedCaptions()

        XCTAssertEqual(call.state.settings?.transcription.language.rawValue, "")
    }

    // MARK: - Recording

    func test_coordinatorEventReceived_startedRecording_updatesStateCorrectly() async throws {
        try await assertCoordinatorEventReceived(
            .typeCallRecordingStartedEvent(
                CallRecordingStartedEvent(
                    callCid: callCid,
                    createdAt: Date(),
                    egressId: "123",
                    recordingType: .composite
                )
            )
        ) { call in await fulfilmentInMainActor { call.state.recordingState == .recording } }
    }

    func test_coordinatorEventReceived_startedRecordingForAnotherCall_doesNotUpdateState() async throws {
        try await assertCoordinatorEventReceived(
            .typeCallRecordingStartedEvent(
                CallRecordingStartedEvent(
                    callCid: .unique,
                    createdAt: Date(),
                    egressId: "123",
                    recordingType: .composite
                )
            )
        ) { @MainActor call in
            await wait(for: 1)
            XCTAssertEqual(call.state.recordingState, .noRecording)
        }
    }

    // MARK: - join

    func test_join_callControllerWasCalledOnlyOnce() async throws {
        let mockCallController = MockCallController()
        let call = MockCall(.dummy(callController: mockCallController))
        call.stub(for: \.state, with: .init(.dummy()))
        mockCallController.stub(for: .join, with: JoinCallResponse.dummy())

        let executionExpectation = expectation(description: "Iteration expectation")
        executionExpectation.expectedFulfillmentCount = 10

        for _ in (0..<executionExpectation.expectedFulfillmentCount) {
            Task {
                do {
                    _ = try await call.join()
                    executionExpectation.fulfill()
                } catch {
                    XCTFail()
                }
            }
        }

        await safeFulfillment(of: [executionExpectation], timeout: 2)

        XCTAssertEqual(mockCallController.timesCalled(.join), 1)
    }

    func test_join_stateContainsJoinSource_joinSourceWasPassedToCallController() async throws {
        let mockCallController = MockCallController()
        let call = MockCall(.dummy(callController: mockCallController))
        call.stub(for: \.state, with: .init(.dummy()))
        mockCallController.stub(for: .join, with: JoinCallResponse.dummy())
        let expectedJoinSource = JoinSource.callKit(.init {})

        call.state.joinSource = expectedJoinSource
        _ = try await call.join()

        XCTAssertEqual(
            mockCallController.recordedInputPayload(
                (
                    Bool,
                    CallSettings?,
                    CreateCallOptions?,
                    Bool,
                    Bool,
                    JoinSource,
                    WebRTCJoinPolicy,
                    Int
                ).self,
                for: .join
            )?.first?.5,
            expectedJoinSource
        )
    }

    func test_join_sessionOfTheStateWasPassedToCallController() async throws {
        let mockCallController = MockCallController()
        let call = MockCall(.dummy(callController: mockCallController))
        call.stub(for: \.state, with: .init(.dummy()))
        mockCallController.stub(for: .join, with: JoinCallResponse.dummy())
        let captureSession = await call.state.videoCaptureSession

        _ = try await call.join()

        XCTAssertTrue(
            mockCallController.recordedInputPayload(
                AVCaptureSession.self,
                for: .setVideoCaptureSession
            )?.first === captureSession
        )
    }

    func test_join_enableHLSPlayback_wasPassedToCallController() async throws {
        let mockCallController = MockCallController()
        let call = MockCall(.dummy(callController: mockCallController))
        call.stub(for: \.state, with: .init(.dummy()))
        mockCallController.stub(for: .join, with: JoinCallResponse.dummy())

        _ = try await call.join(enableHLSPlayback: true)

        XCTAssertEqual(mockCallController.recordedEnableHLSPlayback, [true])
    }

    func test_join_stateDoesNotJoinSource_joinSourceDefaultsToInAppAndWasPassedToCallController() async throws {
        let mockCallController = MockCallController()
        let call = MockCall(.dummy(callController: mockCallController))
        call.stub(for: \.state, with: .init(.dummy()))
        mockCallController.stub(for: .join, with: JoinCallResponse.dummy())

        call.state.joinSource = nil
        _ = try await call.join()

        XCTAssertEqual(
            mockCallController.recordedInputPayload(
                (
                    Bool,
                    CallSettings?,
                    CreateCallOptions?,
                    Bool,
                    Bool,
                    JoinSource,
                    WebRTCJoinPolicy,
                    Int
                ).self,
                for: .join
            )?.first?.5,
            .inApp
        )
    }

    func test_join_passesHighScalePublisherHintToCallController() async throws {
        let mockCallController = MockCallController()
        let subject = MockCall(.dummy(callController: mockCallController))
        subject.stub(for: \.state, with: .init(.dummy()))
        mockCallController.stub(for: .join, with: JoinCallResponse.dummy())
        let options = CreateCallOptions(
            highScaleLivestreamPublisherHint: true
        )

        _ = try await subject.join(options: options)

        XCTAssertEqual(
            mockCallController.recordedInputPayload(
                (
                    Bool,
                    CallSettings?,
                    CreateCallOptions?,
                    Bool,
                    Bool,
                    JoinSource,
                    WebRTCJoinPolicy,
                    Int
                ).self,
                for: .join
            )?.first?.2?.highScaleLivestreamPublisherHint,
            true
        )
    }

    func test_join_withPolicy_policyWasPassedToCallController() async throws {
        let mockCallController = MockCallController()
        let call = MockCall(.dummy(callController: mockCallController))
        call.stub(for: \.state, with: .init(.dummy()))
        mockCallController.stub(for: .join, with: JoinCallResponse.dummy())

        _ = try await call.join(policy: .peerConnectionReadinessAware)

        let recordedInput = try XCTUnwrap(
            mockCallController.recordedInputPayload(
                (
                    Bool,
                    CallSettings?,
                    CreateCallOptions?,
                    Bool,
                    Bool,
                    JoinSource,
                    WebRTCJoinPolicy,
                    Int
                ).self,
                for: .join
            )?.first
        )

        switch recordedInput.6 {
        case .default:
            XCTFail()
        case .peerConnectionReadinessAware:
            break
        }
    }

    func test_join_withJoinInterceptor_joinInterceptorWasInvoked() async throws {
        let mockCallController = MockCallController()
        let call = Call.dummy(callType: callType, callId: callId, callController: mockCallController)
        let joinInterceptor = CallJoinInterceptor_Spy()
        mockCallController.stub(
            for: .join,
            with: JoinCallResponse.dummy(
                call: .dummy(
                    cid: call.cId,
                    id: call.callId,
                    type: call.callType
                )
            )
        )

        _ = try await call.join(joinInterceptor: joinInterceptor)

        XCTAssertEqual(joinInterceptor.invocationCount, 1)
    }

    func test_join_whenJoinCompletionTimesOut_leavesCallWithJoinTimeoutReason() async throws {
        let originalTimeout = CallConfiguration.timeout
        CallConfiguration.timeout.join = 0.1
        defer { CallConfiguration.timeout = originalTimeout }

        let mockCallController = MockCallController()
        let call = Call.dummy(
            callType: callType,
            callId: callId,
            callController: mockCallController
        )
        let joinInterceptor = CallJoinInterceptor_Spy { _ in
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
        mockCallController.stub(
            for: .join,
            with: JoinCallResponse.dummy(
                call: .dummy(
                    cid: call.cId,
                    id: call.callId,
                    type: call.callType
                )
            )
        )

        do {
            _ = try await call.join(joinInterceptor: joinInterceptor)
            XCTFail("Expected join to time out.")
        } catch {
            XCTAssertTrue(error is TimeOutError)
        }

        XCTAssertEqual(
            mockCallController.recordedInputPayload(
                String.self,
                for: .leave
            )?.first,
            "join.timeout"
        )
    }

    // MARK: - leave

    func test_leave_withReason_reasonWasPassedToCallController() {
        let mockCallController = MockCallController()
        let subject = MockCall(.dummy(callController: mockCallController))
        subject.stub(for: \.state, with: .init(.dummy()))
        let expectedReason = "manual-hangup"

        subject.leave(reason: expectedReason)

        XCTAssertEqual(mockCallController.leaveInitiators, [.unknown])
        XCTAssertEqual(
            mockCallController.recordedInputPayload(
                String.self,
                for: .leave
            )?.first,
            expectedReason
        )
    }

    func test_leave_whenCalledRepeatedly_callsCallControllerOnlyOnce() {
        let mockCallController = MockCallController()
        let subject = MockCall(.dummy(callController: mockCallController))
        subject.stub(for: \.state, with: .init(.dummy()))
        let expectedReason = "manual-hangup"
        let expectedInitiator = Call.LeaveInitiator(rawValue: "custom_integration")

        subject.leave(initiator: expectedInitiator, reason: expectedReason)
        subject.leave(reason: expectedReason)

        XCTAssertEqual(mockCallController.timesCalled(.leave), 1)
        XCTAssertEqual(mockCallController.leaveInitiators, [expectedInitiator])
        XCTAssertEqual(
            mockCallController.recordedInputPayload(
                String.self,
                for: .leave
            )?.first,
            expectedReason
        )
    }

    // MARK: - leaveAndWait

    func test_leave_joinReleasedDuringLeave_coordinatorStaysIdle() async {
        let factory = MockWebRTCCoordinatorFactory(videoConfig: .dummy())
        let coordinator = factory.mockCoordinatorStack.coordinator
        let joinStarted = expectation(description: "Join reached the controller")
        let joinSettled = DispatchSemaphore(value: 0)
        let subject = makeCall(coordinatorFactory: factory)
        let callController = subject.callController as? MockCallController
        callController?.joinCallHandler = { joinStarted.fulfill() }
        callController?.joinCallEndedHandler = { joinSettled.signal() }
        let cancellable = coordinator
            .stateMachine
            .publisher
            .dropFirst()
            .sink { @Sendable in
                XCTFail("Coordinator moved to \($0.id)")
                joinSettled.signal()
            }
        defer { cancellable.cancel() }

        // Hold the state adapter, so that the join cannot get past it.
        let releaseAdapter = await holdStateAdapter(of: coordinator)
        let stateMachine = Call.StateMachine(subject)
        stateMachine.transition(
            .joining(
                subject,
                input: .join(
                    .init(
                        create: false,
                        callSettings: nil,
                        options: nil,
                        ring: false,
                        notify: false,
                        source: .inApp,
                        deliverySubject: .init(nil)
                    )
                )
            )
        )
        await fulfillment(of: [joinStarted], timeout: defaultTimeout)
        let leaving = Call.StateMachine.Stage.leaving(
            .init(
                call: subject,
                input: .leaving(
                    .init(
                        reason: nil,
                        disposableBag: DisposableBag(),
                        callController: subject.callController,
                        closedCaptionsAdapter: ClosedCaptionsAdapter(subject),
                        callCache: InjectedValues[\.callCache],
                        resetOutgoingRingingController: {},
                        // Runs after the coordinator was asked to leave. Let
                        // the join run at that point.
                        resetAudioFilter: {
                            releaseAdapter.signal()
                            _ = joinSettled.wait(timeout: .now() + defaultTimeout)
                        }
                    )
                )
            ),
            reason: nil
        )
        // Off the main actor, because the leave waits for the join.
        await Task.detached { stateMachine.transition(leaving) }.value
    }

    func test_leaveAndWait_coordinatorLeaving_returnsWhenIdle() async {
        let (subject, coordinator, releaseAdapter) = await makeLeavingCall()
        streamVideo?.state.activeCall = subject
        let returnedEarly = expectation(description: "Returned before idle")
        returnedEarly.isInverted = true

        let wait = Task {
            await subject.leaveAndWait()
            returnedEarly.fulfill()
        }
        await fulfillment(of: [returnedEarly], timeout: defaultTimeoutForInversedExpecations)
        releaseAdapter.signal()
        await wait.value

        XCTAssertEqual(coordinator.stateMachine.currentStage.id, .idle)
        XCTAssertNil(streamVideo?.state.activeCall)
    }

    func test_leaveAndWait_mainActorBusy_waitsForTheRelease() {
        let subject = makeCall(coordinatorFactory: MockWebRTCCoordinatorFactory(videoConfig: .dummy()))
        let returned = DispatchSemaphore(value: 0)

        Task.detached {
            await subject.leaveAndWait()
            returned.signal()
        }

        // The main actor is blocked here, so it cannot release the call yet.
        XCTAssertEqual(
            returned.wait(timeout: .now() + defaultTimeoutForInversedExpecations),
            .timedOut
        )
    }

    func test_leaveAndWait_teardownBlocked_returnsAtTheLimit() async {
        let originalTimeout = CallConfiguration.timeout
        CallConfiguration.timeout.leave = 0.1
        defer { CallConfiguration.timeout = originalTimeout }
        let (subject, coordinator, releaseAdapter) = await makeLeavingCall()
        defer { releaseAdapter.signal() }

        await subject.leaveAndWait()

        XCTAssertEqual(coordinator.stateMachine.currentStage.id, .leaving)
    }

    func test_leaveAndWait_callerCancelled_returnsBeforeTheLimit() async {
        let (subject, _, releaseAdapter) = await makeLeavingCall()
        defer { releaseAdapter.signal() }
        let returned = expectation(description: "Returned")

        let wait = Task {
            await subject.leaveAndWait()
            returned.fulfill()
        }
        wait.cancel()

        // Shorter than the leave limit of the tests.
        await fulfillment(of: [returned], timeout: CallConfiguration.timeout.leave / 2)
    }

    // MARK: - updateParticipantsSorting

    func test_call_customSorting() async throws {
        // Given
        let nameComparator: StreamSortComparator<CallParticipant> = {
            comparison($0, $1, keyPath: \.name)
        }
        let call = streamVideo?.call(callType: callType, callId: callId)
        call?.updateParticipantsSorting(with: [nameComparator])
        
        // When
        call?.state.participantsMap = [
            "martin": .dummy(id: "martin", name: "Martin", isSpeaking: true),
            "ilias": .dummy(id: "ilias", name: "Ilias", pin: PinInfo(isLocal: false, pinnedAt: Date())),
            "alexey": .dummy(id: "alexey", name: "Alexey")
        ]
        
        // Then
        let participants = call?.state.participants
        XCTAssertEqual(participants?[0].name, "Alexey")
        XCTAssertEqual(participants?[1].name, "Ilias")
    }
    
    // MARK: - RTMP Broadcasting
    
    func test_updateState_fromBroadcastStartedEvent() async throws {
        // Given
        let call = streamVideo?.call(callType: callType, callId: callId)
        let event = CallRtmpBroadcastStartedEvent(callCid: callCid, createdAt: Date(), name: "test")

        // When
        call?.state.updateState(from: .typeCallRtmpBroadcastStartedEvent(event))

        // Then
        XCTAssert(call?.state.broadcasting == true)
    }
    
    func test_updateState_fromBroadcastStoppedEvent() async throws {
        // Given
        let call = streamVideo?.call(callType: callType, callId: callId)
        let event = CallRtmpBroadcastStoppedEvent(callCid: callCid, createdAt: Date(), name: "test")
        call?.state.broadcasting = true

        // When
        call?.state.updateState(from: .typeCallRtmpBroadcastStoppedEvent(event))

        // Then
        XCTAssert(call?.state.broadcasting == false)
    }
    
    func test_updateState_fromBroadcastFailedEvent() async throws {
        // Given
        let call = streamVideo?.call(callType: callType, callId: callId)
        let event = CallRtmpBroadcastFailedEvent(callCid: callCid, createdAt: Date(), name: "test")
        call?.state.broadcasting = true

        // When
        call?.state.updateState(from: .typeCallRtmpBroadcastFailedEvent(event))

        // Then
        XCTAssert(call?.state.broadcasting == false)
    }

    func test_stopAllRTMPBroadcasts_coordinatorWasCalledWithExpectedValues() async throws {
        // Given
        let mockCoordinatorClient = MockDefaultAPIEndpoints()
        let subject = Call(
            from: .init(call: .dummy(), members: [], ownCapabilities: []),
            coordinatorClient: mockCoordinatorClient,
            callController: .dummy(defaultAPI: mockCoordinatorClient)
        )

        // When
        _ = try? await subject.stopAllRTMPBroadcasts()

        // Then
        let input = try XCTUnwrap(
            mockCoordinatorClient
                .recordedInputPayload(
                    (String, String).self,
                    for: .stopAllRTMPBroadcasts
                )?.first
        )
        XCTAssertEqual(subject.callType, input.0)
        XCTAssertEqual(subject.callId, input.1)
    }

    // MARK: - enableClientCapabilities

    func test_enableClientCapabilities_correctlyUpdatesStateAdapter() async throws {
        let mockCallController = MockCallController()
        let call = MockCall(.dummy(callController: mockCallController))
        call.stub(for: \.state, with: .init(.dummy()))

        await call.enableClientCapabilities([.subscriberVideoPause])

        XCTAssertEqual(
            mockCallController.recordedInputPayload(
                Set<ClientCapability>.self,
                for: .enableClientCapabilities
            )?.first,
            [.subscriberVideoPause]
        )
    }

    // MARK: - disableClientCapabilities

    func test_disableClientCapabilities_correctlyUpdatesStateAdapter() async throws {
        let mockCallController = MockCallController()
        let call = MockCall(.dummy(callController: mockCallController))
        call.stub(for: \.state, with: .init(.dummy()))

        await call.disableClientCapabilities([.subscriberVideoPause])

        XCTAssertEqual(
            mockCallController.recordedInputPayload(
                Set<ClientCapability>.self,
                for: .disableClientCapabilities
            )?.first,
            [.subscriberVideoPause]
        )
    }

    func test_kickUser_coordinatorWasCalledWithExpectedValues() async throws {
        let (call, mockCoordinatorClient) = makeCallWithMockCoordinator()
        let userId = String.unique

        _ = try? await call.kickUser(userId: userId)

        let input = try XCTUnwrap(
            mockCoordinatorClient
                .recordedInputPayload(
                    (String, String, KickUserRequest).self,
                    for: .kickUser
                )?.first
        )
        XCTAssertEqual(call.callType, input.0)
        XCTAssertEqual(call.callId, input.1)
        XCTAssertEqual(input.2.userId, userId)
    }

    // MARK: - deleteRecording

    func test_deleteRecording_coordinatorWasCalledWithExpectedValues() async throws {
        let mockCoordinatorClient = MockDefaultAPIEndpoints()
        let call = Call(
            from: .init(call: .dummy(), members: [], ownCapabilities: []),
            coordinatorClient: mockCoordinatorClient,
            callController: .dummy(defaultAPI: mockCoordinatorClient)
        )
        let callSessionId = String.unique
        let filename = String.unique

        _ = try? await call.deleteRecording(
            callSessionId: callSessionId,
            filename: filename
        )

        let input = try XCTUnwrap(
            mockCoordinatorClient
                .recordedInputPayload(
                    (String, String, String, String).self,
                    for: .deleteRecording
                )?.first
        )
        XCTAssertEqual(call.callType, input.0)
        XCTAssertEqual(call.callId, input.1)
        XCTAssertEqual(callSessionId, input.2)
        XCTAssertEqual(filename, input.3)
    }
  
    // MARK: - delete

    func test_delete_default_coordinatorWasCalledWithSoftDelete() async throws {
        try await assertDelete(expectedHard: false) { try await $0.delete() }
    }

    func test_delete_hardFalse_coordinatorWasCalledWithSoftDelete() async throws {
        try await assertDelete(expectedHard: false) { try await $0.delete(hard: false) }
    }

    func test_delete_hardTrue_coordinatorWasCalledWithHardDelete() async throws {
        try await assertDelete(expectedHard: true) { try await $0.delete(hard: true) }
    }

    func test_delete_coordinatorSucceeds_returnsResponse() async throws {
        let (subject, mockCoordinatorClient) = makeCallWithMockCoordinator()
        let taskId = String.unique
        mockCoordinatorClient.stub(
            for: .deleteCall,
            with: DeleteCallResponse.dummy(taskId: taskId)
        )

        let response = try await subject.delete(hard: true)

        XCTAssertEqual(response.taskId, taskId)
    }

    func test_delete_coordinatorFails_throwsError() async throws {
        let (subject, mockCoordinatorClient) = makeCallWithMockCoordinator()
        mockCoordinatorClient.stub(for: .deleteCall, with: ClientError())

        do {
            _ = try await subject.delete()
            XCTFail("Expected delete to throw.")
        } catch {
            XCTAssertTrue(error is ClientError)
        }
    }

    // MARK: - setVideoFilter

    func test_setVideoFilter_moderationVideoAdapterWasUpdated() async {
        let mockCallController = MockCallController()
        let call = MockCall(.dummy(callController: mockCallController))
        call.stub(for: \.state, with: .init(.dummy()))
        let mockVideoFilter = VideoFilter(id: .unique, name: .unique, filter: \.originalImage)

        call.setVideoFilter(mockVideoFilter)

        XCTAssertEqual(call.recordedInputPayload(VideoFilter.self, for: .setVideoFilter)?.first, mockVideoFilter)
    }

    // MARK: - Noise cancellation

    func test_noiseCancellationDisabled_clearsStashedFilter() async {
        let noiseCancellationFilter = NoiseCancellationFilter(
            name: "nc",
            initialize: { _, _ in },
            process: { _, _, _, _ in },
            release: {}
        )
        streamVideo = StreamVideo.mock(
            httpClient: httpClient,
            videoConfig: .dummy(
                noiseCancellationFilter: noiseCancellationFilter
            )
        )
        defer {
            streamVideo?.videoConfig.audioProcessingModule.setAudioFilter(nil)
        }
        let callController = MockCallController()
        let call = Call.dummy(callController: callController)

        call.update(reconnectionStatus: .connected)
        await fulfilmentInMainActor {
            call.state.reconnectionStatus == .connected
        }
        call.state.session = .dummy()
        call.setAudioFilter(noiseCancellationFilter)
        streamVideo.videoConfig.audioProcessingModule.setAudioFilter(nil)
        XCTAssertEqual(callController.requestedAudioFilter?.id, "nc")
        XCTAssertNil(
            streamVideo.videoConfig.audioProcessingModule.activeAudioFilter
        )

        call.state.settings = .dummy(
            audio: .dummy(
                noiseCancellation: .init(mode: .disabled)
            )
        )

        await fulfilmentInMainActor {
            callController.requestedAudioFilter == nil
        }
    }

    // MARK: - Private helpers

    /// A call whose controller drives the coordinator of the factory. The
    /// mock controller records `leave` without forwarding it.
    private func makeCall(coordinatorFactory: MockWebRTCCoordinatorFactory) -> Call {
        Call(
            callType: callType,
            callId: callId,
            coordinatorClient: MockDefaultAPIEndpoints(),
            callController: MockCallController(
                defaultAPI: MockDefaultAPIEndpoints(),
                user: .dummy(),
                callId: callId,
                callType: callType,
                apiKey: .unique,
                videoConfig: .dummy(),
                initialCallSettings: .default,
                cachedLocation: nil,
                webRTCCoordinatorFactory: coordinatorFactory
            )
        )
    }

    /// A call whose coordinator leaves from `connecting` and cannot finish
    /// until the semaphore is signalled.
    private func makeLeavingCall() async -> (Call, WebRTCCoordinator, DispatchSemaphore) {
        let factory = MockWebRTCCoordinatorFactory(videoConfig: .dummy())
        let stack = factory.mockCoordinatorStack
        let coordinator = stack.coordinator
        let call = makeCall(coordinatorFactory: factory)
        stack.webRTCAuthenticator.onAuthenticate = { @Sendable in
            try await Task.sleep(nanoseconds: UInt64(defaultTimeout * 1_000_000_000))
        }
        coordinator.stateMachine.transition(
            .connecting(
                coordinator.stateMachine.currentStage.context,
                create: true,
                options: nil,
                ring: false,
                notify: false,
                enableHLSPlayback: false
            )
        )
        let release = await holdStateAdapter(of: coordinator)
        coordinator.leave(reason: nil)
        return (call, coordinator, release)
    }

    /// Blocks the state adapter actor until the semaphore is signalled.
    private func holdStateAdapter(
        of coordinator: WebRTCCoordinator
    ) async -> DispatchSemaphore {
        let held = expectation(description: "State adapter is held")
        let release = DispatchSemaphore(value: 0)
        Task.detached {
            await coordinator.stateAdapter.hold(until: release, didStart: held)
        }
        await fulfillment(of: [held], timeout: defaultTimeout)
        return release
    }

    private func makeCallWithMockCoordinator() -> (Call, MockDefaultAPIEndpoints) {
        let mockCoordinatorClient = MockDefaultAPIEndpoints()
        let call = Call(
            from: .init(call: .dummy(), members: [], ownCapabilities: []),
            coordinatorClient: mockCoordinatorClient,
            callController: .dummy(defaultAPI: mockCoordinatorClient)
        )
        return (call, mockCoordinatorClient)
    }

    private func assertDelete(
        expectedHard: Bool,
        file: StaticString = #filePath,
        line: UInt = #line,
        operation: (Call) async throws -> DeleteCallResponse
    ) async throws {
        let (subject, mockCoordinatorClient) = makeCallWithMockCoordinator()

        _ = try? await operation(subject)

        let input = try XCTUnwrap(
            mockCoordinatorClient
                .recordedInputPayload(
                    (String, String, DeleteCallRequest).self,
                    for: .deleteCall
                )?.first,
            file: file,
            line: line
        )
        XCTAssertEqual(subject.callType, input.0, file: file, line: line)
        XCTAssertEqual(subject.callId, input.1, file: file, line: line)
        XCTAssertEqual(input.2.hard, expectedHard, file: file, line: line)
    }

    private func assertUpdateState(
        with steps: [UpdateStateStep],
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let call = try XCTUnwrap(
            streamVideo?.call(callType: callType, callId: callId),
            file: file,
            line: line
        )

        for step in steps {
            if step.onEventUpdate {
                await call.onEvent(.coordinatorEvent(step.event))
                await fulfillment(timeout: 2) { step.validation(call) }
            } else {
                call.state.updateState(from: step.event)
            }
            XCTAssertTrue(step.validation(call), file: file, line: line)
        }
    }

    private func assertCoordinatorEventReceived(
        _ event: VideoEvent,
        fulfillmentHandler: @MainActor (Call) async throws -> Void
    ) async throws {
        let streamVideo = try XCTUnwrap(streamVideo)
        let call = streamVideo.call(callType: callType, callId: callId)

        streamVideo
            .eventNotificationCenter
            .process(WrappedEvent.coordinatorEvent(event))

        try await fulfillmentHandler(call)
    }
}

private extension WebRTCStateAdapter {
    /// Occupies the actor until the semaphore is signalled.
    func hold(until release: DispatchSemaphore, didStart: XCTestExpectation) {
        didStart.fulfill()
        _ = release.wait(timeout: .now() + defaultTimeout)
    }
}

private final class CallJoinInterceptor_Spy: CallJoinIntercepting, @unchecked Sendable {
    private let handler: @Sendable (Call) async throws -> Void
    @Atomic private(set) var invocationCount = 0

    init(handler: @escaping @Sendable (Call) async throws -> Void = { _ in }) {
        self.handler = handler
    }

    func callReadyToJoin(_ call: Call) async throws {
        invocationCount += 1
        try await handler(call)
    }
}

private struct UpdateStateStep: Sendable {
    var event: VideoEvent
    var onEventUpdate: Bool
    var validation: @Sendable (Call) -> Bool

    init<V: Equatable & Sendable>(
        event: VideoEvent,
        keyPath: KeyPath<Call, V>,
        onEventUpdate: Bool = false,
        expected: V
    ) {
        self.event = event
        self.onEventUpdate = onEventUpdate
        validation = { @Sendable in $0[keyPath: keyPath] == expected }
    }
}
