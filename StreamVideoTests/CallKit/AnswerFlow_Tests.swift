//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import CallKit
import Combine
import Foundation
import StreamCore
@testable import StreamVideo
@preconcurrency import XCTest

@MainActor
final class AnswerFlow_Tests: XCTestCase, @unchecked Sendable {

    private lazy var user: User! = .init(id: "test")
    private lazy var callId: String! = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10))
    private lazy var cid: String! = "default:\(callId!)"
    private lazy var callUUID: UUID! = .init()
    private lazy var registry: CallKitCallRegistry! = .init()
    private lazy var disposableBag: DisposableBag! = .init()
    private lazy var adapter: MockCallBackendSystemAdapter! = .init()
    private lazy var mockedStreamVideo: MockStreamVideo! = MockStreamVideo(
        stubbedProperty: [
            MockStreamVideo.propertyKey(for: \.state): MockStreamVideo.State(user: user)
        ],
        user: user
    )
    private lazy var service: RecordingAnswerFlowService! = .init()
    private lazy var timerFlow: RingingTimerFlow! = .init(service: service)
    private lazy var events: CallKitEventRecorder! = .init(service.eventPipelineSubject)
    private lazy var subject: AnswerFlow! = .init(
        service: service,
        registry: registry,
        adapter: adapter,
        eventPipelineSubject: service.eventPipelineSubject,
        disposableBag: disposableBag,
        timerFlow: timerFlow
    )

    private var previousStreamVideo: StreamVideo?
    private var previousCallCache: CallCache?
    private var callEndedRecorder: CallEndedNotificationRecorder!
    private var madeCalls: [MockCall] = []

    override func setUp() async throws {
        try await super.setUp()
        previousStreamVideo = StreamVideoProviderKey.currentValue
        previousCallCache = InjectedValues[\.callCache]
        InjectedValues[\.callCache] = CallCache()
        callEndedRecorder = CallEndedNotificationRecorder()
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
        user = nil
        InjectedValues[\.callCache] = previousCallCache ?? CallCache()
        previousCallCache = nil
        StreamVideoProviderKey.currentValue = previousStreamVideo
        previousStreamVideo = nil
        try await super.tearDown()
    }

    // MARK: - perform: guards

    func test_perform_callIsNotRegistered_failsTheActionAndKeepsTheRingingTimer() async throws {
        let timerFired = expectation(description: "Timer fired.")
        service.onCallEnded = { timerFired.fulfill() }
        timerFlow.start(for: makeResponse(autoCancelTimeoutMs: 1000))
        let action = makeAction()

        subject.perform(action)

        XCTAssertEqual(action.failCount, 1)
        XCTAssertEqual(action.fulfillCount, 0)
        XCTAssertNil(registry.activeCallUUID)
        await safeFulfillment(of: [timerFired], timeout: 3)
    }

    func test_perform_callIsAlreadyActive_failsTheActionAndDoesNotJoinAgain() async throws {
        let call = makeCall()
        register(call)
        registry.activeCallUUID = callUUID
        let action = makeAction()

        subject.perform(action)

        XCTAssertEqual(action.failCount, 1)
        await pause(for: 0.5)
        XCTAssertEqual(call.timesCalled(.join), 0)
        XCTAssertEqual(events.names, ["idle"])
        XCTAssertFalse(registry.isAnswered(try XCTUnwrap(registry.registration(for: callUUID))))
    }

    func test_perform_registeredCall_marksItActiveAndAnsweredAndAcceptsIt() async throws {
        let call = makeCall()
        let registration = register(call)
        let joinGate = suspendJoin(of: call)
        defer { joinGate.finish() }

        subject.perform(makeAction())

        XCTAssertEqual(registry.activeCallUUID, callUUID)
        XCTAssertTrue(registry.isAnswered(registration))
        await fulfillment { call.timesCalled(.join) == 1 }
        XCTAssertEqual(events.names, ["idle", "accept", "joining"])
    }

    func test_perform_registeredCall_cancelsTheRingingTimer() async throws {
        register(makeCall())
        let timerFired = expectation(description: "Timer fired.")
        timerFired.isInverted = true
        service.onCallEnded = { timerFired.fulfill() }
        timerFlow.start(for: makeResponse(autoCancelTimeoutMs: 1000))

        subject.perform(makeAction())

        await safeFulfillment(of: [timerFired], timeout: 2)
    }

    func test_perform_serviceIsReleasedBeforeTheTaskRuns_neverCompletesTheAction() async throws {
        let call = makeCall()
        register(call)
        let action = makeAction()
        _ = subject

        subject.perform(action)
        service = nil

        await pause(for: 0.5)
        XCTAssertEqual(call.timesCalled(.join), 0)
        XCTAssertEqual(events.names, ["idle"])
        XCTAssertEqual(action.fulfillCount, 0)
        XCTAssertEqual(action.failCount, 0)
    }

    // MARK: - perform: join

    func test_perform_joinIsRunning_actionStaysPendingUntilTheJoinHookCompletesIt() async throws {
        let call = makeCall()
        register(call)
        let joinGate = suspendJoin(of: call)
        let action = makeAction()

        subject.perform(action)
        await fulfillment { call.timesCalled(.join) == 1 }

        XCTAssertEqual(action.fulfillCount, 0)
        XCTAssertEqual(action.failCount, 0)
        try completeJoinHook(of: call)
        XCTAssertEqual(action.fulfillCount, 1)
        XCTAssertEqual(action.failCount, 0)

        joinGate.finish()
        await waitForEvents(["idle", "accept", "joining", "joined"])
        XCTAssertEqual(events.names, ["idle", "accept", "joining", "joined"])
    }

    func test_perform_joinHookIsInvokedTwice_actionIsFulfilledOnce() async throws {
        let call = makeCall()
        register(call)
        let joinGate = suspendJoin(of: call)
        defer { joinGate.finish() }
        let action = makeAction()

        subject.perform(action)
        await fulfillment { call.timesCalled(.join) == 1 }
        try completeJoinHook(of: call)
        try completeJoinHook(of: call)

        XCTAssertEqual(action.fulfillCount, 1)
    }

    func test_perform_join_usesTheServiceCallSettingsAndInterceptor() async throws {
        let call = makeCall()
        register(call)
        let settings = CallSettings(audioOn: false, videoOn: true)
        service.callSettings = settings
        let interceptor = StubJoinInterceptor()
        service.callJoinInterceptor = interceptor

        subject.perform(makeAction())

        await fulfillment { call.timesCalled(.join) == 1 }
        guard case let .join(_, _, _, _, joinSettings, policy)? = call.stubbedFunctionInput[.join]?.first else {
            return XCTFail("Expected a join input.")
        }
        XCTAssertEqual(joinSettings, settings)
        XCTAssertEqual(String(describing: policy), String(describing: WebRTCJoinPolicy.peerConnectionReadinessAware))
        XCTAssertIdentical(try XCTUnwrap(call.recordedJoinInterceptors.first ?? nil) as AnyObject, interceptor)
    }

    // MARK: - perform: failures

    func test_perform_acceptFails_failsTheActionLeavesRemovesTheCallAndResetsToIdle() async throws {
        let call = makeCall()
        call.onAccept = { throw ClientError("accept failed") }
        register(call)
        let action = makeAction()

        subject.perform(action)

        await waitForEvents(["idle", "accept", "idle"])
        XCTAssertEqual(action.failCount, 1)
        XCTAssertEqual(action.fulfillCount, 0)
        XCTAssertEqual(call.timesCalled(.join), 0)
        XCTAssertEqual(leaveReasons(of: call), [Call.LeaveReason.callkitAnswerFailed.rawValue])
        XCTAssertNil(registry.registration(for: callUUID))
        XCTAssertEqual(events.names, ["idle", "accept", "idle"])
        await assertNoFailureReport()
    }

    func test_perform_acceptTimesOut_failsTheActionAndStillLeaves() async throws {
        let call = makeCall()
        call.onAccept = { throw TimeOutError() }
        register(call)
        let action = makeAction()

        subject.perform(action)

        await waitForEvents(["idle", "accept", "idle"])
        XCTAssertEqual(action.failCount, 1)
        XCTAssertEqual(leaveReasons(of: call), [Call.LeaveReason.callkitAnswerFailed.rawValue])
    }

    func test_perform_callIsRemovedWhileAccepting_failsTheActionAndDoesNotJoin() async throws {
        let call = makeCall()
        let (gate, gateContinuation) = AsyncStream<Void>.makeStream()
        call.onAccept = { for await _ in gate {} }
        register(call)
        let action = makeAction()

        subject.perform(action)
        await waitForEvents(["idle", "accept"])
        registry.remove(callUUID)
        gateContinuation.finish()

        await waitForTasks()
        XCTAssertEqual(action.failCount, 1)
        XCTAssertEqual(call.timesCalled(.join), 0)
        XCTAssertEqual(call.timesCalled(.leave), 0)
        XCTAssertEqual(events.names, ["idle", "accept"])
    }

    func test_perform_joinFailsBeforeTheHook_failsTheActionOnceLeavesAndResetsToIdle() async throws {
        let call = makeCall()
        call.stubbedJoinError = ClientError("join failed")
        register(call)
        let action = makeAction()

        subject.perform(action)

        await waitForEvents(["idle", "accept", "joining", "idle"])
        XCTAssertEqual(action.failCount, 1)
        XCTAssertEqual(action.fulfillCount, 0)
        XCTAssertEqual(leaveReasons(of: call), [Call.LeaveReason.callkitAnswerFailed.rawValue])
        XCTAssertNil(registry.registration(for: callUUID))
        XCTAssertEqual(events.names, ["idle", "accept", "joining", "idle"])
        await assertNoFailureReport()
    }

    func test_perform_joinFailsAfterTheHookFulfilledTheAction_reportsTheCallFailedInsteadOfFailingTheAction() async throws {
        let call = makeCall()
        let joinGate = suspendJoin(of: call)
        call.stubbedJoinError = ClientError("join failed")
        register(call)
        let action = makeAction()

        subject.perform(action)
        await fulfillment { call.timesCalled(.join) == 1 }
        try completeJoinHook(of: call)
        joinGate.finish()

        await waitForEvents(["idle", "accept", "joining", "idle"])
        XCTAssertEqual(action.fulfillCount, 1)
        XCTAssertEqual(action.failCount, 0)
        adapter.finish()
        var invocations: [MockCallBackendSystemAdapter.Invocation] = []
        for await invocation in adapter.invocations { invocations.append(invocation) }
        XCTAssertEqual(invocations.count, 1)
        guard case let .reportFailed(reportedUUID)? = invocations.first else {
            return XCTFail("Expected reportFailed.")
        }
        XCTAssertEqual(reportedUUID, callUUID)
        XCTAssertEqual(leaveReasons(of: call), [Call.LeaveReason.callkitAnswerFailed.rawValue])
    }

    func test_perform_joinIsVetoedByTheInterceptor_doesNotLeaveAgain() async throws {
        let call = makeCall()
        call.stubbedJoinError = CallJoinInterceptionError("vetoed")
        register(call)
        let action = makeAction()

        subject.perform(action)

        await waitForEvents(["idle", "accept", "joining", "idle"])
        XCTAssertEqual(action.failCount, 1)
        XCTAssertEqual(call.timesCalled(.leave), 0)
        XCTAssertNil(registry.registration(for: callUUID))
    }

    func test_perform_joinTimesOut_doesNotLeaveAgain() async throws {
        let call = makeCall()
        call.stubbedJoinError = TimeOutError()
        register(call)
        let action = makeAction()

        subject.perform(action)

        await waitForEvents(["idle", "accept", "joining", "idle"])
        XCTAssertEqual(action.failCount, 1)
        XCTAssertEqual(call.timesCalled(.leave), 0)
        XCTAssertNil(registry.registration(for: callUUID))
    }

    // MARK: - timedOut

    func test_timedOut_pendingAnswerAction_leavesWithTheJoinTimeoutReasonRemovesTheCallAndResetsToIdle() async throws {
        let call = makeCall()
        register(call)
        let action = makeAction()

        subject.timedOut(performing: action)

        XCTAssertEqual(leaveReasons(of: call), [Call.LeaveReason.callkitJoinTimeout.rawValue])
        XCTAssertEqual(call.leaveInitiators, [.callkit])
        XCTAssertNil(registry.registration(for: callUUID))
        XCTAssertEqual(events.names, ["idle", "idle"])
    }

    func test_timedOut_answerActionOfAnUnknownCall_doesNothing() async throws {
        let call = makeCall()
        register(call)

        subject.timedOut(performing: CXAnswerCallAction(call: UUID()))

        XCTAssertEqual(call.timesCalled(.leave), 0)
        XCTAssertNotNil(registry.registration(for: callUUID))
        XCTAssertEqual(events.names, ["idle"])
    }

    func test_timedOut_otherActionOfARegisteredCall_doesNothing() async throws {
        let call = makeCall()
        register(call)

        subject.timedOut(performing: CXEndCallAction(call: callUUID))

        XCTAssertEqual(call.timesCalled(.leave), 0)
        XCTAssertNotNil(registry.registration(for: callUUID))
        XCTAssertEqual(events.names, ["idle"])
    }

    // MARK: - Private helpers

    @discardableResult
    private func register(_ call: MockCall) -> CallKitCallRegistry.Registration {
        _ = registry.register(cid: call.cId, callUUID: callUUID, call: call)
        return registry.registration(for: callUUID)!
    }

    private func makeAction() -> RecordingAnswerAction {
        .init(call: callUUID)
    }

    /// Holds the join of `call` until the returned continuation finishes. The
    /// gate buffers, so finishing it early doesn't lose the resume.
    private func suspendJoin(of call: MockCall) -> AsyncStream<Void>.Continuation {
        let (gate, continuation) = AsyncStream<Void>.makeStream()
        call.onJoinResumed = { _ in for await _ in gate {} }
        return continuation
    }

    private func makeCall() -> MockCall {
        let call = MockCall(
            .dummy(
                callId: callId,
                callController: .dummy(callId: callId)
            )
        )
        call.stub(for: .accept, with: AcceptCallResponse(duration: "0"))
        call.stub(
            for: .join,
            with: JoinCallResponse.dummy(call: .dummy(cid: cid, id: callId, type: .default))
        )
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

    /// Invokes the hook the joining stage invokes once the call has joined.
    private func completeJoinHook(of call: MockCall) throws {
        guard case let .callKit(completion) = try XCTUnwrap(call.state.joinSource) else {
            return XCTFail("Expected the joinSource to be set to .callKit.")
        }
        completion.complete()
    }

    private func leaveReasons(of call: MockCall) -> [String?] {
        (call.stubbedFunctionInput[.leave] ?? []).compactMap {
            if case let .leave(reason) = $0 { return reason }
            return nil
        }
    }

    private func assertNoFailureReport(
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        adapter.finish()
        var count = 0
        for await _ in adapter.invocations { count += 1 }
        XCTAssertEqual(count, 0, file: file, line: line)
    }

    private func waitForEvents(_ expected: [String]) async {
        let recorder: CallKitEventRecorder = events
        await fulfillment { recorder.names == expected }
    }

    private func waitForTasks() async {
        let bag: DisposableBag = disposableBag
        await fulfillment { bag.isEmpty }
    }

    private func pause(for interval: TimeInterval) async {
        let elapsed = expectation(description: "Waited \(interval)s.")
        elapsed.isInverted = true
        await safeFulfillment(of: [elapsed], timeout: interval)
    }
}

/// Counts `fulfill` and `fail` because `CXAction.isComplete` doesn't update
/// for actions that aren't part of a system-delivered transaction.
private final class RecordingAnswerAction: CXAnswerCallAction, @unchecked Sendable {
    private(set) var fulfillCount = 0
    private(set) var failCount = 0

    override func fulfill() {
        fulfillCount += 1
        super.fulfill()
    }

    override func fail() {
        failCount += 1
        super.fail()
    }
}

private final class RecordingAnswerFlowService: CallKitService, @unchecked Sendable {
    var onCallEnded: (@Sendable () -> Void)?

    override func callEnded(
        _ cId: String,
        ringingTimedOut: Bool,
        leaveReason: String? = nil
    ) {
        onCallEnded?()
    }
}

private final class StubJoinInterceptor: CallJoinIntercepting, @unchecked Sendable {
    func callReadyToJoin(_ call: Call) async throws { /* No-op */ }
}
