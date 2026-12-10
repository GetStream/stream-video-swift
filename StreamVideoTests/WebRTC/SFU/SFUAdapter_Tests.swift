//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
import StreamCore
@testable import StreamVideo
import XCTest

final class SFUAdapterTests: XCTestCase, @unchecked Sendable {
    private let connectedState = WebSocketConnectionState
        .connected(healthCheckInfo: .init())
    private lazy var mockService: MockSignalServer! = .init()
    private lazy var mockWebSocket: MockSFUWebSocket! = .init()
    private lazy var replacementWebSocket: MockSFUWebSocket! = .init()
    private lazy var subject: SFUAdapter! = .init(
        signalService: mockService,
        webSocket: mockWebSocket,
        webSocketFactory: { [replacementWebSocket] _, _, _ in
            replacementWebSocket!
        }
    )

    // MARK: - Lifecycle
    
    override func setUp() {
        super.setUp()
        _ = subject
    }

    override func tearDown() {
        subject = nil
        mockService = nil
        mockWebSocket = nil
        replacementWebSocket = nil
        super.tearDown()
    }

    // MARK: - connect

    func test_connect_givenValidConfiguration_thenCallsWebSocketConnect() async {
        // When
        subject.connect()

        // Then
        await fulfillment {
            self.mockWebSocket.timesCalled(.connect) == 1
        }
    }

    func test_connect_eventWasPublished() async throws {
        await assertEventWasPublished(
            expected: SFUAdapter.ConnectEvent(hostname: mockService.hostname),
            operation: { subject.connect() }
        )
    }

    // MARK: - disconnect

    func test_disconnect_givenConnectedState_thenCallsWebSocketDisconnect() async {
        _ = subject
        mockWebSocket.simulate(state: connectedState)

        // When
        await subject.disconnect()

        // Then
        XCTAssertEqual(mockWebSocket.timesCalled(.disconnectAsync), 1)
    }

    func test_disconnect_eventWasPublished() async throws {
        _ = subject
        mockWebSocket.simulate(state: connectedState)

        await assertEventWasPublished(
            expected: SFUAdapter.DisconnectEvent(hostname: mockService.hostname),
            operation: { await subject.disconnect() }
        )
    }

    // MARK: - sendHealthCheck

    func test_sendHealthCheck_givenConnectedState_thenSendsHealthCheckRequest() throws {
        // When
        subject.sendHealthCheck()

        // Then
        let input = try XCTUnwrap(
            mockWebSocket.recordedInputPayload(
                Stream_Video_Sfu_Event_HealthCheckRequest.self,
                for: .send
            )
        )

        XCTAssertNotNil(input.first)
    }

    // MARK: - sendMessage

    func test_sendMessage_webSocketEngineWasCalled() throws {
        mockWebSocket.simulate(state: connectedState)

        // When
        subject.send(message: Stream_Video_Sfu_Event_SfuRequest())

        // Then
        let input = try XCTUnwrap(
            mockWebSocket.recordedInputPayload(
                Stream_Video_Sfu_Event_SfuRequest.self,
                for: .send
            )
        )

        XCTAssertNotNil(input.first)
    }

    // MARK: - refresh
    
    func test_refresh_currentWebSocketDisconnects() async {
        subject.refresh(
            webSocketConfiguration: .init(
                url: .init(string: "https://getstream.io")!
            )
        )

        await fulfillment {
            self.mockWebSocket
                .timesCalled(.disconnectForReconfiguration) == 1
        }
    }

    func test_refresh_oldWebSocketDisconnectsNoLongerReceivesCalls() throws {
        mockWebSocket.simulate(state: connectedState)

        subject.refresh(
            webSocketConfiguration: .init(
                url: .init(string: "https://getstream.io")!
            )
        )

        subject.sendHealthCheck()

        let input = try XCTUnwrap(
            mockWebSocket.recordedInputPayload(
                Stream_Video_Sfu_Event_HealthCheckRequest.self,
                for: .send
            )
        )

        XCTAssertNil(input.first)
    }

    func test_refresh_lateOldWebSocketState_isIgnored() async {
        _ = subject
        mockWebSocket.simulate(state: connectedState)

        subject.refresh(
            webSocketConfiguration: .init(
                url: .init(string: "https://getstream.io")!
            )
        )
        mockWebSocket.simulate(
            state: .disconnected(source: .systemInitiated)
        )

        XCTAssertEqual(subject.connectionState, .initialized)

        subject.connect()

        await fulfillment {
            self.subject.connectionState == .connecting
        }
    }

    func test_refresh_existingEventPublisher_ignoresLateOldSocketEventAndReceivesNewSocketEvent() async {
        _ = subject
        var received: [Stream_Video_Sfu_Event_SfuEvent.OneOf_EventPayload] = []
        let newEventReceived = expectation(description: "New socket event received.")
        let cancellable = subject!.publisher.sink {
            received.append($0)
            newEventReceived.fulfill()
        }
        defer { cancellable.cancel() }

        subject.refresh(
            webSocketConfiguration: .init(
                url: .init(string: "https://getstream.io")!
            )
        )
        subject.connect()

        let oldEvent =
            Stream_Video_Sfu_Event_SfuEvent.OneOf_EventPayload
                .healthCheckResponse(.init())
        var offer = Stream_Video_Sfu_Event_SubscriberOffer()
        offer.sdp = .unique
        let newEvent =
            Stream_Video_Sfu_Event_SfuEvent.OneOf_EventPayload
                .subscriberOffer(offer)

        mockWebSocket.receive(oldEvent)
        replacementWebSocket.receive(newEvent)

        await fulfillment(of: [newEventReceived], timeout: defaultTimeout)
        XCTAssertEqual(received, [newEvent])
    }

    // MARK: - updateTrackMuteState

    func test_updateTrackMuteState_serviceWasCalledWithCorrectRequest() async throws {
        mockWebSocket.simulate(state: connectedState)
        let sessionID = String.unique
        
        try await subject.updateTrackMuteState(
            .audio,
            isMuted: true,
            for: sessionID
        )

        let request = try XCTUnwrap(mockService.updateMuteStatesWasCalledWithRequest)
        XCTAssertEqual(request.muteStates.endIndex, 1)
        XCTAssertEqual(request.sessionID, sessionID)

        let muteState = try XCTUnwrap(request.muteStates.first)
        XCTAssertEqual(muteState.trackType, .audio)
        XCTAssertTrue(muteState.muted)
    }

    func test_updateTrackMuteState_eventWasPublished() async throws {
        _ = subject
        mockWebSocket.simulate(state: connectedState)
        let sessionID = String.unique
        var payload = Stream_Video_Sfu_Signal_UpdateMuteStatesRequest()
        payload.sessionID = sessionID
        var muteState = Stream_Video_Sfu_Signal_TrackMuteState()
        muteState.trackType = .audio
        muteState.muted = true
        payload.muteStates = [muteState]

        try await assertEventWasPublished(
            expected: SFUAdapter.UpdateTrackMuteStateEvent(
                hostname: mockService.hostname,
                payload: payload
            ),
            operation: {
                try await subject.updateTrackMuteState(
                    .audio,
                    isMuted: true,
                    for: sessionID
                )
            }
        )
    }

    // MARK: - sendStats

    func test_sendStats_withoutThermalState_serviceWasCalledWithCorrectRequest() async throws {
        mockWebSocket.simulate(state: connectedState)
        let sessionID = String.unique
        let unifiedSessionId = String.unique

        try await subject.sendStats(
            .dummy(),
            for: sessionID,
            unifiedSessionId: unifiedSessionId
        )

        let request = try XCTUnwrap(mockService.sendStatsWasCalledWithRequest)
        XCTAssertEqual(request.sessionID, sessionID)
        XCTAssertEqual(request.unifiedSessionID, unifiedSessionId)
        XCTAssertEqual(request.sdk, "stream-ios")
        XCTAssertEqual(request.sdkVersion, SystemEnvironment.version)
        XCTAssertEqual(request.webrtcVersion, SystemEnvironment.webRTCVersion)
        XCTAssertEqual(request.deviceState?.thermalState, .unspecified)
    }

    func test_sendStats_withThermalState_serviceWasCalledWithCorrectRequest() async throws {
        mockWebSocket.simulate(state: connectedState)
        let sessionID = String.unique
        let unifiedSessionId = String.unique

        try await subject.sendStats(
            .dummy(),
            for: sessionID,
            unifiedSessionId: unifiedSessionId,
            thermalState: .critical
        )

        let request = try XCTUnwrap(mockService.sendStatsWasCalledWithRequest)
        XCTAssertEqual(request.sessionID, sessionID)
        XCTAssertEqual(request.unifiedSessionID, unifiedSessionId)
        XCTAssertEqual(request.sdk, "stream-ios")
        XCTAssertEqual(request.sdkVersion, SystemEnvironment.version)
        XCTAssertEqual(request.webrtcVersion, SystemEnvironment.webRTCVersion)
        XCTAssertEqual(request.deviceState?.thermalState, .critical)
    }

    // MARK: - toggleNoiseCancellation

    func test_toggleNoiseCancellation_enabled_serviceWasCalledWithCorrectRequest() async throws {
        mockWebSocket.simulate(state: connectedState)
        let sessionID = String.unique

        // When
        try await subject.toggleNoiseCancellation(true, for: sessionID)

        // Then
        let request = try XCTUnwrap(mockService.startNoiseCancellationWasCalledWithRequest)
        XCTAssertEqual(request.sessionID, sessionID)
    }

    func test_toggleNoiseCancellation_enabled_eventWasPublished() async throws {
        _ = subject
        mockWebSocket.simulate(state: connectedState)
        let sessionID = String.unique
        var request = Stream_Video_Sfu_Signal_StartNoiseCancellationRequest()
        request.sessionID = sessionID

        try await assertEventWasPublished(
            expected: SFUAdapter.StartNoiseCancellationEvent(
                hostname: mockService.hostname,
                payload: request
            ),
            operation: {
                try await subject.toggleNoiseCancellation(true, for: sessionID)
            }
        )
    }

    func test_toggleNoiseCancellation_disabled_serviceWasCalledWithCorrectRequest() async throws {
        mockWebSocket.simulate(state: connectedState)
        let sessionID = String.unique

        // When
        try await subject.toggleNoiseCancellation(false, for: sessionID)

        // Then
        let request = try XCTUnwrap(mockService.stopNoiseCancellationWasCalledWithRequest)
        XCTAssertEqual(request.sessionID, sessionID)
    }

    func test_toggleNoiseCancellation_disabled_eventWasPublished() async throws {
        _ = subject
        mockWebSocket.simulate(state: connectedState)
        let sessionID = String.unique
        var request = Stream_Video_Sfu_Signal_StopNoiseCancellationRequest()
        request.sessionID = sessionID

        try await assertEventWasPublished(
            expected: SFUAdapter.StopNoiseCancellationEvent(
                hostname: mockService.hostname,
                payload: request
            ),
            operation: {
                try await subject.toggleNoiseCancellation(false, for: sessionID)
            }
        )
    }

    // MARK: - setPublisher

    func test_setPublisher_serviceWasCalledWithCorrectRequest() async throws {
        _ = subject
        mockWebSocket.simulate(state: connectedState)
        let sessionDescription = String.unique
        let sessionID = String.unique

        // When
        _ = try await subject.setPublisher(
            sessionDescription: sessionDescription,
            tracks: [],
            for: sessionID
        )

        // Then
        let request = try XCTUnwrap(mockService.setPublisherWasCalledWithRequest)
        XCTAssertEqual(request.sessionID, sessionID)
        XCTAssertEqual(request.sdp, sessionDescription)
    }

    func test_setPublisher_eventWasPublished() async throws {
        _ = subject
        mockWebSocket.simulate(state: connectedState)
        let sessionID = String.unique
        let sessionDescription = String.unique
        var request = Stream_Video_Sfu_Signal_SetPublisherRequest()
        request.sdp = sessionDescription
        request.sessionID = sessionID
        request.tracks = []

        try await assertEventWasPublished(
            expected: SFUAdapter.SetPublisherEvent(
                hostname: mockService.hostname,
                payload: request
            ),
            operation: {
                _ = try await subject.setPublisher(
                    sessionDescription: sessionDescription,
                    tracks: [],
                    for: sessionID
                )
            }
        )
    }

    func test_setPublisher_responseHasError_throwsNegotiationError() async throws {
        mockWebSocket.simulate(state: connectedState)
        var response = Stream_Video_Sfu_Signal_SetPublisherResponse()
        response.error.code = .requestValidationFailed
        response.error.message = "Injected SetPublisher rejection"
        mockService.stub(for: .setPublisher, with: response)

        do {
            _ = try await subject.setPublisher(
                sessionDescription: .unique,
                tracks: [],
                for: .unique
            )
            XCTFail("Expected setPublisher to throw.")
        } catch let error as NegotiationError {
            XCTAssertTrue(error.underlyingError is Stream_Video_Sfu_Models_Error)
            XCTAssertTrue(
                error.localizedDescription.contains("Injected SetPublisher rejection")
            )
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func test_setPublisher_responseErrorWithoutMessage_throwsNegotiationError() async throws {
        mockWebSocket.simulate(state: connectedState)
        var response = Stream_Video_Sfu_Signal_SetPublisherResponse()
        response.error.code = .requestValidationFailed
        XCTAssertTrue(response.hasError)
        XCTAssertTrue(response.error.message.isEmpty)
        mockService.stub(for: .setPublisher, with: response)

        do {
            _ = try await subject.setPublisher(
                sessionDescription: .unique,
                tracks: [],
                for: .unique
            )
            XCTFail("Expected setPublisher to throw.")
        } catch let error as NegotiationError {
            XCTAssertEqual(
                error.localizedDescription,
                "The SFU rejected the publisher negotiation."
            )
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func test_setPublisher_serviceThrowsSFUResponseError_callsServiceOnce() async throws {
        mockWebSocket.simulate(state: connectedState)
        let calls = Atomic(wrappedValue: 0)
        let operation: @Sendable (Stream_Video_Sfu_Signal_SetPublisherRequest)
            async throws -> Stream_Video_Sfu_Signal_SetPublisherResponse = { _ in
                calls.mutate { $0 += 1 }
                throw NSError(
                    domain: "stream",
                    code: Stream_Video_Sfu_Models_ErrorCode.requestValidationFailed.rawValue,
                    userInfo: ["message": "Injected SetPublisher rejection"]
                )
            }
        mockService.stub(for: .setPublisher, with: operation)

        do {
            _ = try await subject.setPublisher(
                sessionDescription: .unique,
                tracks: [],
                for: .unique
            )
            XCTFail("Expected setPublisher to throw.")
        } catch let error as NegotiationError {
            XCTAssertTrue(
                error.localizedDescription.contains("Injected SetPublisher rejection")
            )
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertEqual(calls.wrappedValue, 1)
    }

    func test_setPublisher_serviceThrowsStreamErrorWithoutMessage_retries() async throws {
        mockWebSocket.simulate(state: connectedState)
        let calls = Atomic(wrappedValue: 0)
        let operation: @Sendable (Stream_Video_Sfu_Signal_SetPublisherRequest)
            async throws -> Stream_Video_Sfu_Signal_SetPublisherResponse = { _ in
                calls.mutate { $0 += 1 }
                if calls.wrappedValue == 1 {
                    // Mirrors the invalid-URL failure in signal.twirp.swift.
                    throw NSError(domain: "stream", code: 123)
                }
                return Stream_Video_Sfu_Signal_SetPublisherResponse()
            }
        mockService.stub(for: .setPublisher, with: operation)

        _ = try await subject.setPublisher(
            sessionDescription: .unique,
            tracks: [],
            for: .unique
        )

        XCTAssertEqual(calls.wrappedValue, 2)
    }

    func test_setPublisher_serviceThrowsTransportError_retries() async throws {
        mockWebSocket.simulate(state: connectedState)
        let calls = Atomic(wrappedValue: 0)
        let operation: @Sendable (Stream_Video_Sfu_Signal_SetPublisherRequest)
            async throws -> Stream_Video_Sfu_Signal_SetPublisherResponse = { _ in
                calls.mutate { $0 += 1 }
                if calls.wrappedValue == 1 {
                    throw ClientError("Injected transport failure")
                }
                return Stream_Video_Sfu_Signal_SetPublisherResponse()
            }
        mockService.stub(for: .setPublisher, with: operation)

        _ = try await subject.setPublisher(
            sessionDescription: .unique,
            tracks: [],
            for: .unique
        )

        XCTAssertEqual(calls.wrappedValue, 2)
    }

    // MARK: - updateSubscriptions

    func test_updateSubscriptions_serviceWasCalledWithCorrectRequest() async throws {
        mockWebSocket.simulate(state: connectedState)
        let sessionID = String.unique

        // When
        _ = try await subject.updateSubscriptions(
            tracks: [],
            for: sessionID
        )

        // Then
        let request = try XCTUnwrap(mockService.updateSubscriptionsWasCalledWithRequest)
        XCTAssertEqual(request.sessionID, sessionID)
    }

    func test_updateSubscriptions_whenDisconnected_doesNotCallService() async {
        do {
            try await subject.updateSubscriptions(tracks: [], for: .unique)
            XCTFail("Expected updateSubscriptions to throw.")
        } catch {
            XCTAssertNil(mockService.updateSubscriptionsWasCalledWithRequest)
        }
    }

    func test_updateSubscriptions_whenSocketDisconnectsDuringRetries_stopsRetrying() async {
        mockWebSocket.simulate(state: connectedState)
        mockService.stub(
            for: .updateSubscriptions,
            with: { @Sendable [mockWebSocket, mockService] _ async throws
                -> Stream_Video_Sfu_Signal_UpdateSubscriptionsResponse in
                let callCount = mockService?
                    .stubbedFunctionInput[.updateSubscriptions]?.count ?? 0
                guard callCount > 1 else {
                    mockWebSocket?.simulate(
                        state: .disconnected(source: .systemInitiated)
                    )
                    throw ClientError("Failed.")
                }
                return .init()
            } as @Sendable (Stream_Video_Sfu_Signal_UpdateSubscriptionsRequest)
                async throws -> Stream_Video_Sfu_Signal_UpdateSubscriptionsResponse
        )

        do {
            try await subject.updateSubscriptions(tracks: [], for: .unique)
            XCTFail("Expected updateSubscriptions to throw.")
        } catch {
            XCTAssertEqual(
                mockService.stubbedFunctionInput[.updateSubscriptions]?.count,
                1
            )
        }
    }

    func test_updateSubscriptions_eventWasPublished() async throws {
        _ = subject
        mockWebSocket.simulate(state: connectedState)
        let sessionID = String.unique
        var request = Stream_Video_Sfu_Signal_UpdateSubscriptionsRequest()
        request.sessionID = sessionID

        try await assertEventWasPublished(
            expected: SFUAdapter.UpdateSubscriptionsEvent(
                hostname: mockService.hostname,
                payload: request
            ),
            operation: {
                _ = try await subject.updateSubscriptions(
                    tracks: [],
                    for: sessionID
                )
            }
        )
    }

    // MARK: - sendAnswer

    func test_sendAnswer_serviceWasCalledWithCorrectRequest() async throws {
        let sessionDescription = String.unique
        let sessionID = String.unique

        // When
        _ = try await subject.sendAnswer(
            sessionDescription: sessionDescription,
            peerType: .subscriber,
            negotiationID: 7,
            for: sessionID
        )

        // Then
        let request = try XCTUnwrap(mockService.sendAnswerWasCalledWithRequest)
        XCTAssertEqual(request.sdp, sessionDescription)
        XCTAssertEqual(request.peerType, .subscriber)
        XCTAssertEqual(request.sessionID, sessionID)
        XCTAssertEqual(request.negotiationID, 7)
    }

    func test_sendAnswer_eventWasPublished() async throws {
        _ = subject
        mockWebSocket.simulate(state: connectedState)
        let sessionDescription = String.unique
        let sessionID = String.unique
        var request = Stream_Video_Sfu_Signal_SendAnswerRequest()
        request.sessionID = sessionID
        request.sdp = sessionDescription
        request.peerType = .subscriber
        request.negotiationID = 7

        try await assertEventWasPublished(
            expected: SFUAdapter.SendAnswerEvent(
                hostname: mockService.hostname,
                payload: request
            ),
            operation: {
                _ = try await subject.sendAnswer(
                    sessionDescription: sessionDescription,
                    peerType: .subscriber,
                    negotiationID: 7,
                    for: sessionID
                )
            }
        )
    }

    // MARK: - iCETrickle

    func test_iCETrickle_serviceWasCalledWithCorrectRequest() async throws {
        let candidate = String.unique
        let sessionID = String.unique

        // When
        _ = try await subject.iCETrickle(
            candidate: candidate,
            peerType: .subscriber,
            for: sessionID
        )

        // Then
        let request = try XCTUnwrap(mockService.iCETrickleWasCalledWithRequest)
        XCTAssertEqual(request.iceCandidate, candidate)
        XCTAssertEqual(request.peerType, .subscriber)
        XCTAssertEqual(request.sessionID, sessionID)
    }

    func test_iCETrickle_eventWasPublished() async throws {
        _ = subject
        mockWebSocket.simulate(state: connectedState)
        let candidate = String.unique
        let sessionID = String.unique
        var request = Stream_Video_Sfu_Models_ICETrickle()
        request.sessionID = sessionID
        request.iceCandidate = candidate
        request.peerType = .subscriber

        try await assertEventWasPublished(
            expected: SFUAdapter.ICETrickleEvent(
                hostname: mockService.hostname,
                payload: request
            ),
            operation: {
                _ = try await subject.iCETrickle(
                    candidate: candidate,
                    peerType: .subscriber,
                    for: sessionID
                )
            }
        )
    }

    // MARK: - restartICE

    func test_restartICE_serviceWasCalledWithCorrectRequest() async throws {
        let sessionID = String.unique

        // When
        _ = try await subject.restartICE(
            for: sessionID,
            peerType: .subscriber
        )

        // Then
        let request = try XCTUnwrap(mockService.iceRestartWasCalledWithRequest)
        XCTAssertEqual(request.sessionID, sessionID)
        XCTAssertEqual(request.peerType, .subscriber)
    }

    func test_restartICE_eventWasPublished() async throws {
        _ = subject
        mockWebSocket.simulate(state: connectedState)
        let sessionID = String.unique
        var request = Stream_Video_Sfu_Signal_ICERestartRequest()
        request.sessionID = sessionID
        request.peerType = .subscriber

        try await assertEventWasPublished(
            expected: SFUAdapter.RestartICEEvent(
                hostname: mockService.hostname,
                payload: request
            ),
            operation: {
                _ = try await subject.restartICE(
                    for: sessionID,
                    peerType: .subscriber
                )
            }
        )
    }

    // MARK: - sendJoinRequest

    func test_sendJoinRequest_eventWasPublished() async throws {
        _ = subject
        mockWebSocket.simulate(state: connectedState)
        var payload = Stream_Video_Sfu_Event_JoinRequest()
        payload.sessionID = .unique

        await assertEventWasPublished(
            expected: SFUAdapter.JoinEvent(hostname: mockService.hostname, payload: payload),
            operation: { subject.sendJoinRequest(payload) }
        )
    }

    // MARK: - sendLeaveRequest

    func test_sendLeaveRequest_eventWasPublished() async throws {
        _ = subject
        mockWebSocket.simulate(state: connectedState)
        var payload = Stream_Video_Sfu_Event_LeaveCallRequest()
        payload.sessionID = .unique

        await assertEventWasPublished(
            expected: SFUAdapter.LeaveEvent(hostname: mockService.hostname, payload: payload),
            operation: { subject.sendLeaveRequest(for: payload.sessionID) }
        )
    }

    // MARK: - consume

    func test_subscriberOfferAndSubscriberICETrickle_bufferedOnSharedPublisher_replayedAcrossSeparateConsumes() async throws {
        _ = subject

        let bucket = ConsumableBucket(
            subject!.publisher.eraseToAnyPublisher()
        )

        var offer = Stream_Video_Sfu_Event_SubscriberOffer()
        offer.sdp = .unique

        var trickle = Stream_Video_Sfu_Models_ICETrickle()
        trickle.sessionID = .unique
        trickle.peerType = .subscriber
        trickle.iceCandidate = .unique

        let healthCheck = Stream_Video_Sfu_Event_HealthCheckResponse()

        var replayedOffers: [Stream_Video_Sfu_Event_SubscriberOffer] = []
        var replayedTrickles: [Stream_Video_Sfu_Models_ICETrickle] = []
        var replayedHealthChecks: [Stream_Video_Sfu_Event_HealthCheckResponse] = []

        let offerCancellable = subject
            .publisher(eventType: Stream_Video_Sfu_Event_SubscriberOffer.self)
            .sink { replayedOffers.append($0) }
        let trickleCancellable = subject
            .publisher(eventType: Stream_Video_Sfu_Models_ICETrickle.self)
            .sink { replayedTrickles.append($0) }
        let healthCheckCancellable = subject
            .publisher(eventType: Stream_Video_Sfu_Event_HealthCheckResponse.self)
            .sink { replayedHealthChecks.append($0) }

        defer {
            offerCancellable.cancel()
            trickleCancellable.cancel()
            healthCheckCancellable.cancel()
        }

        mockWebSocket.receive(.subscriberOffer(offer))
        mockWebSocket.receive(.iceTrickle(trickle))
        mockWebSocket.receive(.healthCheckResponse(healthCheck))

        await wait(for: 0.1)

        replayedOffers.removeAll()
        replayedTrickles.removeAll()
        replayedHealthChecks.removeAll()

        subject.consume(
            Stream_Video_Sfu_Event_SubscriberOffer.self,
            bucket: bucket,
            flush: false
        )

        await wait(for: 0.1)

        XCTAssertEqual(replayedOffers.map(\.sdp), [offer.sdp])
        XCTAssertTrue(replayedTrickles.isEmpty)
        XCTAssertTrue(replayedHealthChecks.isEmpty)

        subject.consume(
            Stream_Video_Sfu_Models_ICETrickle.self,
            bucket: bucket,
            flush: true
        )

        await wait(for: 0.1)

        XCTAssertEqual(replayedOffers.map(\.sdp), [offer.sdp])
        XCTAssertEqual(
            replayedTrickles.map(\.iceCandidate),
            [trickle.iceCandidate]
        )
        XCTAssertTrue(replayedHealthChecks.isEmpty)
    }

    // MARK: - connectionState

    func test_connectionState_mirrorsWebSocketConnectionState() {
        let states: [WebSocketConnectionState] = [
            .initialized,
            .disconnected(source: .systemInitiated),
            .connecting,
            .authenticating,
            connectedState,
            .disconnecting(source: .userInitiated)
        ]

        states.forEach { state in
            mockWebSocket.simulate(state: state)

            XCTAssertEqual(subject.connectionState, state)
        }
    }

    func test_connectionState_subscribedConcurrently_everySubscriberReceivesLaterChange() {
        let count = 4
        for _ in 0..<1000 {
            let webSocket = MockSFUWebSocket()
            let adapter = SFUAdapter(signalService: mockService, webSocket: webSocket)
            let recorders = (0..<count).map { _ in StateRecorder() }

            DispatchQueue.concurrentPerform(iterations: count) {
                recorders[$0].observe(adapter.connectionStatePublisher)
            }
            webSocket.simulate(state: .connecting)

            XCTAssertEqual(
                recorders.map(\.latest),
                Array(repeating: .connecting, count: count)
            )
            recorders.forEach { $0.cancel() }
        }
    }

    // MARK: - Private Helpers

    private func assertEventWasPublished<Event: SFUAdapterEvent & Equatable>(
        expected: Event,
        operation: () async throws -> Void,
        file: StaticString = #file,
        function: StaticString = #function,
        line: UInt = #line
    ) async rethrows {
        let expectation = self.expectation(description: "\(type(of: expected)) was not received.")

        let cancellable = subject
            .publisherSendEvent
            .compactMap { $0 as? Event }
            .filter { $0 == expected }
            .sink { _ in expectation.fulfill() }
        defer { cancellable.cancel() }

        try await operation()

        await safeFulfillment(of: [expectation], file: file, line: line)
    }
}

private final class StateRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _latest: WebSocketConnectionState?
    private var cancellable: AnyCancellable?

    var latest: WebSocketConnectionState? { lock.withLock { _latest } }

    func observe(_ publisher: AnyPublisher<WebSocketConnectionState, Never>) {
        let subscription = publisher.sink { [self] state in
            lock.withLock { _latest = state }
        }
        lock.withLock { cancellable = subscription }
    }

    func cancel() { lock.withLock { cancellable = nil } }
}
