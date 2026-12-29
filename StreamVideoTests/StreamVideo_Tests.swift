//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

@testable import StreamVideo
import XCTest

final class StreamVideo_Tests: StreamVideoTestCase, @unchecked Sendable {

    private lazy var callId: String! = String(String.unique.prefix(10))
    private lazy var callType: String! = .default
    private var cId: String { callCid(from: callId, callType: callType) }

    override func tearDown() {
        callId = nil
        callType = nil
        super.tearDown()
    }

    func test_streamVideo_anonymousConnectError() async throws {
        // Given
        let streamVideo = StreamVideo(
            apiKey: "key1",
            user: .anonymous,
            token: StreamVideo.mockToken,
            videoConfig: .dummy(),
            tokenProvider: { _ in }
        )
        self.streamVideo = streamVideo

        // Then
        do {
            try await streamVideo.connect()
            XCTFail("connect should fail for anonymous users")
        } catch {
            XCTAssert(error is ClientError.MissingPermissions)
        }
    }

    func test_streamVideo_makeCall() {
        // Given
        let streamVideo = StreamVideo(
            apiKey: "key1",
            user: StreamVideo.mockUser,
            token: StreamVideo.mockToken,
            videoConfig: .dummy(),
            tokenProvider: { _ in }
        )
        self.streamVideo = streamVideo

        // When
        let call = streamVideo.call(callType: callType, callId: callId)

        // Then
        XCTAssert(call.cId == cId)
        XCTAssert(call.callType == callType)
        XCTAssert(call.callId == callId)
    }

    // MARK: - Ring requires a coordinator connection

    func test_ring_withoutCoordinatorConnection_throwsWithoutSending() async throws {
        let httpClient = httpClientWithGetCallResponse()
        let subject = StreamVideo.mock(httpClient: httpClient)
        self.streamVideo = subject
        let call = subject.call(callType: callType, callId: callId)

        _ = await XCTAssertThrowsErrorAsync { try await call.ring() }

        XCTAssertEqual(httpClient.requestCounter, 0)
        XCTAssertNil(subject.state.ringingCall)
    }

    func test_create_withRing_withoutCoordinatorConnection_throwsWithoutSending() async throws {
        let httpClient = httpClientWithGetCallResponse()
        let subject = StreamVideo.mock(httpClient: httpClient)
        self.streamVideo = subject
        let call = subject.call(callType: callType, callId: callId)

        _ = await XCTAssertThrowsErrorAsync {
            try await call.create(memberIds: ["callee"], ring: true)
        }

        XCTAssertEqual(httpClient.requestCounter, 0)
        XCTAssertNil(subject.state.ringingCall)
    }

    func test_ringRequest_withoutCoordinatorConnection_throwsWithoutSending() async throws {
        let httpClient = httpClientWithGetCallResponse()
        let subject = StreamVideo.mock(httpClient: httpClient)
        self.streamVideo = subject
        let call = subject.call(callType: callType, callId: callId)

        _ = await XCTAssertThrowsErrorAsync {
            try await call.ring(request: .init(membersIds: ["callee"]))
        }

        XCTAssertEqual(httpClient.requestCounter, 0)
    }

    func test_join_withRing_withoutCoordinatorConnection_throws() async throws {
        let subject = StreamVideo.mock(httpClient: httpClientWithGetCallResponse())
        self.streamVideo = subject
        let call = subject.call(callType: callType, callId: callId)

        _ = await XCTAssertThrowsErrorAsync { try await call.join(ring: true) }

        XCTAssertNil(subject.state.activeCall)
    }

    // MARK: - Calling state of a ringing call

    @MainActor
    func test_ringStart_callingStateIsRingingOutgoing() async throws {
        // The suite host can already be in the background, where the outgoing
        // ringing controller sends `end`. Pin foreground.
        let applicationStateAdapter = MockAppStateAdapter()
        applicationStateAdapter.makeShared()
        defer { applicationStateAdapter.dismante() }
        applicationStateAdapter.stubbedState = .foreground

        let starts: [(String, (Call) async throws -> Void)] = [
            ("create", { try await $0.create(ring: true) }),
            ("get", { _ = try await $0.get(ring: true) })
        ]
        let httpClient = HTTPClient_Mock()
        let response = makeCallResponse()
        let getOrCreate = GetOrCreateCallResponse(
            call: response,
            created: true,
            duration: "1",
            members: [],
            ownCapabilities: []
        )
        let get = GetCallResponse(
            call: response,
            duration: "1",
            members: [],
            ownCapabilities: []
        )
        httpClient.dataResponses = [getOrCreate, get]
            .map { httpClient.decoder.decodingData(for: $0) }
        let subject = StreamVideo.mock(httpClient: httpClient)
        self.streamVideo = subject
        subject.state.connection = .connected

        for (name, start) in starts {
            let call = subject.call(callType: callType, callId: .unique)
            var callingStates: [CallLifecycleState] = []
            let cancellable = call.state.$callingState
                .sink { callingStates.append($0) }

            try await start(call)
            await fulfillment { subject.state.ringingCall === call }

            XCTAssertEqual(callingStates, [.idle, .ringing(.outgoing)], name)
            cancellable.cancel()
        }
    }

    @MainActor
    func test_ringRequest_callingStateIsNotChanged() async throws {
        let httpClient = HTTPClient_Mock()
        httpClient.dataResponses = [
            httpClient.decoder.decodingData(
                for: RingCallResponse(duration: "1", membersIds: ["callee"])
            )
        ]
        let subject = StreamVideo.mock(httpClient: httpClient)
        self.streamVideo = subject
        subject.state.connection = .connected
        let call = subject.call(callType: callType, callId: callId)

        try await call.ring(request: .init(membersIds: ["callee"]))

        XCTAssertEqual(call.state.callingState, .idle)
    }

    @MainActor
    func test_callRingEvent_callingStateIsRingingIncomingAndLeftAfterReject() async throws {
        let httpClient = HTTPClient_Mock()
        httpClient.dataResponses = [
            httpClient.decoder
                .decodingData(for: RejectCallResponse(duration: "1"))
        ]
        let subject = StreamVideo.mock(httpClient: httpClient)
        self.streamVideo = subject
        let call = subject.call(callType: callType, callId: callId)
        var callingStates: [CallLifecycleState] = []
        let cancellable = call.state.$callingState
            .sink { callingStates.append($0) }
        defer { cancellable.cancel() }

        await subject.onEvent(makeRingEvent())
        await fulfillment { subject.state.ringingCall === call }
        try await call.reject()
        await fulfillment { subject.state.ringingCall == nil }

        XCTAssertEqual(callingStates, [.idle, .ringing(.incoming), .left])
    }

    @MainActor
    func test_callRingEvent_callingStateChangesOnlyFromIdleOrLeft() async {
        let subject = StreamVideo.mock(httpClient: HTTPClient_Mock())
        self.streamVideo = subject
        let cases: [(before: CallLifecycleState, after: CallLifecycleState)] = [
            (.left, .ringing(.incoming)),
            (.ringing(.outgoing), .ringing(.outgoing)),
            (.joining, .joining),
            (.joined, .joined),
            (.reconnecting, .reconnecting)
        ]

        for (before, after) in cases {
            // A new call per case, so a late handler cannot end the wait.
            callId = .unique
            let call = subject.call(callType: callType, callId: callId)
            call.state.callingState = before

            await subject.onEvent(makeRingEvent())
            await fulfillment { subject.state.ringingCall === call }

            XCTAssertEqual(call.state.callingState, after, "\(before)")
        }
    }

    func test_get_withNotifyOnly_withoutCoordinatorConnection_sends() async throws {
        let httpClient = httpClientWithGetCallResponse()
        let subject = StreamVideo.mock(httpClient: httpClient)
        self.streamVideo = subject
        let call = subject.call(callType: callType, callId: callId)

        _ = try await call.get(notify: true)

        XCTAssertEqual(httpClient.requestCounter, 1)
    }

    func test_ring_whileCoordinatorConnecting_waitsForConnectionThenSends() async throws {
        // The suite host can already be in the background. Pin
        // foreground so this test counts the ring request only.
        let applicationStateAdapter = MockAppStateAdapter()
        applicationStateAdapter.makeShared()
        defer { applicationStateAdapter.dismante() }
        applicationStateAdapter.stubbedState = .foreground

        let httpClient = httpClientWithGetCallResponse()
        let subject = StreamVideo.mock(httpClient: httpClient)
        self.streamVideo = subject
        let call = subject.call(callType: callType, callId: callId)
        subject.state.connection = .connecting
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            subject.state.connection = .connected
        }

        try await call.ring()
        await fulfillment { subject.state.ringingCall?.cId == call.cId }

        XCTAssertEqual(httpClient.requestCounter, 1)
    }

    func test_streamVideo_activeCallAndLeave() async throws {
        // Given
        let streamVideo = StreamVideo.mock(httpClient: HTTPClient_Mock())
        self.streamVideo = streamVideo
        let call = streamVideo.call(callType: callType, callId: callId)

        // When
        try await call.join()

        await fulfillment { streamVideo.state.activeCall != nil }

        // Then
        XCTAssert(streamVideo.state.activeCall?.cId == call.cId)

        // When
        call.leave()

        await fulfillment { streamVideo.state.activeCall == nil }

        // Then
        XCTAssert(streamVideo.state.activeCall == nil)
    }

    func test_streamVideo_callEndedNotificationIsPostedAfterCleanup() async throws {
        let call = streamVideo.call(callType: callType, callId: callId)
        streamVideo.state.activeCall = call
        streamVideo.state.ringingCall = call

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                await self.wait(for: 0.5)
                call.leave()
            }

            group.addTask {
                _ = try await NotificationCenter
                    .default
                    .publisher(for: NSNotification.Name(CallNotification.callEnded))
                    .compactMap { $0.object as? Call }
                    .filter { $0.cId == call.cId }
                    .nextValue(timeout: defaultTimeout)
            }

            try await group.waitForAll()
        }

        XCTAssertNil(streamVideo.state.activeCall)
        XCTAssertNil(streamVideo.state.ringingCall)
    }

    @MainActor
    func test_streamVideo_activeCallReplacement_postsCallEndedNotificationForPreviousCall() async throws {
        let subject = StreamVideo.mock(httpClient: HTTPClient_Mock())
        self.streamVideo = subject
        let previousCallId = String(String.unique.prefix(10))
        let previousCallCid = callCid(from: previousCallId, callType: callType)
        let nextActiveCall = subject.call(callType: callType, callId: callId)

        let notificationExpectation = expectation(
            description: "Previous call ended notification"
        )
        let token = NotificationCenter.default.addObserver(
            forName: NSNotification.Name(CallNotification.callEnded),
            object: nil,
            queue: .main
        ) { notification in
            guard (notification.object as? Call)?.cId == previousCallCid else {
                return
            }
            notificationExpectation.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(token) }

        do {
            let previousCall = subject.call(
                callType: callType,
                callId: previousCallId
            )
            subject.state.activeCall = previousCall
            subject.state.activeCall = nextActiveCall
        }

        await fulfillment(of: [notificationExpectation], timeout: defaultTimeout)

        XCTAssertTrue(subject.state.activeCall === nextActiveCall)
        XCTAssertNil(subject.state.ringingCall)
    }

    func test_callLeave_withReason_postsCallEndedNotificationWithLeaveReason() async {
        await assertCallEndedLeaveReason("custom_reason")
    }

    func test_callLeave_withoutReason_postsCallEndedNotificationWithoutLeaveReason() async {
        await assertCallEndedLeaveReason(nil)
    }

    @MainActor
    func test_differentRingingCall_activeCallLeavesNormally_preservesRingingCall() async throws {
        let subject = StreamVideo.mock(httpClient: HTTPClient_Mock())
        self.streamVideo = subject
        let activeCall = subject.call(callType: callType, callId: String(String.unique.prefix(10)))
        let ringingCall = subject.call(callType: callType, callId: callId)
        subject.state.activeCall = activeCall
        subject.state.ringingCall = ringingCall

        activeCall.leave()
        await fulfilmentInMainActor { subject.state.activeCall == nil }
        // Let any task queued by the `activeCall` update reach the main actor.
        await Task { @MainActor in }.value

        XCTAssertTrue(subject.state.ringingCall === ringingCall)

        subject.state.activeCall = ringingCall

        await fulfilmentInMainActor { subject.state.ringingCall == nil }
    }

    @MainActor
    func test_streamVideo_activeCallReplacement_hlsCall_leavesAndReturnsToWebRTC() async throws {
        let subject = StreamVideo.mock(httpClient: HTTPClient_Mock())
        self.streamVideo = subject
        let hlsCall = subject.call(callType: callType, callId: String(String.unique.prefix(10)))
        hlsCall.state.playbackType = .hls(try XCTUnwrap(URL(string: "https://example.com/live.m3u8")))
        subject.state.activeCall = hlsCall

        subject.state.activeCall = subject.call(callType: callType, callId: callId)

        await fulfilmentInMainActor { hlsCall.state.playbackType == .webRTC }
    }

    func test_streamVideo_ringCallAccept() async throws {
        let httpClient = httpClientWithGetCallResponse()
        let streamVideo = StreamVideo.mock(httpClient: httpClient)
        self.streamVideo = streamVideo
        let call = streamVideo.call(callType: callType, callId: callId)
        streamVideo.state.connection = .connected

        // When
        try await call.ring()
        await fulfillment {
            streamVideo.state.activeCall == nil
                && streamVideo.state.ringingCall != nil
        }

        // Then
        XCTAssert(streamVideo.state.activeCall == nil)
        XCTAssert(streamVideo.state.ringingCall?.cId == call.cId)

        // When
        let callAcceptedEvent = CallAcceptedEvent(
            call: makeCallResponse(),
            callCid: cId,
            createdAt: Date(),
            user: makeUserResponse()
        )
        let event = WrappedEvent.coordinatorEvent(.typeCallAcceptedEvent(callAcceptedEvent))
        streamVideo.eventNotificationCenter.process(event)
        try await call.join()
        await fulfillment {
            streamVideo.state.activeCall != nil
                && streamVideo.state.ringingCall == nil
        }

        // Then
        XCTAssert(streamVideo.state.ringingCall == nil)
        XCTAssert(streamVideo.state.activeCall?.cId == call.cId)
    }

    func test_streamVideo_ringCallReject() async throws {
        let httpClient = httpClientWithGetCallResponse()
        let data = httpClient.decoder.decodingData(for: RejectCallResponse(duration: "1"))
        let streamVideo = StreamVideo.mock(httpClient: httpClient)
        self.streamVideo = streamVideo
        let call = streamVideo.call(callType: callType, callId: callId)
        streamVideo.state.connection = .connected

        // When
        try await call.ring()
        await fulfillment {
            streamVideo.state.activeCall == nil
                && streamVideo.state.ringingCall != nil
        }

        // Then
        XCTAssert(streamVideo.state.activeCall == nil)
        XCTAssert(streamVideo.state.ringingCall?.cId == call.cId)

        // When
        httpClient.dataResponses.append(data)
        try await call.reject()
        await fulfillment {
            streamVideo.state.activeCall == nil
                && streamVideo.state.ringingCall == nil
        }
    }

    func test_streamVideo_ringingCallReplacement_releasesPreviousCallRetainedOnlyByRingingCall() async throws {
        // Regression for IOS-1873: replacing `state.ringingCall` while it
        // held the previous call's last strong reference deallocated that
        // call inside the PublishedSubject lock. The deallocation cancelled
        // the call's OutgoingRingingController subscription to $ringingCall,
        // re-acquiring the same non-recursive lock and crashing.
        let previousCallId = String(String.unique.prefix(10))
        let previousCallCid = callCid(from: previousCallId, callType: callType)
        let getCallResponse = GetCallResponse(
            call: MockResponseBuilder().makeCallResponse(cid: previousCallCid),
            duration: "1",
            members: [],
            ownCapabilities: []
        )
        httpClient.dataResponses = [httpClient.decoder.decodingData(for: getCallResponse)]

        nonisolated(unsafe) weak var previousCall: Call?
        do {
            let call = streamVideo.call(callType: callType, callId: previousCallId)
            streamVideo.state.connection = .connected
            previousCall = call
            // ring() configures the call's OutgoingRingingController and
            // sets it as `state.ringingCall`.
            try await call.ring()
            await fulfillment { [streamVideo] in
                streamVideo?.state.ringingCall?.cId == previousCallCid
            }
            // Drop the cache reference so `state.ringingCall` remains the
            // only strong reference, as with a rejected ring that was
            // evicted from the cache before `ringingCall` was cleared.
            InjectedValues[\.callCache].remove(for: previousCallCid)
        }
        XCTAssertNotNil(previousCall)

        let nextCall = streamVideo.call(callType: callType, callId: callId)
        await MainActor.run { [streamVideo] in
            streamVideo?.state.ringingCall = nextCall
        }

        await fulfillment { previousCall == nil }
        XCTAssertTrue(streamVideo.state.ringingCall === nextCall)
    }

    func test_streamVideo_incomingCallAccept() async throws {
        // Given
        let streamVideo = StreamVideo.mock(httpClient: HTTPClient_Mock())
        self.streamVideo = streamVideo
        let call = streamVideo.call(callType: callType, callId: callId)

        // When
        let ringEvent = CallRingEvent(
            call: makeCallResponse(),
            callCid: cId,
            createdAt: Date(),
            members: [],
            sessionId: callId,
            user: makeUserResponse(),
            video: true
        )
        let incomingCall = WrappedEvent.coordinatorEvent(.typeCallRingEvent(ringEvent))
        streamVideo.eventNotificationCenter.process(incomingCall)
        try await waitForCallEvent()

        // Then
        XCTAssert(streamVideo.state.activeCall == nil)
        XCTAssert(streamVideo.state.ringingCall?.cId == call.cId)

        // When
        try await call.join()
        await fulfillment {
            streamVideo.state.activeCall != nil
                && streamVideo.state.ringingCall == nil
        }

        // Then
        XCTAssert(streamVideo.state.ringingCall == nil)
        XCTAssert(streamVideo.state.activeCall?.cId == call.cId)
    }

    func test_streamVideo_incomingCallReject() async throws {
        // Given
        let httpClient = HTTPClient_Mock()
        let data = httpClient.decoder.decodingData(for: RejectCallResponse(duration: "1"))
        httpClient.dataResponses = [data]
        let streamVideo = StreamVideo.mock(httpClient: httpClient)
        self.streamVideo = streamVideo
        let call = streamVideo.call(callType: callType, callId: callId)

        // When
        let ringEvent = CallRingEvent(
            call: makeCallResponse(),
            callCid: cId,
            createdAt: Date(),
            members: [],
            sessionId: callId,
            user: makeUserResponse(),
            video: true
        )
        let incomingCall = WrappedEvent.coordinatorEvent(.typeCallRingEvent(ringEvent))
        streamVideo.eventNotificationCenter.process(incomingCall)
        try await waitForCallEvent()
        await fulfillment {
            streamVideo.state.activeCall == nil
                && streamVideo.state.ringingCall != nil
        }

        // Then
        XCTAssertNil(streamVideo.state.activeCall)
        XCTAssertEqual(streamVideo.state.ringingCall?.cId, call.cId)

        // When
        try await call.reject()
        await fulfillment {
            streamVideo.state.activeCall == nil
                && streamVideo.state.ringingCall == nil
        }

        // Then
        XCTAssertNil(streamVideo.state.ringingCall)
        XCTAssertNil(streamVideo.state.activeCall)
    }

    func test_streamVideo_initialState() {
        // Given
        let streamVideo = StreamVideo(
            apiKey: "key1",
            user: StreamVideo.mockUser,
            token: StreamVideo.mockToken,
            videoConfig: .dummy(),
            tokenProvider: { _ in }
        )

        // Then
        XCTAssert(streamVideo.state.user == StreamVideo.mockUser)
        XCTAssert(streamVideo.state.connection == .initialized)
    }

    // MARK: - getEdges

    func test_streamVideo_getEdges_returnsUnwrappedEdges() async throws {
        // Given
        let expected = makeEdgeResponse()
        let httpClient = HTTPClient_Mock()
        httpClient.dataResponses = [
            httpClient.decoder.decodingData(
                for: GetEdgesResponse(duration: "1", edges: [expected])
            )
        ]
        let streamVideo = StreamVideo.mock(httpClient: httpClient)
        self.streamVideo = streamVideo

        // When
        let edges = try await streamVideo.getEdges()

        // Then
        XCTAssertEqual(edges, [expected])
    }

    func test_streamVideo_getEdges_propagatesFailure() async throws {
        // Given
        let httpClient = HTTPClient_Mock()
        let streamVideo = StreamVideo.mock(httpClient: httpClient)
        self.streamVideo = streamVideo

        // When
        do {
            _ = try await streamVideo.getEdges()
            XCTFail("getEdges should fail when no response is available")
        } catch {
            // Then
            XCTAssertEqual(httpClient.requestCounter, 1)
        }
    }

    // MARK: - Event Publisher & Subscribe Tests

    func test_eventPublisher_filtersOnlyCoordinatorEvents() async {
        // Given
        let streamVideo = StreamVideo(
            apiKey: "key1",
            user: .anonymous,
            token: StreamVideo.mockToken,
            videoConfig: .dummy(),
            tokenProvider: { _ in }
        )
        self.streamVideo = streamVideo
        nonisolated(unsafe) var receivedEvents: [VideoEvent] = []

        let cancellable = streamVideo.eventPublisher().sink {
            receivedEvents.append($0)
        }

        // When
        let coordinatorEvent = VideoEvent.typeCallAcceptedEvent(.dummy(callCid: "cid"))
        let internalEvent = WrappedEvent.internalEvent(WSConnected())
        streamVideo.eventNotificationCenter.process(
            WrappedEvent.coordinatorEvent(coordinatorEvent)
        )
        streamVideo.eventNotificationCenter.process(internalEvent)
        await fulfillment { receivedEvents.count == 1 }

        // Then
        XCTAssertEqual(receivedEvents.count, 1)
        XCTAssertEqual(receivedEvents.first, coordinatorEvent)

        cancellable.cancel()
    }

    func test_eventPublisherFor_specificEventType() async {
        // Given
        let streamVideo = StreamVideo(
            apiKey: "key1",
            user: .anonymous,
            token: StreamVideo.mockToken,
            videoConfig: .dummy(),
            tokenProvider: { _ in }
        )
        self.streamVideo = streamVideo
        nonisolated(unsafe) var receivedEvents: [CallAcceptedEvent] = []

        let cancellable = streamVideo.eventPublisher(for: CallAcceptedEvent.self).sink {
            receivedEvents.append($0)
        }

        // When
        let event = CallAcceptedEvent.dummy()
        streamVideo.eventNotificationCenter.process(
            WrappedEvent.coordinatorEvent(.typeCallAcceptedEvent(event))
        )

        await fulfillment { receivedEvents.count == 1 }

        // Then
        XCTAssertEqual(receivedEvents.count, 1)
        XCTAssertEqual(receivedEvents.first, event)

        cancellable.cancel()
    }

//
    func test_subscribe_returnsAsyncStreamOfVideoEvents() async throws {
        // Given
        let streamVideo = StreamVideo(
            apiKey: "key1",
            user: .anonymous,
            token: StreamVideo.mockToken,
            videoConfig: .dummy(),
            tokenProvider: { _ in }
        )
        self.streamVideo = streamVideo
        let event = VideoEvent.typeCallAcceptedEvent(.dummy())
        let expectation = expectation(description: "Received async event")

        // When
        Task {
            await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    for await value in streamVideo.subscribe() {
                        XCTAssertEqual(value, event)
                        expectation.fulfill()
                    }
                }
                group.addTask {
                    await self.wait(for: 0.5)
                    streamVideo.eventNotificationCenter.process(
                        WrappedEvent.coordinatorEvent(event)
                    )
                }
            }
        }

        // Then
        await fulfillment(of: [expectation], timeout: defaultTimeout)
    }

    func test_subscribeFor_specificEventType_returnsAsyncStream() async throws {
        // Given
        let streamVideo = StreamVideo(
            apiKey: "key1",
            user: .anonymous,
            token: StreamVideo.mockToken,
            videoConfig: .dummy(),
            tokenProvider: { _ in }
        )
        self.streamVideo = streamVideo
        let content = CallAcceptedEvent.dummy()
        let event = VideoEvent.typeCallAcceptedEvent(content)
        let expectation = expectation(description: "Received async event")

        // When
        Task {
            await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    for await value in streamVideo.subscribe(for: CallAcceptedEvent.self) {
                        XCTAssertEqual(value, content)
                        expectation.fulfill()
                    }
                }
                group.addTask {
                    await self.wait(for: 0.5)
                    streamVideo.eventNotificationCenter.process(
                        WrappedEvent.coordinatorEvent(event)
                    )
                }
            }
        }

        // Then
        await fulfillment(of: [expectation], timeout: defaultTimeout)
    }

    // MARK: - private

    private func assertCallEndedLeaveReason(
        _ reason: String?,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let call = streamVideo.call(callType: callType, callId: callId)
        let callEnded = XCTNSNotificationExpectation(
            name: NSNotification.Name(CallNotification.callEnded)
        )
        callEnded.handler = { notification in
            guard (notification.object as? Call)?.cId == call.cId else {
                return false
            }
            let userInfo = notification.userInfo ?? [:]
            XCTAssertEqual(
                userInfo[CallNotification.leaveReasonUserInfoKey] as? String,
                reason,
                file: file,
                line: line
            )
            XCTAssertEqual(
                userInfo.keys.contains(CallNotification.leaveReasonUserInfoKey),
                reason != nil,
                file: file,
                line: line
            )
            return true
        }

        call.leave(reason: reason)

        await fulfillment(of: [callEnded], timeout: defaultTimeout)
    }

    private func makeCallResponse() -> CallResponse {
        let callResponse = MockResponseBuilder().makeCallResponse(cid: cId)
        return callResponse
    }

    private func makeUserResponse() -> UserResponse {
        UserResponse(
            blockedUserIds: [],
            createdAt: Date(),
            custom: [:],
            id: "test",
            language: "en",
            role: "user",
            teams: [],
            updatedAt: Date()
        )
    }

    private func makeEdgeResponse() -> EdgeResponse {
        EdgeResponse(
            continentCode: "EU",
            countryIsoCode: "NL",
            green: 1,
            id: "amsterdam",
            latencyTestUrl: "https://latency.stream-io-video.com/amsterdam",
            latitude: 52.3676,
            longitude: 4.9041,
            red: 3,
            subdivisionIsoCode: "NH",
            yellow: 2
        )
    }

    private func makeRingEvent() -> WrappedEvent {
        .coordinatorEvent(
            .typeCallRingEvent(
                CallRingEvent(
                    call: makeCallResponse(),
                    callCid: cId,
                    createdAt: Date(),
                    members: [],
                    sessionId: callId,
                    user: makeUserResponse(),
                    video: true
                )
            )
        )
    }

    private func httpClientWithGetCallResponse() -> HTTPClient_Mock {
        let httpClient = HTTPClient_Mock()
        let callResponse = makeCallResponse()
        let getCallResponse = GetCallResponse(
            call: callResponse,
            duration: "1",
            members: [],
            ownCapabilities: []
        )
        let data = httpClient.decoder.decodingData(for: getCallResponse)
        httpClient.dataResponses = [data]
        return httpClient
    }
}
