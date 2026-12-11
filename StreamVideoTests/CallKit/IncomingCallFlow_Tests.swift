//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
import StreamCore
@testable import StreamVideo
@preconcurrency import XCTest

@MainActor
final class IncomingCallFlow_Tests: XCTestCase, @unchecked Sendable {

    private typealias HandledReason = StreamRejectionReasonProvider.HandledCallReason

    private lazy var user: User! = .init(id: "test")
    private lazy var callId: String! = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10))
    private lazy var cid: String! = "default:\(callId!)"
    private lazy var callUUID: UUID! = .init()
    private lazy var registry: CallKitCallRegistry! = .init()
    private lazy var disposableBag: DisposableBag! = .init()
    private lazy var mockPermissions: MockPermissionsStore! = .init()
    private lazy var mockApplicationStateAdapter: MockAppStateAdapter! = .init()
    private lazy var mockedStreamVideo: MockStreamVideo! = makeStreamVideo()
    private lazy var service: RecordingIncomingFlowService! = {
        let service = RecordingIncomingFlowService()
        service.streamVideo = mockedStreamVideo
        return service
    }()

    private lazy var subject: IncomingCallFlow! = .init(
        service: service,
        registry: registry,
        disposableBag: disposableBag
    )

    private var previousStreamVideo: StreamVideo?
    private var previousCallCache: CallCache?

    override func setUp() async throws {
        try await super.setUp()
        previousStreamVideo = StreamVideoProviderKey.currentValue
        previousCallCache = InjectedValues[\.callCache]
        InjectedValues[\.callCache] = CallCache()
        _ = mockPermissions
        mockApplicationStateAdapter.makeShared()
        _ = mockedStreamVideo
    }

    override func tearDown() async throws {
        disposableBag?.removeAll()
        subject = nil
        service = nil
        registry = nil
        disposableBag = nil
        mockApplicationStateAdapter.dismante()
        mockApplicationStateAdapter = nil
        mockPermissions.dismantle()
        mockPermissions = nil
        mockedStreamVideo = nil
        user = nil
        InjectedValues[\.callCache] = previousCallCache ?? CallCache()
        previousCallCache = nil
        StreamVideoProviderKey.currentValue = previousStreamVideo
        previousStreamVideo = nil
        try await super.tearDown()
    }

    // MARK: - start

    func test_start_clientIsConnected_storesCreatorAndStartsTheRingingTimer() async throws {
        let response = makeResponse()
        let call = makeCall(response: response)
        let registration = register(call)
        let timerStarted = expectation(description: "Ringing timer started.")
        service.onSetUpRingingTimer = { timerStarted.fulfill() }

        start(registration)

        await safeFulfillment(of: [timerStarted])
        XCTAssertEqual(service.ringingTimerResponses.count, 1)
        XCTAssertEqual(service.ringingTimerResponses.first?.call.cid, cid)
        XCTAssertEqual(registry.createdBy(of: registration)?.id, response.call.createdBy.id)
        XCTAssertEqual(mockedStreamVideo.state.ringingCall?.cId, call.cId)
        XCTAssertTrue(service.endedCalls.isEmpty)
        XCTAssertEqual(call.timesCalled(.get), 1)
    }

    func test_start_connectFails_endsTheCallAsReportFailed() async throws {
        struct ConnectionError: Error {}
        mockedStreamVideo.state.connection = .disconnected(error: nil)
        mockedStreamVideo.stub(for: .connect, with: ConnectionError())
        let call = makeCall(response: makeResponse())
        let ended = expectation(description: "Call ended.")
        service.onCallEnded = { ended.fulfill() }

        start(register(call))

        await safeFulfillment(of: [ended])
        XCTAssertEqual(
            service.endedCalls,
            [.init(cid: cid, ringingTimedOut: false, leaveReason: HandledReason.reportCallFailed.rawValue)]
        )
        XCTAssertEqual(call.timesCalled(.get), 0)
        XCTAssertTrue(service.ringingTimerResponses.isEmpty)
    }

    func test_start_clientIsDisconnectedAndServiceHasNoClient_skipsConnecting() async throws {
        struct ConnectionError: Error {}
        mockedStreamVideo.state.connection = .disconnected(error: nil)
        mockedStreamVideo.stub(for: .connect, with: ConnectionError())
        service.streamVideo = nil
        let call = makeCall(response: makeResponse())
        let timerStarted = expectation(description: "Ringing timer started.")
        service.onSetUpRingingTimer = { timerStarted.fulfill() }

        start(register(call))

        await safeFulfillment(of: [timerStarted])
        XCTAssertTrue(service.endedCalls.isEmpty)
    }

    func test_start_callWasHandledElsewhere_endsTheCallWithTheReasonAndSkipsTheTimer() async throws {
        service.handledReason = "handled-elsewhere"
        let call = makeCall(response: makeResponse())
        let registration = register(call)
        let ended = expectation(description: "Call ended.")
        service.onCallEnded = { ended.fulfill() }

        start(registration)

        await safeFulfillment(of: [ended])
        XCTAssertEqual(
            service.endedCalls,
            [.init(cid: cid, ringingTimedOut: false, leaveReason: "handled-elsewhere")]
        )
        XCTAssertTrue(service.ringingTimerResponses.isEmpty)
        XCTAssertNil(registry.createdBy(of: registration))
    }

    func test_start_getFails_endsTheCallAsReportFailed() async throws {
        let call = makeCall(response: makeResponse())
        call.onGet = { throw ClientError("GET failed") }
        let ended = expectation(description: "Call ended.")
        service.onCallEnded = { ended.fulfill() }

        start(register(call))

        await safeFulfillment(of: [ended])
        XCTAssertEqual(
            service.endedCalls,
            [.init(cid: cid, ringingTimedOut: false, leaveReason: HandledReason.reportCallFailed.rawValue)]
        )
        XCTAssertTrue(service.ringingTimerResponses.isEmpty)
    }

    func test_start_microphonePermissionIsMissingInBackgroundAndPolicyIsEndCall_endsTheCallWithoutLoadingIt() async throws {
        service.missingPermissionPolicy = .endCall
        mockApplicationStateAdapter.stubbedState = .background
        await denyMicrophonePermission()
        let call = makeCall(response: makeResponse())
        let ended = expectation(description: "Call ended.")
        service.onCallEnded = { ended.fulfill() }

        start(register(call))

        await safeFulfillment(of: [ended])
        XCTAssertEqual(
            service.endedCalls,
            [.init(cid: cid, ringingTimedOut: false, leaveReason: HandledReason.reportCallFailed.rawValue)]
        )
        XCTAssertEqual(call.timesCalled(.get), 0)
    }

    // MARK: - start (registration changes)

    func test_start_registrationIsRemovedBeforeTheTaskRuns_doesNothing() async throws {
        let call = makeCall(response: makeResponse())
        let registration = register(call)

        start(registration)
        registry.remove(callUUID)

        await waitForTasks()
        XCTAssertEqual(call.timesCalled(.get), 0)
        XCTAssertNil(mockedStreamVideo.state.ringingCall)
        XCTAssertTrue(service.endedCalls.isEmpty)
        XCTAssertTrue(service.ringingTimerResponses.isEmpty)
    }

    func test_start_callIsAnsweredBeforeTheTaskRuns_doesNothing() async throws {
        let call = makeCall(response: makeResponse())
        let registration = register(call)

        start(registration)
        registry.markAnswered(registration)

        await waitForTasks()
        XCTAssertEqual(call.timesCalled(.get), 0)
        XCTAssertNil(mockedStreamVideo.state.ringingCall)
        XCTAssertTrue(service.endedCalls.isEmpty)
        XCTAssertTrue(service.ringingTimerResponses.isEmpty)
    }

    func test_start_callIsAnsweredWhileGetIsSuspended_doesNotStartTheTimerOrEndTheCall() async throws {
        let call = makeCall(response: makeResponse())
        let registration = register(call)
        let gate = suspendGet(of: call)

        start(registration)
        await fulfillment { call.timesCalled(.get) == 1 }
        registry.markAnswered(registration)
        gate.finish()

        await waitForTasks()
        XCTAssertTrue(service.endedCalls.isEmpty)
        XCTAssertTrue(service.ringingTimerResponses.isEmpty)
        XCTAssertNil(registry.createdBy(of: registration))
    }

    func test_start_registrationIsReplacedBeforeTheTaskRuns_doesNothing() async throws {
        let call = makeCall(response: makeResponse())
        let registration = register(call)

        start(registration)
        let replacement = replaceRegistration(of: call)

        await waitForTasks()
        XCTAssertEqual(call.timesCalled(.get), 0)
        XCTAssertNil(mockedStreamVideo.state.ringingCall)
        XCTAssertTrue(service.endedCalls.isEmpty)
        XCTAssertTrue(service.ringingTimerResponses.isEmpty)
        XCTAssertNil(registry.createdBy(of: replacement))
    }

    func test_start_registrationIsReplacedWhileGetIsSuspended_doesNotStartTheTimerOrEndTheCall() async throws {
        let call = makeCall(response: makeResponse())
        let registration = register(call)
        let gate = suspendGet(of: call)

        start(registration)
        await fulfillment { call.timesCalled(.get) == 1 }
        let replacement = replaceRegistration(of: call)
        gate.finish()

        await waitForTasks()
        XCTAssertTrue(service.endedCalls.isEmpty)
        XCTAssertTrue(service.ringingTimerResponses.isEmpty)
        XCTAssertNil(registry.createdBy(of: replacement))
        XCTAssertNil(registry.createdBy(of: registration))
    }

    func test_start_registrationIsReplacedWhileGetIsSuspendedAndGetFails_doesNotEndTheCall() async throws {
        let call = makeCall(response: makeResponse())
        let registration = register(call)
        let gate = suspendGet(of: call, fails: true)

        start(registration)
        await fulfillment { call.timesCalled(.get) == 1 }
        _ = replaceRegistration(of: call)
        gate.finish()

        await waitForTasks()
        XCTAssertTrue(service.endedCalls.isEmpty)
        XCTAssertTrue(service.ringingTimerResponses.isEmpty)
    }

    func test_start_callIsRemovedWhileGetIsSuspendedAndGetFails_doesNotEndTheCall() async throws {
        let call = makeCall(response: makeResponse())
        let registration = register(call)
        let gate = suspendGet(of: call, fails: true)

        start(registration)
        await fulfillment { call.timesCalled(.get) == 1 }
        registry.remove(callUUID)
        gate.finish()

        await waitForTasks()
        XCTAssertTrue(service.endedCalls.isEmpty)
        XCTAssertTrue(service.ringingTimerResponses.isEmpty)
    }

    func test_start_callIsAnsweredWhileGetIsSuspendedAndGetFails_doesNotEndTheCall() async throws {
        let call = makeCall(response: makeResponse())
        let registration = register(call)
        let gate = suspendGet(of: call, fails: true)

        start(registration)
        await fulfillment { call.timesCalled(.get) == 1 }
        registry.markAnswered(registration)
        gate.finish()

        await waitForTasks()
        XCTAssertTrue(service.endedCalls.isEmpty)
    }

    func test_start_serviceIsReleasedBeforeTheTaskRuns_doesNothing() async throws {
        let call = makeCall(response: makeResponse())
        let registration = register(call)
        _ = subject

        start(registration)
        service = nil

        await waitForTasks()
        XCTAssertEqual(call.timesCalled(.get), 0)
        XCTAssertNil(mockedStreamVideo.state.ringingCall)
    }

    // MARK: - Private helpers

    private func start(_ registration: CallKitCallRegistry.Registration) {
        subject.start(
            pushCid: cid,
            callUUID: callUUID,
            registration: registration,
            streamVideo: mockedStreamVideo,
            callerName: "Test Caller",
            callerId: "caller-id",
            hasVideo: false
        )
    }

    private func register(_ call: MockCall) -> CallKitCallRegistry.Registration {
        _ = registry.register(cid: call.cId, callUUID: callUUID, call: call)
        return registry.registration(for: callUUID)!
    }

    /// Removes the registration and registers the same call again at the same
    /// UUID, so only the registration differs.
    private func replaceRegistration(of call: MockCall) -> CallKitCallRegistry.Registration {
        registry.remove(callUUID)
        return register(call)
    }

    private func makeStreamVideo() -> MockStreamVideo {
        let streamVideo = MockStreamVideo(
            stubbedProperty: [
                MockStreamVideo.propertyKey(for: \.state): MockStreamVideo.State(user: user)
            ],
            user: user
        )
        streamVideo.state.connection = .connected
        return streamVideo
    }

    private func makeResponse() -> GetCallResponse {
        .dummy(
            call: .dummy(
                cid: cid,
                id: callId,
                settings: .dummy(ring: .dummy(autoCancelTimeoutMs: 10 * 1000)),
                type: .default
            )
        )
    }

    private func makeCall(
        response: GetCallResponse,
        stubsClient: Bool = true
    ) -> MockCall {
        let call = MockCall(
            .dummy(
                callId: callId,
                callController: .dummy(callId: callId)
            )
        )
        call.stub(for: .get, with: response)
        call.stub(for: \.state, with: .init(.dummy()))
        if stubsClient {
            mockedStreamVideo.stub(for: .call, with: call)
        }
        return call
    }

    /// Suspends the call's GET until the returned stream is finished.
    private func suspendGet(
        of call: MockCall,
        fails: Bool = false
    ) -> AsyncStream<Void>.Continuation {
        let (gate, continuation) = AsyncStream<Void>.makeStream()
        call.onGet = {
            for await _ in gate {}
            if fails { throw ClientError("GET failed") }
        }
        return continuation
    }

    private func denyMicrophonePermission() async {
        mockPermissions.stubMicrophonePermission(.denied)
        let permissions = InjectedValues[\.permissions]
        await fulfillment { !permissions.hasMicrophonePermission }
    }

    /// Waits until every task of the flow has finished.
    private func waitForTasks() async {
        let bag: DisposableBag = disposableBag
        await fulfillment { bag.isEmpty }
    }
}

private final class RecordingIncomingFlowService: CallKitService, @unchecked Sendable {

    struct EndedCall: Equatable {
        var cid: String
        var ringingTimedOut: Bool
        var leaveReason: String?
    }

    var handledReason: String?
    var onCallEnded: (@Sendable () -> Void)?
    var onSetUpRingingTimer: (@Sendable () -> Void)?
    private(set) var endedCalls: [EndedCall] = []
    private(set) var ringingTimerResponses: [GetCallResponse] = []

    override func callEnded(
        _ cId: String,
        ringingTimedOut: Bool,
        leaveReason: String? = nil
    ) {
        endedCalls.append(.init(cid: cId, ringingTimedOut: ringingTimedOut, leaveReason: leaveReason))
        onCallEnded?()
    }

    override func setUpRingingTimer(for callState: GetCallResponse) {
        ringingTimerResponses.append(callState)
        onSetUpRingingTimer?()
    }

    override func checkIfCallWasHandled(callState: GetCallResponse) -> String? {
        handledReason
    }
}
