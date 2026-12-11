//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import CallKit
import Foundation
import StreamCore
@testable import StreamVideo
@preconcurrency import XCTest

@MainActor
final class EndFlow_Tests: XCTestCase, @unchecked Sendable {

    private typealias HandledReason = StreamRejectionReasonProvider.HandledCallReason

    private lazy var user: User! = .init(id: "test")
    private lazy var callId: String! = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10))
    private lazy var cid: String! = "default:\(callId!)"
    private lazy var callUUID: UUID! = .init()
    private lazy var registry: CallKitCallRegistry! = .init()
    private lazy var disposableBag: DisposableBag! = .init()
    private lazy var adapter: MockCallBackendSystemAdapter! = .init()
    private lazy var callCache: CallCache! = .init()
    private lazy var reasonProvider: RecordingRejectionReasonProvider! = .init()
    private lazy var mockedStreamVideo: MockStreamVideo! = {
        let streamVideo = MockStreamVideo(
            stubbedProperty: [
                MockStreamVideo.propertyKey(for: \.state): MockStreamVideo.State(user: user)
            ],
            user: user
        )
        streamVideo.rejectionReasonProvider = reasonProvider
        return streamVideo
    }()

    private lazy var service: RecordingEndFlowService! = {
        let service = RecordingEndFlowService()
        let adapter: MockCallBackendSystemAdapter = adapter
        service.onRequestTransaction = { try await adapter.request($0) }
        service.streamVideo = mockedStreamVideo
        return service
    }()

    private lazy var timerFlow: RingingTimerFlow! = .init(service: service)
    private lazy var events: CallKitEventRecorder! = .init(service.eventPipelineSubject)
    private lazy var subject: EndFlow! = .init(
        registry: registry,
        adapter: adapter,
        requester: .init(service: service),
        eventPipelineSubject: service.eventPipelineSubject,
        streamVideo: { [weak service] in service?.streamVideo },
        disposableBag: disposableBag,
        timerFlow: timerFlow
    )

    private var previousStreamVideo: StreamVideo?
    private var callEndedRecorder: CallEndedNotificationRecorder!
    private var madeCalls: [MockCall] = []
    private var previousCallCache: CallCache?

    override func setUp() async throws {
        try await super.setUp()
        previousStreamVideo = StreamVideoProviderKey.currentValue
        callEndedRecorder = CallEndedNotificationRecorder()
        previousCallCache = InjectedValues[\.callCache]
        InjectedValues[\.callCache] = callCache
        _ = mockedStreamVideo
        _ = events
    }

    override func tearDown() async throws {
        let recorder: CallEndedNotificationRecorder = callEndedRecorder
        for call in madeCalls where call.timesCalled(.leave) > 0 {
            await fulfillment { recorder.hasEnded(call) }
        }
        madeCalls = []
        callEndedRecorder = nil
        disposableBag?.removeAll()
        subject = nil
        events = nil
        timerFlow?.cancel()
        timerFlow = nil
        service = nil
        adapter = nil
        registry = nil
        disposableBag = nil
        mockedStreamVideo = nil
        reasonProvider = nil
        user = nil
        callCache = nil
        InjectedValues[\.callCache] = previousCallCache ?? CallCache()
        previousCallCache = nil
        StreamVideoProviderKey.currentValue = previousStreamVideo
        previousStreamVideo = nil
        try await super.tearDown()
    }

    // MARK: - callEnded

    func test_callEnded_unknownCid_requestsNothing() async throws {
        register(makeCall())

        subject.callEnded("default:\(String.unique)", ringingTimedOut: false)

        let invocations = await drainInvocations()
        XCTAssertTrue(invocations.isEmpty)
        XCTAssertNil(registry.leaveReason(of: try XCTUnwrap(registry.registration(for: callUUID))))
    }

    func test_callEnded_firstCall_storesTheCauseAndRequestsTheEnd() async throws {
        let registration = register(makeCall())

        subject.callEnded(cid, ringingTimedOut: true, leaveReason: "reason")

        let invocations = await drainInvocations()
        XCTAssertEqual(invocations.count, 1)
        guard case let .requestEnd(requestedUUID)? = invocations.first else {
            return XCTFail("Expected requestEnd.")
        }
        XCTAssertEqual(requestedUUID, callUUID)
        XCTAssertTrue(registry.ringingTimedOut(of: registration))
        XCTAssertEqual(registry.leaveReason(of: registration), "reason")
    }

    func test_callEnded_secondCall_keepsTheFirstCauseAndRequestsTheEndOnce() async throws {
        let registration = register(makeCall())

        subject.callEnded(cid, ringingTimedOut: false, leaveReason: "first")
        subject.callEnded(cid, ringingTimedOut: true, leaveReason: "second")

        let invocations = await drainInvocations()
        XCTAssertEqual(invocations.count, 1)
        XCTAssertEqual(registry.leaveReason(of: registration), "first")
        XCTAssertFalse(registry.ringingTimedOut(of: registration))
        XCTAssertTrue(registry.isEndedElsewhere(of: registration))
    }

    func test_callEnded_serviceIsReleasedBeforeTheRequestTaskRuns_requestsNothing() async throws {
        register(makeCall())
        _ = subject
        service = nil

        subject.callEnded(cid, ringingTimedOut: false)

        let invocations = await drainInvocations()
        XCTAssertTrue(invocations.isEmpty)
    }

    func test_callEnded_serviceIsReleasedWhileTheRequestIsRunning_keepsTheServiceAliveUntilItReturns() async throws {
        register(makeCall())
        let (gate, gateContinuation) = AsyncStream<Void>.makeStream()
        let requestStarted = expectation(description: "End requested.")
        adapter.onRequestEnd = {
            requestStarted.fulfill()
            for await _ in gate {}
        }
        _ = subject
        let weakService = WeakReference(service)

        subject.callEnded(cid, ringingTimedOut: false)
        await safeFulfillment(of: [requestStarted])
        service = nil

        XCTAssertNotNil(weakService.value)
        gateContinuation.finish()
        await fulfillment { weakService.value == nil }
    }

    // MARK: - perform (end action)

    func test_perform_callIsNotRegistered_failsTheActionAndStillCancelsTheRingingTimer() async throws {
        let timerFired = expectation(description: "Timer fired.")
        timerFired.isInverted = true
        service.onCallEnded = { timerFired.fulfill() }
        timerFlow.start(for: makeResponse(autoCancelTimeoutMs: 1000))
        let action = makeAction()

        subject.perform(action)

        XCTAssertEqual(action.failCount, 1)
        XCTAssertEqual(action.fulfillCount, 0)
        await safeFulfillment(of: [timerFired], timeout: 2)
    }

    func test_perform_callIsRegistered_cancelsTheRingingTimer() async throws {
        let call = makeCall()
        register(call)
        let timerFired = expectation(description: "Timer fired.")
        timerFired.isInverted = true
        service.onCallEnded = { timerFired.fulfill() }
        timerFlow.start(for: makeResponse(autoCancelTimeoutMs: 1000))

        subject.perform(makeAction())

        await safeFulfillment(of: [timerFired], timeout: 2)
    }

    func test_perform_activeCall_leavesWithTheStoredInitiatorAndTheDefaultReason() async throws {
        let call = makeCall()
        register(call)
        registry.activeCallUUID = callUUID
        let action = makeAction()

        subject.perform(action)

        await fulfillment { call.timesCalled(.leave) == 1 }
        XCTAssertEqual(call.leaveInitiators, [.callkit])
        XCTAssertEqual(leaveReasons(of: call), ["CXEndCallAction"])
        XCTAssertEqual(call.timesCalled(.reject), 0)
        XCTAssertEqual(action.fulfillCount, 1)
        XCTAssertEqual(action.failCount, 0)
        await waitUntilRemoved()
        let recorder: CallKitEventRecorder = events
        await fulfillment { recorder.names.count == 3 }
        XCTAssertEqual(Array(recorder.names.dropFirst()).sorted(), ["idle", "reject"])
    }

    func test_perform_activeCallEndedByTheRemote_leavesWithTheCauseStoredWhenTheRejectEventIsSent() async throws {
        let call = makeCall()
        register(call)
        registry.activeCallUUID = callUUID
        let registry: CallKitCallRegistry = registry
        let cid: String = cid
        let remoteReason = HandledReason.callEventReceived.rawValue
        let subscription = service.eventPipelineSubject
            .dropFirst()
            .sink { @Sendable event in
                guard case .reject = event else { return }
                _ = registry.markEnded(
                    cid: cid,
                    ringingTimedOut: false,
                    leaveReason: remoteReason
                )
            }

        subject.perform(makeAction())

        await fulfillment { call.timesCalled(.leave) == 1 }
        XCTAssertEqual(call.leaveInitiators, [.remoteEvent])
        XCTAssertEqual(leaveReasons(of: call), [remoteReason])
        subscription.cancel()
    }

    func test_perform_ringingCallWithAStoredReason_rejectsWithItWithoutAskingTheProvider() async throws {
        let call = makeCall()
        register(call)
        _ = registry.markEnded(cid: cid, ringingTimedOut: true, leaveReason: "stored")
        reasonProvider.result = "provider"

        subject.perform(makeAction())

        await fulfillment { call.timesCalled(.reject) == 1 }
        XCTAssertEqual(call.recordedInputPayload(String.self, for: .reject)?.first, "stored")
        XCTAssertTrue(reasonProvider.requests.isEmpty)
        XCTAssertEqual(call.timesCalled(.leave), 0)
        await waitUntilRemoved()
        let recorder: CallKitEventRecorder = events
        await fulfillment { recorder.names.count == 3 }
        XCTAssertEqual(recorder.names.sorted(), ["idle", "idle", "reject"])
    }

    func test_perform_ringingCallWithoutAStoredReason_rejectsWithTheProviderReason() async throws {
        let call = makeCall()
        register(call)
        reasonProvider.result = "provider"

        subject.perform(makeAction())

        await fulfillment { call.timesCalled(.reject) == 1 }
        XCTAssertEqual(call.recordedInputPayload(String.self, for: .reject)?.first, "provider")
        XCTAssertEqual(reasonProvider.requests, [.init(cid: cid, ringTimeout: false)])
        await waitUntilRemoved()
    }

    func test_perform_ringingCallThatTimedOut_asksTheProviderWithTheRingTimeoutFlag() async throws {
        let call = makeCall()
        register(call)
        _ = registry.markEnded(cid: cid, ringingTimedOut: true, leaveReason: nil)
        reasonProvider.result = "timeout"

        subject.perform(makeAction())

        await fulfillment { call.timesCalled(.reject) == 1 }
        XCTAssertEqual(reasonProvider.requests, [.init(cid: cid, ringTimeout: true)])
    }

    func test_perform_ringingCallWhileTheReasonIsSuspended_fulfilsTheActionAndSendsIdleBeforeReject() async throws {
        let call = makeCall()
        register(call)
        let gate = reasonProvider.suspend()
        let action = makeAction()
        let recorder: CallKitEventRecorder = events
        action.onFulfill = { XCTAssertEqual(recorder.names, ["idle", "idle"]) }

        subject.perform(action)

        XCTAssertEqual(action.fulfillCount, 1)
        XCTAssertEqual(events.names, ["idle", "idle"])
        XCTAssertEqual(call.timesCalled(.reject), 0)
        gate.finish()
        await fulfillment { call.timesCalled(.reject) == 1 }
        XCTAssertEqual(events.names, ["idle", "idle", "reject"])
    }

    func test_perform_serviceIsReleasedBeforeTheTaskRuns_leavesTheCallRegisteredAndDoesNotReject() async throws {
        let call = makeCall()
        register(call)
        let action = makeAction()
        _ = subject
        service = nil

        subject.perform(action)

        let bag: DisposableBag = disposableBag
        await fulfillment { bag.isEmpty }
        XCTAssertEqual(call.timesCalled(.reject), 0)
        XCTAssertNotNil(registry.registration(for: callUUID))
        XCTAssertEqual(action.fulfillCount, 1)
    }

    // MARK: - acceptedElsewhere

    func test_acceptedElsewhere_currentUserAcceptedAnotherCall_reportsAnsweredElsewhereAndRetiresTheCall() async throws {
        let call = makeCall()
        register(call)
        cache(call)
        let timerFired = expectation(description: "Timer fired.")
        timerFired.isInverted = true
        service.onCallEnded = { timerFired.fulfill() }
        timerFlow.start(for: makeResponse(autoCancelTimeoutMs: 1000))

        subject.acceptedElsewhere(makeAcceptedEvent(userId: user.id))

        let invocations = await drainInvocations()
        XCTAssertEqual(invocations.count, 1)
        guard case let .reportAnsweredElsewhere(reportedUUID)? = invocations.first else {
            return XCTFail("Expected reportAnsweredElsewhere.")
        }
        XCTAssertEqual(reportedUUID, callUUID)
        XCTAssertNil(registry.registration(for: callUUID))
        XCTAssertFalse(isCached())
        await safeFulfillment(of: [timerFired], timeout: 2)
    }

    func test_acceptedElsewhere_anotherUserAccepted_doesNothing() async throws {
        let call = makeCall()
        register(call)
        cache(call)

        subject.acceptedElsewhere(makeAcceptedEvent(userId: "someone-else"))

        let invocations = await drainInvocations()
        XCTAssertTrue(invocations.isEmpty)
        XCTAssertNotNil(registry.registration(for: callUUID))
        XCTAssertTrue(isCached())
    }

    func test_acceptedElsewhere_callIsActive_doesNothing() async throws {
        register(makeCall())
        registry.activeCallUUID = callUUID

        subject.acceptedElsewhere(makeAcceptedEvent(userId: user.id))

        let invocations = await drainInvocations()
        XCTAssertTrue(invocations.isEmpty)
        XCTAssertNotNil(registry.registration(for: callUUID))
    }

    func test_acceptedElsewhere_unknownCall_doesNothing() async throws {
        register(makeCall())

        subject.acceptedElsewhere(makeAcceptedEvent(userId: user.id, cid: "default:\(String.unique)"))

        let invocations = await drainInvocations()
        XCTAssertTrue(invocations.isEmpty)
        XCTAssertNotNil(registry.registration(for: callUUID))
    }

    // MARK: - rejectedElsewhere

    func test_rejectedElsewhere_currentUserRejected_reportsDeclinedElsewhereAndRetiresTheCall() async throws {
        let call = makeCall()
        register(call)
        cache(call)
        let timerFired = expectation(description: "Timer fired.")
        timerFired.isInverted = true
        service.onCallEnded = { timerFired.fulfill() }
        timerFlow.start(for: makeResponse(autoCancelTimeoutMs: 1000))

        subject.rejectedElsewhere(makeRejectedEvent(userId: user.id))

        let invocations = await drainInvocations()
        XCTAssertEqual(invocations.count, 1)
        guard case let .reportDeclinedElsewhere(reportedUUID)? = invocations.first else {
            return XCTFail("Expected reportDeclinedElsewhere.")
        }
        XCTAssertEqual(reportedUUID, callUUID)
        XCTAssertNil(registry.registration(for: callUUID))
        XCTAssertFalse(isCached())
        await safeFulfillment(of: [timerFired], timeout: 2)
    }

    func test_rejectedElsewhere_callCreatorRejected_reportsDeclinedElsewhere() async throws {
        let registration = register(makeCall())
        registry.setCreatedBy(User(id: "creator"), for: registration)

        subject.rejectedElsewhere(makeRejectedEvent(userId: "creator"))

        let invocations = await drainInvocations()
        XCTAssertEqual(invocations.count, 1)
        XCTAssertNil(registry.registration(for: callUUID))
    }

    func test_rejectedElsewhere_anotherUserRejected_doesNothing() async throws {
        let call = makeCall()
        let registration = register(call)
        registry.setCreatedBy(User(id: "creator"), for: registration)
        cache(call)

        subject.rejectedElsewhere(makeRejectedEvent(userId: "someone-else"))

        let invocations = await drainInvocations()
        XCTAssertTrue(invocations.isEmpty)
        XCTAssertNotNil(registry.registration(for: callUUID))
        XCTAssertTrue(isCached())
    }

    func test_rejectedElsewhere_callIsActive_doesNothing() async throws {
        register(makeCall())
        registry.activeCallUUID = callUUID

        subject.rejectedElsewhere(makeRejectedEvent(userId: user.id))

        let invocations = await drainInvocations()
        XCTAssertTrue(invocations.isEmpty)
        XCTAssertNotNil(registry.registration(for: callUUID))
    }

    // MARK: - reset

    func test_reset_twoRegisteredCalls_leavesEachOnceAndKeepsBoth() async throws {
        let firstCall = makeCall()
        register(firstCall)
        let secondCallId = String.unique
        let secondCall = makeCall(callId: secondCallId)
        _ = registry.register(cid: secondCall.cId, callUUID: UUID(), call: secondCall)

        subject.reset()

        for call in [firstCall, secondCall] {
            XCTAssertEqual(call.timesCalled(.leave), 1)
            XCTAssertEqual(leaveReasons(of: call), [Call.LeaveReason.callkitProviderReset.rawValue])
            XCTAssertEqual(call.leaveInitiators, [.callkit])
        }
        XCTAssertEqual(registry.count, 2)
    }

    // MARK: - Private helpers

    @discardableResult
    private func register(_ call: MockCall) -> CallKitCallRegistry.Registration {
        _ = registry.register(cid: call.cId, callUUID: callUUID, call: call)
        return registry.registration(for: callUUID)!
    }

    private func makeAction() -> RecordingEndAction {
        .init(call: callUUID)
    }

    private func makeCall(callId: String? = nil) -> MockCall {
        let callId = callId ?? self.callId!
        let call = MockCall(
            .dummy(
                callId: callId,
                callController: .dummy(callId: callId)
            )
        )
        call.stub(for: .reject, with: RejectCallResponse(duration: "0"))
        call.stub(for: \.state, with: .init(.dummy()))
        madeCalls.append(call)
        return call
    }

    private func makeResponse(autoCancelTimeoutMs: Int) -> GetCallResponse {
        .dummy(
            call: .dummy(
                cid: cid,
                id: callId,
                settings: .dummy(ring: .dummy(autoCancelTimeoutMs: autoCancelTimeoutMs)),
                type: .default
            )
        )
    }

    private func makeAcceptedEvent(userId: String, cid: String? = nil) -> CallAcceptedEvent {
        .dummy(
            call: .dummy(cid: cid ?? self.cid, id: callId, type: .default),
            callCid: cid ?? self.cid,
            user: .dummy(id: userId)
        )
    }

    private func makeRejectedEvent(userId: String) -> CallRejectedEvent {
        .dummy(
            call: .dummy(id: callId),
            callCid: cid,
            user: .dummy(id: userId)
        )
    }

    private func waitUntilRemoved() async {
        let registry: CallKitCallRegistry = registry
        let uuid: UUID = callUUID
        await fulfillment { registry.registration(for: uuid) == nil }
    }

    private func cache(_ call: Call) {
        _ = callCache.call(for: cid) { call }
    }

    /// Looks the call up without keeping a call the lookup had to create.
    private func isCached() -> Bool {
        var wasCreated = false
        _ = callCache.call(for: cid) {
            wasCreated = true
            return .dummy()
        }
        return !wasCreated
    }

    private func leaveReasons(of call: MockCall) -> [String?] {
        (call.stubbedFunctionInput[.leave] ?? []).compactMap {
            if case let .leave(reason) = $0 { return reason }
            return nil
        }
    }

    /// Waits for the adapter requests to arrive and returns all of them.
    private func drainInvocations() async -> [MockCallBackendSystemAdapter.Invocation] {
        let bag: DisposableBag = disposableBag
        await fulfillment { bag.isEmpty }
        adapter.finish()
        var invocations: [MockCallBackendSystemAdapter.Invocation] = []
        for await invocation in adapter.invocations { invocations.append(invocation) }
        return invocations
    }
}

/// Counts `fulfill` and `fail` because `CXAction.isComplete` doesn't update
/// for actions that aren't part of a system-delivered transaction.
private final class RecordingEndAction: CXEndCallAction, @unchecked Sendable {
    private(set) var fulfillCount = 0
    private(set) var failCount = 0
    var onFulfill: (@Sendable () -> Void)?

    override func fulfill() {
        fulfillCount += 1
        onFulfill?()
        super.fulfill()
    }

    override func fail() {
        failCount += 1
        super.fail()
    }
}

private final class WeakReference<Value: AnyObject>: @unchecked Sendable {
    private(set) weak var value: Value?

    init(_ value: Value) {
        self.value = value
    }
}

private final class RecordingEndFlowService: CallKitService, @unchecked Sendable {
    var onCallEnded: (@Sendable () -> Void)?
    var onRequestTransaction: (@Sendable (CXAction) async throws -> Void)?

    override func requestTransaction(_ action: CXAction) async throws {
        try await onRequestTransaction?(action)
    }

    override func callEnded(
        _ cId: String,
        ringingTimedOut: Bool,
        leaveReason: String? = nil
    ) {
        onCallEnded?()
    }
}

/// Records the requests and answers with `result`. Call ``suspend()`` to hold
/// the answers until the returned stream is finished.
private final class RecordingRejectionReasonProvider: RejectionReasonProviding, @unchecked Sendable {

    struct Request: Equatable {
        var cid: String
        var ringTimeout: Bool
    }

    var result: String?
    private(set) var requests: [Request] = []
    private var gate: AsyncStream<Void>?

    func suspend() -> AsyncStream<Void>.Continuation {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        gate = stream
        return continuation
    }

    func reason(for callCid: String, ringTimeout: Bool) async -> String? {
        requests.append(.init(cid: callCid, ringTimeout: ringTimeout))
        if let gate {
            for await _ in gate {}
        }
        return result
    }
}
