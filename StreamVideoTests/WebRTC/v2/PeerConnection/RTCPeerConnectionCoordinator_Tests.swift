//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
@testable import StreamVideo
import StreamWebRTC
@preconcurrency import XCTest

final class RTCPeerConnectionCoordinator_Tests: XCTestCase, @unchecked Sendable {

    private lazy var sessionId: String! = .unique
    private lazy var peerType: PeerConnectionType! = .publisher
    private lazy var mockPeerConnection: MockRTCPeerConnection! = .init()
    private lazy var peerConnectionFactory: PeerConnectionFactory! = .mock()
    private lazy var mockSFUStack: MockSFUStack! = .init()
    private lazy var spySubject: PassthroughSubject<TrackEvent, Never>! = .init()
    private lazy var mockLocalMediaAdapterA: MockLocalMediaAdapter! = .init()
    private lazy var mockLocalMediaAdapterB: MockLocalMediaAdapter! = .init()
    private lazy var mockLocalMediaAdapterC: MockLocalMediaAdapter! = .init()
    private lazy var audioMediaAdapter: AudioMediaAdapter! = .init(
        sessionID: sessionId,
        peerConnection: mockPeerConnection,
        peerConnectionFactory: peerConnectionFactory,
        localMediaManager: mockLocalMediaAdapterA,
        subject: spySubject
    )
    private lazy var videoMediaAdapter: VideoMediaAdapter! = .init(
        sessionID: sessionId,
        peerConnection: mockPeerConnection,
        peerConnectionFactory: peerConnectionFactory,
        localMediaManager: mockLocalMediaAdapterB,
        subject: spySubject
    )
    private lazy var screenShareMediaAdapter: ScreenShareMediaAdapter! = .init(
        sessionID: sessionId,
        peerConnection: mockPeerConnection,
        peerConnectionFactory: peerConnectionFactory,
        localMediaManager: mockLocalMediaAdapterC,
        subject: spySubject
    )
    private lazy var mediaAdapter: MediaAdapter! = .init(
        subject: spySubject,
        audioMediaAdapter: audioMediaAdapter,
        videoMediaAdapter: videoMediaAdapter,
        screenShareMediaAdapter: screenShareMediaAdapter
    )
    private lazy var iceConnectionStateAdapter: ICEConnectionStateAdapter! = .init()
    private var nativePeerConnections: [StreamRTCPeerConnection] = []
    private lazy var subject: RTCPeerConnectionCoordinator! = .init(
        sessionId: sessionId,
        peerType: peerType,
        peerConnection: mockPeerConnection,
        videoOptions: .init(),
        callSettings: .init(),
        audioSettings: .dummy(opusDtxEnabled: true, redundantCodingEnabled: true),
        publishOptions: .dummy(),
        sfuAdapter: mockSFUStack.adapter,
        mediaAdapter: mediaAdapter,
        iceAdapter: .init(
            sessionID: sessionId,
            peerType: peerType,
            peerConnection: mockPeerConnection,
            sfuAdapter: mockSFUStack.adapter
        ),
        iceConnectionStateAdapter: iceConnectionStateAdapter,
        clientCapabilities: []
    )

    override func tearDown() async throws {
        for peerConnection in nativePeerConnections {
            await peerConnection.close()
        }
        nativePeerConnections.removeAll()
        try await super.tearDown()
    }

    override func tearDown() {
        subject = nil
        mediaAdapter = nil
        audioMediaAdapter = nil
        videoMediaAdapter = nil
        screenShareMediaAdapter = nil
        mockLocalMediaAdapterA = nil
        mockLocalMediaAdapterB = nil
        mockLocalMediaAdapterC = nil
        spySubject = nil
        mockSFUStack = nil
        peerConnectionFactory = nil
        mockPeerConnection = nil
        sessionId = nil
        iceConnectionStateAdapter = nil
        super.tearDown()
    }

    // MARK: - init

    func test_init_peerConnectionCoordinatorWasSetOnICEConnectionStateAdapter() {
        _ = subject

        XCTAssertTrue(iceConnectionStateAdapter.peerConnectionCoordinator === subject)
    }

    func test_disconnectedPublisher_peerConnectionDisconnected_doesNotPublish() {
        var receivedEvents = 0
        let cancellable = subject.disconnectedPublisher.sink { receivedEvents += 1 }

        mockPeerConnection.subject.send(
            StreamRTCPeerConnection.DidChangeConnectionStateEvent(state: .disconnected)
        )

        XCTAssertEqual(receivedEvents, 0)
        cancellable.cancel()
    }

    func test_disconnectedPublisher_peerConnectionFailed_publishes() {
        var receivedEvents = 0
        let cancellable = subject.disconnectedPublisher.sink { receivedEvents += 1 }

        mockPeerConnection.subject.send(
            StreamRTCPeerConnection.DidChangeConnectionStateEvent(state: .failed)
        )

        XCTAssertEqual(receivedEvents, 1)
        cancellable.cancel()
    }

    // MARK: - isHealthy

    func test_isHealthy_ICEConnectionFailed_ConnectionStateHealthy_returnsFalse() {
        mockPeerConnection.stub(for: \.iceConnectionState, with: .failed)
        mockPeerConnection.stub(for: \.connectionState, with: .connected)

        XCTAssertFalse(subject.isHealthy)
    }

    func test_isHealthy_ICEConnectionClose_ConnectionStateHealthy_returnsFalse() {
        mockPeerConnection.stub(for: \.iceConnectionState, with: .closed)
        mockPeerConnection.stub(for: \.connectionState, with: .connected)

        XCTAssertFalse(subject.isHealthy)
    }

    func test_isHealthy_ICEConnectionHealthy_ConnectionStateFailed_returnsTrue() {
        mockPeerConnection.stub(for: \.iceConnectionState, with: .connected)
        mockPeerConnection.stub(for: \.connectionState, with: .failed)

        XCTAssertFalse(subject.isHealthy)
    }

    func test_isHealthy_ICEConnectionHealthy_ConnectionStateClosed_returnsTrue() {
        mockPeerConnection.stub(for: \.iceConnectionState, with: .connected)
        mockPeerConnection.stub(for: \.connectionState, with: .closed)

        XCTAssertFalse(subject.isHealthy)
    }

    func test_isHealthy_ICEConnectionHealthy_ConnectionStateHealthy_returnsTrue() {
        mockPeerConnection.stub(for: \.iceConnectionState, with: .connected)
        mockPeerConnection.stub(for: \.connectionState, with: .connected)

        XCTAssertTrue(subject.isHealthy)
    }

    // MARK: - setUp(with:ownCapabilities:)

    func test_setUp_setUpWasCalledOnAllMediaAdapters() async throws {
        try await subject.setUp(with: .init(), ownCapabilities: [])

        await fulfillment { [mockLocalMediaAdapterA, mockLocalMediaAdapterB, mockLocalMediaAdapterC] in
            mockLocalMediaAdapterA?.timesCalled(.setUp) == 1
                && mockLocalMediaAdapterB?.timesCalled(.setUp) == 1
                && mockLocalMediaAdapterC?.timesCalled(.setUp) == 1
        }
    }

    // MARK: - didUpdateCallSettings(_:)

    func test_didUpdateCallSettings_setUpWasCalledOnAllMediaAdapters() async throws {
        _ = subject
        try await subject.didUpdateCallSettings(.init())

        await fulfillment { [mockLocalMediaAdapterA, mockLocalMediaAdapterB, mockLocalMediaAdapterC] in
            mockLocalMediaAdapterA?.timesCalled(.didUpdateCallSettings) == 1
                && mockLocalMediaAdapterB?.timesCalled(.didUpdateCallSettings) == 1
                && mockLocalMediaAdapterC?.timesCalled(.didUpdateCallSettings) == 1
        }
    }

    // MARK: - didUpdateOwnCapabilities(_:)

    func test_didUpdateOwnCapabilities_setUpWasCalledOnAllMediaAdapters() async throws {
        _ = subject
        subject.didUpdateOwnCapabilities([.sendAudio, .sendVideo, .screenshare])

        await fulfillment { [mockLocalMediaAdapterA, mockLocalMediaAdapterB, mockLocalMediaAdapterC] in
            mockLocalMediaAdapterA?.timesCalled(.didUpdateOwnCapabilities) == 1
                && mockLocalMediaAdapterB?.timesCalled(.didUpdateOwnCapabilities) == 1
                && mockLocalMediaAdapterC?.timesCalled(.didUpdateOwnCapabilities) == 1
        }
    }

    // MARK: - createOffer(constraints:)

    func test_createOffer_peerConnectionWasCalled() async throws {
        _ = try await subject.createOffer()

        await fulfillment { [mockPeerConnection] in
            mockPeerConnection?.timesCalled(.offer) == 1
        }
    }

    func test_createOffer_eventWasPublished() async throws {
        let offer = RTCSessionDescription(type: .offer, sdp: .unique)
        mockPeerConnection.stub(for: .offer, with: offer)

        let expectation = self.expectation(description: "CreateOfferEvent was not received.")
        let cancellable: AnyCancellable? = mockPeerConnection!
            .publisher
            .compactMap { $0 as? StreamRTCPeerConnection.CreateOfferEvent }
            .filter { $0.sessionDescription.sdp == offer.sdp }
            .sink { _ in expectation.fulfill() }
        defer { cancellable?.cancel() }

        _ = try await subject.createOffer()

        await safeFulfillment(of: [expectation])
    }

    // MARK: - createAnswer(constraints:)

    func test_createAnswer_peerConnectionWasCalled() async throws {
        _ = try await subject.createAnswer()

        await fulfillment { [mockPeerConnection] in
            mockPeerConnection?.timesCalled(.answer) == 1
        }
    }

    func test_createAnswer_eventWasPublished() async throws {
        let answer = RTCSessionDescription(type: .offer, sdp: .unique)
        mockPeerConnection.stub(for: .answer, with: answer)

        let expectation = self.expectation(description: "CreateAnswerEvent was not received.")
        let cancellable: AnyCancellable? = mockPeerConnection!
            .publisher
            .compactMap { $0 as? StreamRTCPeerConnection.CreateAnswerEvent }
            .filter { $0.sessionDescription.sdp == answer.sdp }
            .sink { _ in expectation.fulfill() }
        defer { cancellable?.cancel() }

        _ = try await subject.createAnswer()

        await safeFulfillment(of: [expectation])
    }

    // MARK: - setLocalDescription(_:)

    func test_setLocalDescription_peerConnectionWasCalled() async throws {
        try await subject.setLocalDescription(.init(type: .answer, sdp: .unique))

        await fulfillment { [mockPeerConnection] in
            mockPeerConnection?.timesCalled(.setLocalDescription) == 1
        }
    }

    func test_setLocalDescription_eventWasPublished() async throws {
        let value = RTCSessionDescription(type: .offer, sdp: .unique)
        mockPeerConnection.stub(for: .setLocalDescription, with: value)

        let expectation = self.expectation(description: "setLocalDescription was not received.")
        let cancellable: AnyCancellable? = mockPeerConnection!
            .publisher
            .compactMap { $0 as? StreamRTCPeerConnection.SetLocalDescriptionEvent }
            .filter { $0.sessionDescription.sdp == value.sdp }
            .sink { _ in expectation.fulfill() }
        defer { cancellable?.cancel() }

        _ = try await subject.setLocalDescription(value)

        await safeFulfillment(of: [expectation])
    }

    // MARK: - setRemoteDescription(_:)

    func test_setRemoteDescription_peerConnectionWasCalled() async throws {
        try await subject.setRemoteDescription(.init(type: .answer, sdp: .unique))

        await fulfillment { [mockPeerConnection] in
            mockPeerConnection?.timesCalled(.setRemoteDescription) == 1
        }
    }

    func test_setRemoteDescription_eventWasPublished() async throws {
        let value = RTCSessionDescription(type: .offer, sdp: .unique)
        mockPeerConnection.stub(for: .setRemoteDescription, with: value)

        let expectation = self.expectation(description: "setRemoteDescription was not received.")
        let cancellable: AnyCancellable? = mockPeerConnection!
            .publisher
            .compactMap { $0 as? StreamRTCPeerConnection.SetRemoteDescriptionEvent }
            .filter { $0.sessionDescription.sdp == value.sdp }
            .sink { _ in expectation.fulfill() }
        defer { cancellable?.cancel() }

        _ = try await subject.setRemoteDescription(value)

        await safeFulfillment(of: [expectation])
    }

    // MARK: - close

    func test_close_peerConnectionWasCalled() async throws {
        await subject.close()

        XCTAssertEqual(mockPeerConnection?.timesCalled(.close), 1)
    }

    func test_close_eventWasPublished() async throws {
        let expectation = self.expectation(description: "CloseEvent was not received.")
        let cancellable: AnyCancellable? = mockPeerConnection!
            .publisher
            .compactMap { $0 as? StreamRTCPeerConnection.CloseEvent }
            .sink { _ in expectation.fulfill() }
        defer { cancellable?.cancel() }

        await subject.close()

        await safeFulfillment(of: [expectation])
    }

    // MARK: - prepareForClosing

    func test_prepareForClosing_pendingNegotiation_doesNotPublishOldSession() async throws {
        mockSFUStack.setConnectionState(to: .connected(healthCheckInfo: .init()))
        _ = subject
        mockPeerConnection.subject.send(StreamRTCPeerConnection.ShouldNegotiateEvent())

        await fulfillment { [mockPeerConnection] in
            mockPeerConnection?.timesCalled(.setLocalDescription) == 1
        }

        await subject.prepareForClosing()
        subject.completeSetUp()
        mockPeerConnection.subject.send(StreamRTCPeerConnection.ShouldNegotiateEvent())

        let published = XCTNSPredicateExpectation(
            predicate: NSPredicate { [mockSFUStack] _, _ in
                mockSFUStack?.service.setPublisherWasCalledWithRequest != nil
            },
            object: nil
        )
        published.isInverted = true
        await safeFulfillment(of: [published], timeout: 1)

        XCTAssertNil(mockSFUStack.service.setPublisherWasCalledWithRequest)
        XCTAssertEqual(mockPeerConnection.timesCalled(.close), 0)
    }

    // MARK: - negotiate

    // MARK: publisher

    func test_negotiate_subjectIsPublisher_callsOfferOnPeerConnection() async throws {
        _ = subject

        mockPeerConnection
            .subject
            .send(StreamRTCPeerConnection.ShouldNegotiateEvent())

        await fulfillment { [mockPeerConnection] in
            mockPeerConnection?.timesCalled(.offer) == 1
        }
    }

    /// Regression test: the publisher negotiation must start even when the main
    /// run loop is not being pumped (e.g. while the call UI is presenting during
    /// join). Debouncing the negotiation trigger on `RunLoop.main` makes the
    /// timer fire only in the run loop's default mode, so a busy/blocked main
    /// thread delays — or never starts — negotiation, leaving local tracks
    /// unpublished. This is intentionally a synchronous test so blocking the
    /// current thread also blocks the main run loop, reproducing that condition.
    func test_negotiate_subjectIsPublisher_whenMainRunLoopBlocked_startsNegotiation() {
        _ = subject
        let negotiationStarted = DispatchSemaphore(value: 0)
        let peerConnection = mockPeerConnection!

        // Observe the negotiation (createOffer) from a background thread so the
        // check never relies on the main run loop being pumped.
        DispatchQueue.global(qos: .userInitiated).async {
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline {
                if peerConnection.timesCalled(.offer) > 0 {
                    negotiationStarted.signal()
                    return
                }
                Thread.sleep(forTimeInterval: 0.02)
            }
        }

        mockPeerConnection
            .subject
            .send(StreamRTCPeerConnection.ShouldNegotiateEvent())

        // Blocking here keeps the main run loop from running its timers; a
        // `RunLoop.main`-scheduled debounce would never fire under this wait.
        let result = negotiationStarted.wait(timeout: .now() + 3)

        XCTAssertEqual(
            result,
            .success,
            "Publisher negotiation did not start while the main run loop was blocked."
        )
    }

    func test_negotiate_subjectIsPublisher_callsSetLocalDescriptionWithExpectedOffer() async throws {
        _ = subject
        let offer = "useinbandfec=1;\r\n00:11 opus/;\r\n12:13: red/48000/2"
        let expectedOffer = "useinbandfec=1;\r\n00:11 opus/;\r\n12:13: red/48000/2"

        mockPeerConnection.stub(
            for: .offer,
            with: RTCSessionDescription(type: .offer, sdp: offer)
        )

        mockPeerConnection
            .subject
            .send(StreamRTCPeerConnection.ShouldNegotiateEvent())

        await fulfillment { [mockPeerConnection] in
            mockPeerConnection?.timesCalled(.setLocalDescription) == 1
        }

        XCTAssertEqual(
            mockPeerConnection.recordedInputPayload(
                RTCSessionDescription.self,
                for: .setLocalDescription
            )?.first?.sdp,
            expectedOffer
        )
    }

    func test_negotiate_subjectIsPublisher_setUpCompletes_callsSetPublisherOnSFU() async throws {
        mockSFUStack.setConnectionState(to: .connected(healthCheckInfo: .init()))
        _ = subject

        let offer = "useinbandfec=1;\r\n00:11 opus/;\r\n12:13: red/48000/2"
        let expectedOffer = "useinbandfec=1;\r\n00:11 opus/;\r\n12:13: red/48000/2"
        mockPeerConnection.stub(
            for: .offer,
            with: RTCSessionDescription(type: .offer, sdp: offer)
        )
        try await simulateConcurrentPeerConnectionSetUp {
            self.mockPeerConnection
                .subject
                .send(StreamRTCPeerConnection.ShouldNegotiateEvent())
        }

        await fulfillment { [mockSFUStack] in
            mockSFUStack?.service.setPublisherWasCalledWithRequest != nil
        }

        XCTAssertEqual(
            mockSFUStack.service.setPublisherWasCalledWithRequest?.sessionID,
            sessionId
        )
        XCTAssertEqual(
            mockSFUStack.service.setPublisherWasCalledWithRequest?.tracks,
            []
        )
        XCTAssertEqual(
            mockSFUStack.service.setPublisherWasCalledWithRequest?.sdp,
            expectedOffer
        )
    }

    func test_negotiate_subjectIsPublisher_setUpTimesOut_callsSetPublisherOnSFU() async throws {
        mockSFUStack.setConnectionState(to: .connected(healthCheckInfo: .init()))
        _ = subject

        let offer = "useinbandfec=1;\r\n00:11 opus/;\r\n12:13: red/48000/2"
        mockPeerConnection.stub(
            for: .offer,
            with: RTCSessionDescription(type: .offer, sdp: offer)
        )
        try await simulateConcurrentPeerConnectionSetUp(shouldFail: true) {
            self.mockPeerConnection
                .subject
                .send(StreamRTCPeerConnection.ShouldNegotiateEvent())
        }

        await wait(for: WebRTCConfiguration.timeout.publisherSetUpBeforeNegotiation)
        XCTAssertNil(mockSFUStack?.service.setPublisherWasCalledWithRequest)
    }

    func test_negotiate_subjectIsPublisher_setUpCompletes_callsSetRemoteDescriptionWithExpectedOffer() async throws {
        mockSFUStack.setConnectionState(to: .connected(healthCheckInfo: .init()))
        _ = subject
        mockPeerConnection.stub(
            for: .offer,
            with: RTCSessionDescription(type: .offer, sdp: .unique)
        )
        var response = Stream_Video_Sfu_Signal_SetPublisherResponse()
        let expectedAnswer = String.unique
        response.sdp = expectedAnswer
        mockSFUStack.service.stub(for: .setPublisher, with: response)

        try await simulateConcurrentPeerConnectionSetUp {
            self
                .mockPeerConnection
                .subject
                .send(StreamRTCPeerConnection.ShouldNegotiateEvent())
        }

        await fulfillment { [mockPeerConnection] in
            mockPeerConnection?.timesCalled(.setRemoteDescription) == 1
        }

        XCTAssertEqual(
            mockPeerConnection.recordedInputPayload(
                RTCSessionDescription.self,
                for: .setRemoteDescription
            )?.first?.sdp,
            expectedAnswer
        )
        XCTAssertEqual(
            mockPeerConnection.recordedInputPayload(
                RTCSessionDescription.self,
                for: .setRemoteDescription
            )?.first?.type,
            .answer
        )
    }

    func test_negotiate_subjectIsPublisher_setUpTimesOut_callsSetRemoteDescriptionWithExpectedOffer() async throws {
        mockSFUStack.setConnectionState(to: .connected(healthCheckInfo: .init()))
        _ = subject
        mockPeerConnection.stub(
            for: .offer,
            with: RTCSessionDescription(type: .offer, sdp: .unique)
        )
        var response = Stream_Video_Sfu_Signal_SetPublisherResponse()
        let expectedAnswer = String.unique
        response.sdp = expectedAnswer
        mockSFUStack.service.stub(for: .setPublisher, with: response)

        try await simulateConcurrentPeerConnectionSetUp(shouldFail: true) {
            self
                .mockPeerConnection
                .subject
                .send(StreamRTCPeerConnection.ShouldNegotiateEvent())
        }

        await wait(for: WebRTCConfiguration.timeout.publisherSetUpBeforeNegotiation)
        XCTAssertEqual(mockPeerConnection?.timesCalled(.setRemoteDescription), 0)
    }

    func test_negotiate_subjectIsPublisher_multipleRequests_callSetPublisherOnSFUOnlyOnce(
    ) async throws {
        _ = subject
        let offerA = RTCSessionDescription(
            type: .offer,
            sdp: "useinbandfec=1;\r\n00:11 opus/;\r\n12:13: red/48000/2l;offerA"
        )
        let offerB = RTCSessionDescription(
            type: .offer,
            sdp: "useinbandfec=1;\r\n00:11 opus/;\r\n12:13: red/48000/2l;offerB"
        )

        mockPeerConnection.stub(
            for: .offer,
            with: StubVariantResultProvider { iteration in
                iteration == 0 ? offerA : offerB
            }
        )

        await withTaskGroup(of: Void.self) { [mockPeerConnection] group in
            group.addTask {
                mockPeerConnection?
                    .subject
                    .send(StreamRTCPeerConnection.ShouldNegotiateEvent())
            }

            group.addTask {
                mockPeerConnection?
                    .subject
                    .send(StreamRTCPeerConnection.ShouldNegotiateEvent())
            }
        }

        await fulfillment { [mockPeerConnection] in
            mockPeerConnection?.timesCalled(.setLocalDescription) == 1
        }

        let expected = [offerA.sdp]
        let recordedInput = try XCTUnwrap(
            mockPeerConnection.recordedInputPayload(
                RTCSessionDescription.self,
                for: .setLocalDescription
            )?.filter { $0.sdp.isEmpty == false }
        )
        var actual: [String] = []
        for item in recordedInput {
            actual.append(item.sdp)
        }

        XCTAssertEqual(actual, expected)
    }

    func test_negotiate_subjectIsPublisher_multipleRequestsExecuteSerially_callSetPublisherOnSFUWithCorrectOfferEveryTime(
    ) async throws {
        _ = subject
        let offerA = RTCSessionDescription(
            type: .offer,
            sdp: "useinbandfec=1;\r\n00:11 opus/;\r\n12:13: red/48000/2l;offerA"
        )
        let offerB = RTCSessionDescription(
            type: .offer,
            sdp: "useinbandfec=1;\r\n00:11 opus/;\r\n12:13: red/48000/2l;offerB"
        )

        mockPeerConnection.stub(
            for: .offer,
            with: StubVariantResultProvider { iteration in
                iteration == 0 ? offerA : offerB
            }
        )

        await withTaskGroup(of: Void.self) { [mockPeerConnection] group in
            group.addTask {
                mockPeerConnection?
                    .subject
                    .send(StreamRTCPeerConnection.ShouldNegotiateEvent())
            }

            group.addTask {
                await self.wait(for: 0.6)
                mockPeerConnection?
                    .subject
                    .send(StreamRTCPeerConnection.ShouldNegotiateEvent())
            }
        }

        await fulfillment { [mockPeerConnection] in
            mockPeerConnection?.timesCalled(.setLocalDescription) == 2
        }

        let expected = [offerA.sdp, offerB.sdp]
        let recordedInput = try XCTUnwrap(
            mockPeerConnection.recordedInputPayload(
                RTCSessionDescription.self,
                for: .setLocalDescription
            )?.filter { $0.sdp.isEmpty == false }
        )
        var actual: [String] = []
        for item in recordedInput {
            actual.append(item.sdp)
        }

        XCTAssertEqual(actual, expected)
    }

    // MARK: subscriber

    func test_negotiate_subjectIsSubscriber_doesNotCallCreateOfferOnPeerConnection() async throws {
        peerType = .subscriber
        _ = subject

        mockPeerConnection
            .subject
            .send(StreamRTCPeerConnection.ShouldNegotiateEvent())

        await wait(for: 1)

        XCTAssertEqual(mockPeerConnection?.timesCalled(.offer), 0)
    }

    // MARK: - handleSubscriberOffer

    // MARK: publisher

    func test_handleSubscriberOffer_subjectIsPublisher_doesNotCallSetRemoteDescription() async throws {
        _ = subject

        mockSFUStack.receiveEvent(.subscriberOffer(Stream_Video_Sfu_Event_SubscriberOffer()))

        await wait(for: 1)
        XCTAssertEqual(mockPeerConnection?.timesCalled(.setRemoteDescription), 0)
    }

    // MARK: subscriber

    func test_negotiate_setPublisherRejected_restoresStableAndRenegotiates()
        async throws {
        mockSFUStack.setConnectionState(to: .connected(healthCheckInfo: .init()))
        let publisher = try makeNativePeerConnection(trackTypes: [.audio])
        let sfu = try makeNativePeerConnection()
        let peerConnection = mockPeerConnection!
        peerConnection.wrappedPeerConnection = publisher
        let firstRejected = expectation(description: "First offer rejected")
        let secondAccepted = expectation(description: "Second offer accepted")
        let offer: @Sendable () async throws -> RTCSessionDescription = {
            XCTAssertEqual(publisher.signalingState, .stable)
            return try await publisher.offer(for: .defaultConstraints)
        }
        peerConnection.stub(for: .offer, with: offer)
        let setPublisher: @Sendable (Stream_Video_Sfu_Signal_SetPublisherRequest)
            async throws -> Stream_Video_Sfu_Signal_SetPublisherResponse = {
                request in
                var response = Stream_Video_Sfu_Signal_SetPublisherResponse()
                if peerConnection.timesCalled(.offer) == 1 {
                    response.error.code = .requestValidationFailed
                    response.error.message = "Injected SetPublisher rejection"
                    firstRejected.fulfill()
                } else {
                    try await sfu.setRemoteDescription(
                        .init(type: .offer, sdp: request.sdp)
                    )
                    let answer = try await sfu.answer(for: .defaultConstraints)
                    try await sfu.setLocalDescription(answer)
                    response.sdp = answer.sdp
                    secondAccepted.fulfill()
                }
                return response
            }
        mockSFUStack.service.stub(for: .setPublisher, with: setPublisher)
        subject.completeSetUp()
        peerConnection.subject.send(StreamRTCPeerConnection.ShouldNegotiateEvent())
        await safeFulfillment(of: [firstRejected])
        peerConnection.subject.send(StreamRTCPeerConnection.ShouldNegotiateEvent())
        await safeFulfillment(of: [secondAccepted])
        await fulfillment { publisher.signalingState == .stable }
        XCTAssertNotNil(publisher.remoteDescription)
    }

    func test_negotiate_setPublisherRejected_emitsRejectionBeforeRollback()
        async throws {
        mockSFUStack.setConnectionState(to: .connected(healthCheckInfo: .init()))
        let publisher = try makeNativePeerConnection(trackTypes: [.audio])
        mockPeerConnection.wrappedPeerConnection = publisher
        stubOffer(of: publisher)
        mockSFUStack.service.stub(for: .setPublisher, with: rejectionResponse)
        let observed = observePublisherNegotiations(of: publisher)
        defer { observed.cancellable.cancel() }

        subject.completeSetUp()
        mockPeerConnection.subject.send(StreamRTCPeerConnection.ShouldNegotiateEvent())
        await fulfillment { observed.outcomes.wrappedValue.count == 1 }

        XCTAssertEqual(observed.outcomes.wrappedValue.map(\.0), [false])
        XCTAssertEqual(observed.outcomes.wrappedValue.map(\.1), [.haveLocalOffer])
    }

    func test_negotiate_setPublisherRejectedAndRollbackFails_stillEmitsRejection()
        async throws {
        mockSFUStack.setConnectionState(to: .connected(healthCheckInfo: .init()))
        let publisher = try makeNativePeerConnection(trackTypes: [.audio])
        mockPeerConnection.wrappedPeerConnection = publisher
        stubOffer(of: publisher)
        stubFailingRollback(on: publisher)
        mockSFUStack.service.stub(for: .setPublisher, with: rejectionResponse)
        let rollbackFailed = expectation(description: "Rollback failed")
        let disconnectObserver = subject.disconnectedPublisher.sink {
            rollbackFailed.fulfill()
        }
        defer { disconnectObserver.cancel() }
        let observed = observePublisherNegotiations(of: publisher)
        defer { observed.cancellable.cancel() }

        subject.completeSetUp()
        mockPeerConnection.subject.send(StreamRTCPeerConnection.ShouldNegotiateEvent())
        await safeFulfillment(of: [rollbackFailed])

        XCTAssertEqual(observed.outcomes.wrappedValue.map(\.0), [false])
    }

    func test_negotiate_setPublisherAccepted_emitsAcceptance() async throws {
        mockSFUStack.setConnectionState(to: .connected(healthCheckInfo: .init()))
        _ = subject
        mockPeerConnection.stub(
            for: .offer,
            with: RTCSessionDescription(type: .offer, sdp: .unique)
        )
        var response = Stream_Video_Sfu_Signal_SetPublisherResponse()
        response.sdp = .unique
        mockSFUStack.service.stub(for: .setPublisher, with: response)
        let observed = observePublisherNegotiations()
        defer { observed.cancellable.cancel() }

        try await simulateConcurrentPeerConnectionSetUp {
            self.mockPeerConnection
                .subject
                .send(StreamRTCPeerConnection.ShouldNegotiateEvent())
        }
        await fulfillment { observed.outcomes.wrappedValue.count == 1 }

        XCTAssertEqual(observed.outcomes.wrappedValue.map(\.0), [true])
    }

    func test_negotiate_setPublisherAcceptedAndSetRemoteDescriptionFails_emitsAcceptanceAndRollsBack()
        async throws {
        mockSFUStack.setConnectionState(to: .connected(healthCheckInfo: .init()))
        let publisher = try makeNativePeerConnection(trackTypes: [.audio])
        mockPeerConnection.wrappedPeerConnection = publisher
        stubOffer(of: publisher)
        var response = Stream_Video_Sfu_Signal_SetPublisherResponse()
        response.sdp = .unique
        mockSFUStack.service.stub(for: .setPublisher, with: response)
        let setRemote: @Sendable (RTCSessionDescription) async throws -> Void = {
            description in
            if description.type == .answer {
                throw ClientError("Injected local answer failure")
            }
            try await publisher.setRemoteDescription(description)
        }
        mockPeerConnection.stub(for: .setRemoteDescription, with: setRemote)
        let rollbackCompleted = expectation(description: "Rollback completed")
        stubRollback(on: publisher, completed: rollbackCompleted)
        let observed = observePublisherNegotiations(of: publisher)
        defer { observed.cancellable.cancel() }

        subject.completeSetUp()
        mockPeerConnection.subject.send(StreamRTCPeerConnection.ShouldNegotiateEvent())
        await safeFulfillment(of: [rollbackCompleted])

        XCTAssertEqual(observed.outcomes.wrappedValue.map(\.0), [true])
        XCTAssertEqual(publisher.signalingState, .stable)
    }

    func test_negotiate_setPublisherRejectedTwice_emitsEachRejection()
        async throws {
        mockSFUStack.setConnectionState(to: .connected(healthCheckInfo: .init()))
        let publisher = try makeNativePeerConnection(trackTypes: [.audio])
        mockPeerConnection.wrappedPeerConnection = publisher
        stubOffer(of: publisher)
        mockSFUStack.service.stub(for: .setPublisher, with: rejectionResponse)
        let observed = observePublisherNegotiations(of: publisher)
        defer { observed.cancellable.cancel() }

        subject.completeSetUp()
        mockPeerConnection.subject.send(StreamRTCPeerConnection.ShouldNegotiateEvent())
        await fulfillment { observed.outcomes.wrappedValue.count == 1 }
        mockPeerConnection.subject.send(StreamRTCPeerConnection.ShouldNegotiateEvent())
        await fulfillment { observed.outcomes.wrappedValue.count == 2 }

        XCTAssertEqual(observed.outcomes.wrappedValue.map(\.0), [false, false])
    }

    func test_negotiate_transportFailureAfterRetries_emitsNothing()
        async throws {
        mockSFUStack.setConnectionState(to: .connected(healthCheckInfo: .init()))
        let publisher = try makeNativePeerConnection(trackTypes: [.audio])
        mockPeerConnection.wrappedPeerConnection = publisher
        stubOffer(of: publisher)
        let setPublisher: @Sendable (Stream_Video_Sfu_Signal_SetPublisherRequest)
            async throws -> Stream_Video_Sfu_Signal_SetPublisherResponse = { _ in
                throw ClientError("Injected transport failure")
            }
        mockSFUStack.service.stub(for: .setPublisher, with: setPublisher)
        let rollbackCompleted = expectation(description: "Rollback completed")
        stubRollback(on: publisher, completed: rollbackCompleted)
        let observed = observePublisherNegotiations(of: publisher)
        defer { observed.cancellable.cancel() }

        subject.completeSetUp()
        mockPeerConnection.subject.send(StreamRTCPeerConnection.ShouldNegotiateEvent())
        // The rollback is the last step of a failed negotiation.
        await safeFulfillment(of: [rollbackCompleted])

        XCTAssertTrue(observed.outcomes.wrappedValue.isEmpty)
        XCTAssertEqual(publisher.signalingState, .stable)
    }

    func test_negotiate_closingDuringSetPublisherRejection_emitsNothing()
        async throws {
        mockSFUStack.setConnectionState(to: .connected(healthCheckInfo: .init()))
        _ = subject
        let peerConnection = mockPeerConnection!
        mockPeerConnection.stub(
            for: .offer,
            with: RTCSessionDescription(type: .offer, sdp: .unique)
        )
        let setPublisherStarted = expectation(description: "SetPublisher started")
        let setPublisherRejected = expectation(description: "SetPublisher rejected")
        let gate = Atomic(wrappedValue: [CheckedContinuation<Void, Never>]())
        defer { gate.mutate { $0.popLast()?.resume() } }
        let setPublisher: @Sendable (Stream_Video_Sfu_Signal_SetPublisherRequest)
            async throws -> Stream_Video_Sfu_Signal_SetPublisherResponse = { _ in
                await withCheckedContinuation { continuation in
                    gate.mutate { $0.append(continuation) }
                    setPublisherStarted.fulfill()
                }
                setPublisherRejected.fulfill()
                throw NSError(
                    domain: "stream",
                    code: Stream_Video_Sfu_Models_ErrorCode.requestValidationFailed.rawValue,
                    userInfo: ["message": "rejected"]
                )
            }
        mockSFUStack.service.stub(for: .setPublisher, with: setPublisher)
        let observed = observePublisherNegotiations()
        defer { observed.cancellable.cancel() }
        subject.completeSetUp()
        mockPeerConnection.subject.send(StreamRTCPeerConnection.ShouldNegotiateEvent())
        await safeFulfillment(of: [setPublisherStarted])

        await subject.prepareForClosing()
        gate.mutate { $0.popLast()?.resume() }
        await safeFulfillment(of: [setPublisherRejected])
        // The deinit closes the peer only after the negotiation ended and
        // released the coordinator.
        subject = nil
        await fulfillment { peerConnection.timesCalled(.close) == 1 }

        XCTAssertTrue(observed.outcomes.wrappedValue.isEmpty)
    }

    func test_negotiate_acceptedThenNonSFUFailureAndRollbackFails_keepsAcceptanceAndRequestsRejoin()
        async throws {
        mockSFUStack.setConnectionState(to: .connected(healthCheckInfo: .init()))
        let publisher = try makeNativePeerConnection(trackTypes: [.audio])
        let sfu = try makeNativePeerConnection()
        let peerConnection = mockPeerConnection!
        peerConnection.wrappedPeerConnection = publisher
        stubOffer(of: publisher)
        stubFailingRollback(on: publisher)
        let setPublisher: @Sendable (Stream_Video_Sfu_Signal_SetPublisherRequest)
            async throws -> Stream_Video_Sfu_Signal_SetPublisherResponse = {
                request in
                guard peerConnection.timesCalled(.offer) == 1 else {
                    throw ClientError("Injected transport failure")
                }
                var response = Stream_Video_Sfu_Signal_SetPublisherResponse()
                try await sfu.setRemoteDescription(
                    .init(type: .offer, sdp: request.sdp)
                )
                let answer = try await sfu.answer(for: .defaultConstraints)
                try await sfu.setLocalDescription(answer)
                response.sdp = answer.sdp
                return response
            }
        mockSFUStack.service.stub(for: .setPublisher, with: setPublisher)
        let rejoinRequested = expectation(description: "Rejoin requested")
        let disconnectObserver = subject.disconnectedPublisher.sink {
            rejoinRequested.fulfill()
        }
        defer { disconnectObserver.cancel() }
        let observed = observePublisherNegotiations(of: publisher)
        defer { observed.cancellable.cancel() }

        subject.completeSetUp()
        peerConnection.subject.send(StreamRTCPeerConnection.ShouldNegotiateEvent())
        await fulfillment { observed.outcomes.wrappedValue.count == 1 }
        peerConnection.subject.send(StreamRTCPeerConnection.ShouldNegotiateEvent())
        await safeFulfillment(of: [rejoinRequested])

        XCTAssertEqual(observed.outcomes.wrappedValue.map(\.0), [true])
    }

    func test_handleSubscriberOffer_rollbackFailed_lateDisconnectedSubscriberReceivesNothing()
        async throws {
        peerType = .subscriber
        let subscriber = try makeNativePeerConnection()
        let sfu = try makeNativePeerConnection(trackTypes: [.audio])
        mockPeerConnection.wrappedPeerConnection = subscriber
        let answer: @Sendable () async throws -> RTCSessionDescription = {
            throw ClientError("Injected answer failure")
        }
        mockPeerConnection.stub(for: .answer, with: answer)
        let setRemote: @Sendable (RTCSessionDescription) async throws -> Void = {
            description in
            if description.type == .rollback {
                throw ClientError("Injected native rollback failure")
            }
            try await subscriber.setRemoteDescription(description)
        }
        mockPeerConnection.stub(for: .setRemoteDescription, with: setRemote)
        let rejoinRequested = expectation(description: "Rejoin requested")
        let cancellable = subject.disconnectedPublisher.sink {
            rejoinRequested.fulfill()
        }
        defer { cancellable.cancel() }
        var offer = Stream_Video_Sfu_Event_SubscriberOffer()
        offer.sdp = try await sfu.offer(for: .defaultConstraints).sdp
        mockSFUStack.receiveEvent(.subscriberOffer(offer))
        await safeFulfillment(of: [rejoinRequested])

        let replayed = Atomic(wrappedValue: 0)
        let late = subject.disconnectedPublisher.sink {
            replayed.mutate { $0 += 1 }
        }
        defer { late.cancel() }

        XCTAssertEqual(replayed.wrappedValue, 0)
    }

    func test_handleSubscriberOffer_answerFails_nextValidOfferSucceeds()
        async throws {
        peerType = .subscriber
        mockSFUStack.setConnectionState(to: .connected(healthCheckInfo: .init()))
        let subscriber = try makeNativePeerConnection()
        let failedOfferPeer = try makeNativePeerConnection(
            trackTypes: [.audio, .video]
        )
        let validOfferPeer = try makeNativePeerConnection(trackTypes: [.audio])
        mockPeerConnection.wrappedPeerConnection = subscriber
        let peerConnection = mockPeerConnection!
        let answer: @Sendable () async throws -> RTCSessionDescription = {
            [weak peerConnection] in
            if peerConnection?.timesCalled(.answer) == 1 {
                throw ClientError("Injected answer creation failure")
            }
            return try await subscriber.answer(for: .defaultConstraints)
        }
        mockPeerConnection.stub(for: .answer, with: answer)
        _ = subject

        var failedOffer = Stream_Video_Sfu_Event_SubscriberOffer()
        failedOffer.sdp = try await failedOfferPeer.offer(
            for: .defaultConstraints
        ).sdp
        var validOffer = Stream_Video_Sfu_Event_SubscriberOffer()
        validOffer.sdp = try await validOfferPeer.offer(
            for: .defaultConstraints
        ).sdp
        mockSFUStack.receiveEvent(.subscriberOffer(failedOffer))
        mockSFUStack.receiveEvent(.subscriberOffer(validOffer))

        await fulfillment { [mockSFUStack] in
            mockSFUStack?.service.sendAnswerWasCalledWithRequest != nil
        }
        XCTAssertEqual(mockPeerConnection.timesCalled(.answer), 2)
        XCTAssertEqual(subscriber.remoteDescription?.sdp, validOffer.sdp)
        XCTAssertEqual(subscriber.signalingState, .stable)
    }

    func test_handleSubscriberOffer_rollbackFails_requestsRejoin() async throws {
        peerType = .subscriber
        let subscriber = try makeNativePeerConnection()
        let sfu = try makeNativePeerConnection(trackTypes: [.audio])
        mockPeerConnection.wrappedPeerConnection = subscriber
        let answer: @Sendable () async throws -> RTCSessionDescription = {
            throw ClientError("Injected answer failure")
        }
        mockPeerConnection.stub(for: .answer, with: answer)
        let setRemote: @Sendable (RTCSessionDescription) async throws -> Void = {
            description in
            if description.type == .rollback {
                throw ClientError("Injected native rollback failure")
            }
            try await subscriber.setRemoteDescription(description)
        }
        mockPeerConnection.stub(for: .setRemoteDescription, with: setRemote)
        let rejoinRequested = expectation(description: "Rejoin requested")
        let cancellable = subject.disconnectedPublisher.sink {
            rejoinRequested.fulfill()
        }
        defer { cancellable.cancel() }
        var offer = Stream_Video_Sfu_Event_SubscriberOffer()
        offer.sdp = try await sfu.offer(for: .defaultConstraints).sdp

        mockSFUStack.receiveEvent(.subscriberOffer(offer))

        await safeFulfillment(of: [rejoinRequested])
        XCTAssertEqual(subscriber.signalingState, .haveRemoteOffer)
        XCTAssertNil(mockSFUStack.service.sendAnswerWasCalledWithRequest)
    }

    func test_handleSubscriberOffer_renegotiationFails_restoresCommittedSDP()
        async throws {
        peerType = .subscriber
        let subscriber = try makeNativePeerConnection()
        let sfu = try makeNativePeerConnection(trackTypes: [.audio])
        let failedOfferPeer = try makeNativePeerConnection(
            trackTypes: [.audio, .video]
        )
        let peerConnection = mockPeerConnection!
        peerConnection.wrappedPeerConnection = subscriber
        let committedOffer = try await sfu.offer(for: .defaultConstraints)
        let answer: @Sendable () async throws -> RTCSessionDescription = {
            [weak peerConnection] in
            if peerConnection?.timesCalled(.answer) == 2 {
                throw ClientError("Injected renegotiation failure")
            }
            return try await subscriber.answer(for: .defaultConstraints)
        }
        peerConnection.stub(for: .answer, with: answer)
        let setRemote: @Sendable (RTCSessionDescription) async throws -> Void = {
            [weak peerConnection] description in
            if description.type == .offer,
               peerConnection?.timesCalled(.answer) == 2 {
                XCTAssertEqual(subscriber.signalingState, .stable)
                XCTAssertEqual(
                    subscriber.remoteDescription?.sdp, committedOffer.sdp
                )
            }
            try await subscriber.setRemoteDescription(description)
        }
        peerConnection.stub(for: .setRemoteDescription, with: setRemote)
        let recovered = expectation(description: "Renegotiation recovered")
        let sendAnswer: @Sendable (Stream_Video_Sfu_Signal_SendAnswerRequest)
            async throws -> Stream_Video_Sfu_Signal_SendAnswerResponse = { _ in
                if peerConnection.timesCalled(.answer) == 3 {
                    recovered.fulfill()
                }
                return .init()
            }
        mockSFUStack.service.stub(for: .sendAnswer, with: sendAnswer)
        _ = subject
        var offer = Stream_Video_Sfu_Event_SubscriberOffer()
        offer.sdp = committedOffer.sdp
        var failedOffer = Stream_Video_Sfu_Event_SubscriberOffer()
        failedOffer.sdp = try await failedOfferPeer.offer(
            for: .defaultConstraints
        ).sdp

        mockSFUStack.receiveEvent(.subscriberOffer(offer))
        mockSFUStack.receiveEvent(.subscriberOffer(failedOffer))
        mockSFUStack.receiveEvent(.subscriberOffer(offer))

        await safeFulfillment(of: [recovered])
        XCTAssertEqual(subscriber.signalingState, .stable)
    }

    func test_handleSubscriberOffer_sendAnswerRejected_keepsCommittedSDP()
        async throws {
        peerType = .subscriber
        let subscriber = try makeNativePeerConnection()
        let sfu = try makeNativePeerConnection(trackTypes: [.audio])
        mockPeerConnection.wrappedPeerConnection = subscriber
        let answer: @Sendable () async throws -> RTCSessionDescription = {
            try await subscriber.answer(for: .defaultConstraints)
        }
        mockPeerConnection.stub(for: .answer, with: answer)
        let secondAnswerSent = expectation(description: "Second answer sent")
        let peerConnection = mockPeerConnection!
        let sendAnswer: @Sendable (Stream_Video_Sfu_Signal_SendAnswerRequest)
            async throws -> Stream_Video_Sfu_Signal_SendAnswerResponse = { _ in
                var response = Stream_Video_Sfu_Signal_SendAnswerResponse()
                if peerConnection.timesCalled(.answer) == 1 {
                    response.error.code = .requestValidationFailed
                    response.error.message = "Injected SendAnswer rejection"
                } else {
                    secondAnswerSent.fulfill()
                }
                return response
            }
        mockSFUStack.service.stub(for: .sendAnswer, with: sendAnswer)
        _ = subject
        var offer = Stream_Video_Sfu_Event_SubscriberOffer()
        offer.sdp = try await sfu.offer(for: .defaultConstraints).sdp
        mockSFUStack.receiveEvent(.subscriberOffer(offer))
        mockSFUStack.receiveEvent(.subscriberOffer(offer))
        await safeFulfillment(of: [secondAnswerSent])
        XCTAssertEqual(subscriber.remoteDescription?.sdp, offer.sdp)
        XCTAssertEqual(subscriber.signalingState, .stable)
        XCTAssertFalse(
            mockPeerConnection.recordedInputPayload(
                RTCSessionDescription.self, for: .setRemoteDescription
            )?.contains { $0.type == .rollback } ?? false
        )
    }

    func test_handleSubscriberOffer_prepareForClosingDuringRollback_doesNotRequestRejoin()
        async throws {
        peerType = .subscriber
        let subscriber = try makeNativePeerConnection()
        let sfu = try makeNativePeerConnection(trackTypes: [.audio])
        let peerConnection = mockPeerConnection!
        peerConnection.wrappedPeerConnection = subscriber
        let answer: @Sendable () async throws -> RTCSessionDescription = {
            throw ClientError("Injected answer failure")
        }
        peerConnection.stub(for: .answer, with: answer)
        let rollbackStarted = expectation(description: "Rollback started")
        let rollbackCompleted = expectation(description: "Rollback completed")
        let rejoinRequested = expectation(description: "Rejoin requested")
        rejoinRequested.isInverted = true
        let gate = Atomic(wrappedValue: [CheckedContinuation<Void, Never>]())
        defer { gate.mutate { $0.popLast()?.resume() } }
        let setRemote: @Sendable (RTCSessionDescription) async throws -> Void = {
            description in
            if description.type == .rollback {
                // Hold the native completion even when its task is canceled.
                await withCheckedContinuation { continuation in
                    gate.mutate { $0.append(continuation) }
                    rollbackStarted.fulfill()
                }
                rollbackCompleted.fulfill()
                throw ClientError("Rollback completed after close preparation")
            }
            try await subscriber.setRemoteDescription(description)
        }
        peerConnection.stub(for: .setRemoteDescription, with: setRemote)
        let rejoinRequests = CurrentValueSubject<Int, Never>(0)
        let cancellable = subject.disconnectedPublisher.sink {
            rejoinRequests.send(rejoinRequests.value + 1)
            rejoinRequested.fulfill()
        }
        defer { cancellable.cancel() }
        var offer = Stream_Video_Sfu_Event_SubscriberOffer()
        offer.sdp = try await sfu.offer(for: .defaultConstraints).sdp
        mockSFUStack.receiveEvent(.subscriberOffer(offer))
        await safeFulfillment(of: [rollbackStarted])

        await subject.prepareForClosing()
        mockSFUStack.receiveEvent(.subscriberOffer(offer))
        gate.mutate { $0.popLast()?.resume() }
        await safeFulfillment(
            of: [rollbackCompleted, rejoinRequested], timeout: 1
        )

        XCTAssertEqual(rejoinRequests.value, 0)
        XCTAssertEqual(peerConnection.timesCalled(.setRemoteDescription), 2)
        XCTAssertEqual(subscriber.signalingState, .haveRemoteOffer)
    }

    func test_handleSubscriberOffer_subjectIsSubscriber_callsSetRemoteDescription() async throws {
        peerType = .subscriber
        _ = subject

        var offer = Stream_Video_Sfu_Event_SubscriberOffer()
        offer.sdp = .unique
        mockSFUStack.receiveEvent(.subscriberOffer(offer))

        await fulfillment { [mockPeerConnection] in
            mockPeerConnection?.timesCalled(.setRemoteDescription) == 1
        }
        XCTAssertEqual(
            mockPeerConnection.recordedInputPayload(
                RTCSessionDescription.self,
                for: .setRemoteDescription
            )?.first?.sdp,
            offer.sdp
        )
    }

    func test_handleSubscriberOffer_subjectIsSubscriber_callsCreateAnswer() async throws {
        peerType = .subscriber
        _ = subject
        mockPeerConnection.stub(for: .answer, with: RTCSessionDescription(type: .answer, sdp: .unique))

        var offer = Stream_Video_Sfu_Event_SubscriberOffer()
        offer.sdp = .unique
        mockSFUStack.receiveEvent(.subscriberOffer(offer))

        await fulfillment { [mockPeerConnection] in
            mockPeerConnection?.timesCalled(.answer) == 1
        }
    }

    func test_handleSubscriberOffer_subjectIsSubscriber_callsSetLocalDescription() async throws {
        peerType = .subscriber
        _ = subject
        let sdp = String.unique
        mockPeerConnection.stub(for: .answer, with: RTCSessionDescription(type: .answer, sdp: sdp))

        var offer = Stream_Video_Sfu_Event_SubscriberOffer()
        offer.sdp = .unique
        mockSFUStack.receiveEvent(.subscriberOffer(offer))

        await fulfillment { [mockPeerConnection] in
            mockPeerConnection?.timesCalled(.setLocalDescription) == 1
        }

        XCTAssertEqual(
            mockPeerConnection.recordedInputPayload(
                RTCSessionDescription.self,
                for: .setLocalDescription
            )?.first?.sdp,
            sdp
        )
    }

    func test_handleSubscriberOffer_subjectIsSubscriber_afterSFURefresh_handlesOfferOnce() async throws {
        peerType = .subscriber
        _ = subject
        let refreshedWebSocket = MockSFUWebSocket()
        mockSFUStack.nextWebSocket = refreshedWebSocket
        mockSFUStack.adapter.refresh(
            webSocketConfiguration: .init(url: .init(string: "https://getstream.io")!)
        )

        var offer = Stream_Video_Sfu_Event_SubscriberOffer()
        offer.sdp = .unique
        refreshedWebSocket.inject(.subscriberOffer(offer))

        await fulfillment { [mockPeerConnection] in
            (mockPeerConnection?.timesCalled(.setRemoteDescription) ?? 0) >= 1
        }
        await wait(for: 1)
        XCTAssertEqual(mockPeerConnection?.timesCalled(.setRemoteDescription), 1)
    }

    func test_negotiate_subjectIsPublisher_callsSendAnswerOnSFU() async throws {
        mockSFUStack.setConnectionState(to: .connected(healthCheckInfo: .init()))
        peerType = .subscriber
        _ = subject
        let sdp = String.unique
        mockPeerConnection.stub(
            for: .answer,
            with: RTCSessionDescription(type: .offer, sdp: sdp)
        )

        var offer = Stream_Video_Sfu_Event_SubscriberOffer()
        offer.negotiationID = 7
        mockSFUStack.receiveEvent(.subscriberOffer(offer))

        await fulfillment { [mockSFUStack] in
            mockSFUStack?.service.sendAnswerWasCalledWithRequest != nil
        }

        XCTAssertEqual(
            mockSFUStack.service.sendAnswerWasCalledWithRequest?.sessionID,
            sessionId
        )
        XCTAssertEqual(
            mockSFUStack.service.sendAnswerWasCalledWithRequest?.peerType,
            .subscriber
        )
        XCTAssertEqual(
            mockSFUStack.service.sendAnswerWasCalledWithRequest?.sdp,
            sdp
        )
        XCTAssertEqual(
            mockSFUStack.service.sendAnswerWasCalledWithRequest?.negotiationID,
            7
        )
    }

    // MARK: - restartICE

    // MARK: publisher

    func test_restartICE_subjectIsPublisher_withPublishedTracks_triggersNegotiation() async throws {
        _ = subject
        mockLocalMediaAdapterA.stub(for: .trackInfo, with: [Stream_Video_Sfu_Models_TrackInfo()])

        subject.restartICE()

        await fulfillment { [mockPeerConnection] in
            mockPeerConnection?.timesCalled(.offer) == 1
        }

        XCTAssertEqual(
            mockPeerConnection.recordedInputPayload(
                RTCMediaConstraints.self,
                for: .offer
            )?.first,
            .iceRestartConstraints
        )
    }

    func test_restartICE_subjectIsPublisher_withoutPublishedTracks_doesNotTriggerNegotiation() async throws {
        _ = subject

        subject.restartICE()

        await wait(for: 1)
        XCTAssertEqual(mockPeerConnection?.timesCalled(.offer), 0)
    }

    func test_restartICE_subjectIsPublisher_eventWasPublished() async throws {
        _ = subject
        let expectation = self.expectation(description: "RestartICEEvent was not received.")
        let cancellable: AnyCancellable? = mockPeerConnection!
            .publisher
            .compactMap { $0 as? StreamRTCPeerConnection.RestartICEEvent }
            .sink { _ in expectation.fulfill() }
        defer { cancellable?.cancel() }

        subject.restartICE()

        await safeFulfillment(of: [expectation])
    }

    // MARK: subscriber

    func test_restartICE_subjectIsSubscriber_callsRestartICEOnSFU() async throws {
        peerType = .subscriber
        _ = subject

        subject.restartICE()

        await fulfillment { [mockSFUStack] in
            mockSFUStack?.service.iceRestartWasCalledWithRequest?.sessionID == self.sessionId
        }

        XCTAssertEqual(mockSFUStack?.service.iceRestartWasCalledWithRequest?.peerType, .subscriber)
    }

    func test_restartICE_afterClose_doesNotCallSFU() async throws {
        peerType = .subscriber
        _ = subject
        await subject.close()
        var restartICEEventCount = 0
        let cancellable: AnyCancellable? = mockPeerConnection!
            .publisher
            .compactMap { $0 as? StreamRTCPeerConnection.RestartICEEvent }
            .sink { _ in restartICEEventCount += 1 }
        defer { cancellable?.cancel() }

        subject.restartICE()

        XCTAssertEqual(restartICEEventCount, 0)
        XCTAssertNil(mockSFUStack.service.iceRestartWasCalledWithRequest)
    }

    func test_restartICE_subjectIsSubscriber_eventWasPublished() async throws {
        peerType = .subscriber
        _ = subject
        let expectation = self.expectation(description: "RestartICEEvent was not received.")
        let cancellable: AnyCancellable? = mockPeerConnection!
            .publisher
            .compactMap { $0 as? StreamRTCPeerConnection.RestartICEEvent }
            .sink { _ in expectation.fulfill() }
        defer { cancellable?.cancel() }

        subject.restartICE()

        await safeFulfillment(of: [expectation])
    }

    // MARK: - restartICE SFU Event

    // MARK: publisher

    func test_restartICE_subjectIsPublisher_withPublishedTracks_whenSFUEventReceived_triggersNegotiation() async throws {
        _ = subject
        mockLocalMediaAdapterA.stub(for: .trackInfo, with: [Stream_Video_Sfu_Models_TrackInfo()])

        var payload = Stream_Video_Sfu_Event_ICERestart()
        payload.peerType = .publisherUnspecified
        mockSFUStack.receiveEvent(.iceRestart(payload))

        await fulfillment { [mockPeerConnection] in
            mockPeerConnection?.timesCalled(.offer) == 1
        }

        XCTAssertEqual(
            mockPeerConnection.recordedInputPayload(
                RTCMediaConstraints.self,
                for: .offer
            )?.first,
            .iceRestartConstraints
        )
    }

    func test_restartICE_subjectIsPublisher_withoutPublishedTracks_whenSFUEventReceived_doesNotTriggerNegotiation() async throws {
        _ = subject

        var payload = Stream_Video_Sfu_Event_ICERestart()
        payload.peerType = .publisherUnspecified
        mockSFUStack.receiveEvent(.iceRestart(payload))

        await wait(for: 1)
        XCTAssertEqual(mockPeerConnection?.timesCalled(.offer), 0)
    }

    func test_restartICE_subjectIsPublisher_withPublishedTracks_whenSFUEventReceivedWithPeerTypeNonPublisher_doesNotTriggerNegotiation(
    ) async throws {
        _ = subject
        mockLocalMediaAdapterA.stub(for: .trackInfo, with: [Stream_Video_Sfu_Models_TrackInfo()])

        var payload = Stream_Video_Sfu_Event_ICERestart()
        payload.peerType = .subscriber
        mockSFUStack.receiveEvent(.iceRestart(payload))

        await wait(for: 1)
        XCTAssertEqual(mockPeerConnection?.timesCalled(.offer), 0)
    }

    // MARK: subscriber

    func test_restartICE_subjectIsSubscribers_whenSFUEventReceived_callsRestartICEOnSFU() async throws {
        peerType = .subscriber
        _ = subject

        var payload = Stream_Video_Sfu_Event_ICERestart()
        payload.peerType = .subscriber
        mockSFUStack.receiveEvent(.iceRestart(payload))

        await fulfillment { [mockSFUStack] in
            mockSFUStack?.service.iceRestartWasCalledWithRequest?.sessionID == self.sessionId
        }
    }

    func test_restartICE_subjectIsSubscribers_whenSFUEventReceivedWithPeerTypeNonSubscriber_noCallsRestartICEOnSFUHappen(
    ) async throws {
        peerType = .subscriber
        _ = subject

        var payload = Stream_Video_Sfu_Event_ICERestart()
        payload.peerType = .publisherUnspecified
        mockSFUStack.receiveEvent(.iceRestart(payload))

        await wait(for: 1)
        XCTAssertNil(mockSFUStack?.service.iceRestartWasCalledWithRequest)
    }

    // MARK: - Private helpers

    private var rejectionResponse: Stream_Video_Sfu_Signal_SetPublisherResponse {
        var response = Stream_Video_Sfu_Signal_SetPublisherResponse()
        response.error.code = .requestValidationFailed
        response.error.message = "Injected SetPublisher rejection"
        return response
    }

    private func stubOffer(of publisher: StreamRTCPeerConnection) {
        let offer: @Sendable () async throws -> RTCSessionDescription = {
            try await publisher.offer(for: .defaultConstraints)
        }
        mockPeerConnection.stub(for: .offer, with: offer)
    }

    /// Records each publisher negotiation outcome with the signaling state
    /// of `publisher` at the moment it was emitted.
    private func observePublisherNegotiations(
        of publisher: StreamRTCPeerConnection? = nil
    ) -> (
        outcomes: Atomic<[(Bool, RTCSignalingState?)]>,
        cancellable: AnyCancellable
    ) {
        let outcomes = Atomic<[(Bool, RTCSignalingState?)]>(wrappedValue: [])
        let cancellable = subject.publisherNegotiationPublisher.sink { accepted in
            outcomes.mutate { $0.append((accepted, publisher?.signalingState)) }
        }
        return (outcomes, cancellable)
    }

    /// Fulfills `completed` once the native rollback of `publisher` ran.
    private func stubRollback(
        on publisher: StreamRTCPeerConnection,
        completed: XCTestExpectation
    ) {
        let setLocal: @Sendable (RTCSessionDescription) async throws -> Void = {
            description in
            try await publisher.setLocalDescription(description)
            if description.type == .rollback { completed.fulfill() }
        }
        mockPeerConnection.stub(for: .setLocalDescription, with: setLocal)
    }

    /// Makes the native rollback of `publisher` fail.
    private func stubFailingRollback(on publisher: StreamRTCPeerConnection) {
        let setLocal: @Sendable (RTCSessionDescription) async throws -> Void = {
            description in
            if description.type == .rollback {
                throw ClientError("Injected native rollback failure")
            }
            try await publisher.setLocalDescription(description)
        }
        mockPeerConnection.stub(for: .setLocalDescription, with: setLocal)
    }

    private func makeNativePeerConnection(
        trackTypes: [TrackType] = []
    ) throws -> StreamRTCPeerConnection {
        let configuration = RTCConfiguration()
        configuration.sdpSemantics = .unifiedPlan
        let result = try StreamRTCPeerConnection(
            peerConnectionFactory,
            configuration: configuration
        )
        nativePeerConnections.append(result)
        for trackType in trackTypes {
            let track: RTCMediaStreamTrack = trackType == .audio
                ? peerConnectionFactory.mockAudioTrack()
                : peerConnectionFactory.mockVideoTrack(forScreenShare: false)
            _ = result.addTransceiver(
                trackType: trackType, with: track, init: .init()
            )
        }
        return result
    }

    private func simulateConcurrentPeerConnectionSetUp(
        callSettings: CallSettings = .init(),
        ownCapabilities: [OwnCapability] = [],
        setUpDelay: TimeInterval = 0,
        shouldFail: Bool = false,
        _ operation: @escaping @Sendable () async throws -> Void
    ) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                guard !shouldFail else { return }
                if setUpDelay > 0 {
                    await self.wait(for: setUpDelay)
                }
                try await self.subject.setUp(
                    with: callSettings,
                    ownCapabilities: ownCapabilities
                )
                self.subject.completeSetUp()
            }

            group.addTask {
                try await operation()
            }

            try await group.waitForAll()
        }
    }
}
