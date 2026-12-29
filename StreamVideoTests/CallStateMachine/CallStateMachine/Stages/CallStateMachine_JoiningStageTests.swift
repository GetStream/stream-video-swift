//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
import Dispatch
@testable import StreamVideo
@preconcurrency import XCTest

@MainActor
final class StreamCallStateMachineStageJoiningStage_Tests: StreamVideoTestCase, @unchecked Sendable {

    private struct TestError: Error {}

    private lazy var callController: MockCallController! = .init()
    private lazy var call: MockCall! = .init(.dummy(callController: callController))
    private lazy var input: Call.StateMachine.Stage.Context.Input! = .join(
        .init(
            create: true,
            ring: true,
            notify: true,
            source: .inApp,
            deliverySubject: .init(nil)
        )
    )
    private lazy var allOtherStages: [Call.StateMachine.Stage]! = Call.StateMachine.Stage.ID
        .allCases
        .filter { $0 != subject.id }
        .map { Call.StateMachine.Stage(id: $0, context: .init(call: call)) }
    private lazy var validOtherStages: Set<Call.StateMachine.Stage.ID>! = [
        .idle, .accepted, .joining
    ]
    private lazy var subject: Call.StateMachine.Stage! = .joining(call, input: input)
    private var transitionedToStage: Call.StateMachine.Stage?

    // MARK: - Lifecycle

    override func tearDown() async throws {
        call = nil
        callController = nil
        input = nil
        allOtherStages = nil
        validOtherStages = nil
        subject = nil
        try await super.tearDown()
    }

    // MARK: - Test Initialization

    func test_initialization() {
        XCTAssertEqual(subject.id, .joining)
        XCTAssertTrue(subject.context.call === call)
    }

    // MARK: - Test Transition

    @MainActor
    func test_transition() async {
        for nextStage in allOtherStages {
            if validOtherStages.contains(nextStage.id) {
                subject.transition = { self.transitionedToStage = $0 }
                XCTAssertNotNil(subject.transition(from: nextStage))
                await fulfilmentInMainActor(timeout: defaultTimeout) { self.transitionedToStage != nil }
                XCTAssertEqual(transitionedToStage?.id, .joining)
            } else {
                XCTAssertNil(subject.transition(from: nextStage), "No error was thrown for \(nextStage.id)")
            }
        }
    }

    // MARK: - execute

    func test_execute_callIsNil_transitionsToError() async {
        subject.transition = { self.transitionedToStage = $0 }
        subject.context.call = nil

        _ = subject.transition(from: .idle(.init()))

        await fulfilmentInMainActor(timeout: defaultTimeout) { self.transitionedToStage != nil }

        XCTAssertEqual(transitionedToStage?.id, .error)
    }

    func test_execute_inputIsNil_transitionsToError() async {
        subject.transition = { self.transitionedToStage = $0 }
        subject.context.call = call
        subject.context.input = .none

        _ = subject.transition(from: .idle(.init()))

        await fulfilmentInMainActor(timeout: defaultTimeout) { self.transitionedToStage != nil }

        XCTAssertEqual(transitionedToStage?.id, .error)
    }

    func test_execute_withoutRetries_joinCallWasCalledOnCallControllerWithExpectedInput() async throws {
        let context = Call.StateMachine.Stage.Context(
            call: call,
            input: .join(
                .init(
                    create: true,
                    callSettings: .init(audioOn: false),
                    options: .init(memberIds: [.unique]),
                    ring: true,
                    notify: false,
                    source: .inApp,
                    deliverySubject: .init(nil),
                    retryPolicy: .init(maxRetries: 0, delay: { _ in 0 })
                )
            )
        )

        try await assertJoining(context, expectedTransition: .error) {
            XCTAssertEqual(self.callController.timesCalled(.join), 1)
            try self.validateCallControllerJoinCall(context: context)
        }
    }

    func test_execute_enableHLSPlayback_wasPassedToCallController() async throws {
        let context = Call.StateMachine.Stage.Context(
            call: call,
            input: .join(
                .init(
                    create: true,
                    callSettings: nil,
                    options: nil,
                    ring: false,
                    notify: false,
                    source: .inApp,
                    deliverySubject: .init(nil),
                    enableHLSPlayback: true,
                    retryPolicy: .init(maxRetries: 0, delay: { _ in 0 })
                )
            )
        )

        try await assertJoining(context, expectedTransition: .error) {
            XCTAssertEqual(self.callController.recordedEnableHLSPlayback, [true])
        }
    }

    func test_execute_byDefault_doesNotEnableHLSPlayback() async throws {
        let context = Call.StateMachine.Stage.Context(
            call: call,
            input: .join(
                .init(
                    create: true,
                    callSettings: nil,
                    options: nil,
                    ring: false,
                    notify: false,
                    source: .inApp,
                    deliverySubject: .init(nil),
                    retryPolicy: .init(maxRetries: 0, delay: { _ in 0 })
                )
            )
        )

        try await assertJoining(context, expectedTransition: .error) {
            XCTAssertEqual(self.callController.recordedEnableHLSPlayback, [false])
        }
    }

    func test_execute_withoutRetries_joinPolicyWasPassedToCallController() async throws {
        let context = Call.StateMachine.Stage.Context(
            call: call,
            input: .join(
                .init(
                    create: true,
                    callSettings: .init(audioOn: false),
                    options: .init(memberIds: [.unique]),
                    ring: true,
                    notify: false,
                    source: .inApp,
                    deliverySubject: .init(nil),
                    policy: .peerConnectionReadinessAware,
                    retryPolicy: .init(maxRetries: 0, delay: { _ in 0 })
                )
            )
        )

        try await assertJoining(
            context,
            expectedTransition: .error
        ) {
            XCTAssertEqual(self.callController.timesCalled(.join), 1)
            try self.validateCallControllerJoinCall(context: context)
        }
    }

    func test_execute_withoutRetries_callStateCallSettingsPreservedFromBeforeJoin() async throws {
        let expectedCallSettings = CallSettings(audioOn: false)
        self.callController = .init(initialCallSettings: expectedCallSettings)
        self.call?.state.callSettings = expectedCallSettings

        let context = Call.StateMachine.Stage.Context(
            call: call,
            input: .join(
                .init(
                    create: true,
                    callSettings: expectedCallSettings,
                    options: .init(memberIds: [.unique]),
                    ring: true,
                    notify: false,
                    source: .inApp,
                    deliverySubject: .init(nil)
                )
            )
        )

        try await assertJoining(
            context,
            joinResponse: JoinCallResponse.dummy(),
            expectedTransition: .joined
        ) { @MainActor in
            let call = try XCTUnwrap(self.call)
            XCTAssertEqual(self.callController.timesCalled(.join), 1)
            XCTAssertEqual(call.state.callSettings, expectedCallSettings)
        }
    }

    @MainActor
    func test_execute_withoutRetries_callStateUpdatedWithInput() async throws {
        let context = Call.StateMachine.Stage.Context(
            call: call,
            input: .join(
                .init(
                    create: true,
                    callSettings: .init(audioOn: false),
                    options: .init(memberIds: [.unique]),
                    ring: true,
                    notify: false,
                    source: .inApp,
                    deliverySubject: .init(nil)
                )
            )
        )

        try await assertJoining(
            context,
            joinResponse: JoinCallResponse.dummy(
                ownCapabilities: [.changeMaxDuration],
                statsOptions: .init(enableRtcStats: false, reportingIntervalMs: 5000)
            ),
            expectedTransition: .joined
        ) { @MainActor in
            XCTAssertEqual(self.callController.timesCalled(.join), 1)
            XCTAssertEqual(self.call.state.ownCapabilities, [.changeMaxDuration])
            XCTAssertEqual(self.call.state.statsCollectionInterval, 5)
        }
    }

    func test_execute_withoutRetries_hlsGrant_setsPlaybackTypeToHLS() async throws {
        let context = Call.StateMachine.Stage.Context(call: call, input: input)

        try await assertJoining(
            context,
            joinResponse: JoinCallResponse.dummyHLSGrant(),
            expectedTransition: .joined
        ) { @MainActor in
            let url = try XCTUnwrap(URL(string: "https://example.com/live.m3u8"))
            XCTAssertEqual(self.call.state.playbackType, .hls(url))
        }
    }

    func test_execute_withoutRetries_webRTCJoin_keepsPlaybackTypeWebRTC() async throws {
        let context = Call.StateMachine.Stage.Context(call: call, input: input)

        try await assertJoining(
            context,
            joinResponse: JoinCallResponse.dummy(),
            expectedTransition: .joined
        ) { @MainActor in
            XCTAssertEqual(self.call.state.playbackType, .webRTC)
        }
    }

    func test_execute_withoutRetries_updatesCallSettingsManagers() async throws {
        let expectedCallSettings = CallSettings(audioOn: false)
        self.callController = .init(initialCallSettings: expectedCallSettings)
        let context = Call.StateMachine.Stage.Context(
            call: call,
            input: .join(
                .init(
                    create: true,
                    callSettings: expectedCallSettings,
                    options: .init(memberIds: [.unique]),
                    ring: true,
                    notify: false,
                    source: .inApp,
                    deliverySubject: .init(nil)
                )
            )
        )

        try await assertJoining(
            context,
            joinResponse: JoinCallResponse.dummy(ownCapabilities: [.changeMaxDuration]),
            expectedTransition: .joined
        ) { @MainActor in
            XCTAssertEqual(self.callController.timesCalled(.join), 1)
            XCTAssertEqual(self.call.microphone.status, .disabled)
        }
    }

    func test_execute_withoutRetries_updatesStreamVideoActiveCall() async throws {
        let context = Call.StateMachine.Stage.Context(
            call: call,
            input: .join(
                .init(
                    create: true,
                    callSettings: .init(audioOn: false),
                    options: .init(memberIds: [.unique]),
                    ring: true,
                    notify: false,
                    source: .inApp,
                    deliverySubject: .init(nil)
                )
            )
        )

        try await assertJoining(
            context,
            joinResponse: JoinCallResponse.dummy(ownCapabilities: [.changeMaxDuration]),
            expectedTransition: .joined
        ) { @MainActor in
            XCTAssertEqual(self.callController.timesCalled(.join), 1)
            XCTAssertEqual(self.streamVideo.state.activeCall?.cId, self.call.cId)
        }
    }

    func test_execute_withoutRetries_deliverySubjectsReceivesTheJoinCallResponse() async throws {
        let deliverySubject = CurrentValueSubject<JoinCallResponse?, Error>(nil)
        let joinCallResponse = JoinCallResponse.dummy(ownCapabilities: [.changeMaxDuration])
        let deliveryExpectation = expectation(description: "DeliverySubject delivered value.")
        let cancellable = deliverySubject
            .receive(on: DispatchQueue.main)
            .compactMap { $0 }
            .sink { _ in XCTFail() } receiveValue: {
                XCTAssertEqual($0, joinCallResponse)
                deliveryExpectation.fulfill()
            }

        let context = Call.StateMachine.Stage.Context(
            call: call,
            input: .join(
                .init(
                    create: true,
                    callSettings: .init(audioOn: false),
                    options: .init(memberIds: [.unique]),
                    ring: true,
                    notify: false,
                    source: .inApp,
                    deliverySubject: deliverySubject
                )
            )
        )

        try await assertJoining(
            context,
            joinResponse: joinCallResponse,
            expectedTransition: .joined
        ) { @MainActor in
            XCTAssertEqual(self.callController.timesCalled(.join), 1)
            XCTAssertEqual(self.streamVideo.state.activeCall?.cId, self.call.cId)
        }

        await fulfillment(of: [deliveryExpectation], timeout: defaultTimeout)
        cancellable.cancel()
    }

    func test_execute_joinSucceeds_callingStateGoesFromJoiningToJoined() async throws {
        var callingStates: [CallLifecycleState] = []
        let cancellable = call.state.$callingState.sink { callingStates.append($0) }
        defer { cancellable.cancel() }

        try await assertJoining(
            makeJoinContext(maxRetries: 0),
            joinResponse: JoinCallResponse.dummy(),
            expectedTransition: .joined
        )

        XCTAssertEqual(callingStates, [.idle, .joining, .joined])
    }

    func test_execute_joinFails_callingStateReturnsToTheValueFromBeforeTheStage() async throws {
        call.state.callingState = .left

        try await assertJoining(
            makeJoinContext(maxRetries: 0),
            expectedTransition: .error
        )

        XCTAssertEqual(call.state.callingState, .left)
    }

    func test_willTransitionAway_beforeTheJoinStarts_callingStateIsNotChanged() async {
        call.state.callingState = .left
        let unexpectedState = expectation(description: "Calling state should not change.")
        unexpectedState.isInverted = true
        let cancellable = call.state.$callingState
            .dropFirst()
            .sink { _ in unexpectedState.fulfill() }
        defer { cancellable.cancel() }
        subject.context = makeJoinContext(maxRetries: 0)

        // The join task cannot reach the main actor before this returns.
        _ = subject.transition(from: .idle(.init()))
        subject.willTransitionAway()

        await fulfillment(of: [unexpectedState], timeout: 0.2)
    }

    func test_willTransitionAway_whileTheJoinWaitsForTheMainActor_doesNotReportJoined() async {
        let unexpectedState = expectation(description: "Call should not be joined.")
        unexpectedState.isInverted = true
        let cancellable = call.state.$callingState
            .filter { $0 == .joined }
            .sink { _ in unexpectedState.fulfill() }
        defer { cancellable.cancel() }
        let stage: Call.StateMachine.Stage = subject
        let joinInterceptor = CallJoinInterceptor_Spy { _ in
            DispatchQueue.main.async {
                // Holds the main actor until the join waits for it. Nothing
                // signals that moment.
                Thread.sleep(forTimeInterval: 0.2)
                stage.willTransitionAway()
            }
        }
        callController.stub(for: .join, with: JoinCallResponse.dummy())
        subject.context = .init(
            call: call,
            input: .join(
                .init(
                    create: true,
                    ring: false,
                    notify: false,
                    source: .inApp,
                    deliverySubject: .init(nil),
                    joinInterceptor: joinInterceptor
                )
            )
        )

        _ = subject.transition(from: .idle(.init()))

        await fulfillment(of: [unexpectedState], timeout: 0.5)
        XCTAssertEqual(joinInterceptor.invocationCount, 1)
        XCTAssertNil(streamVideo.state.activeCall)
    }

    func test_execute_withoutRetries_beginsObservingWebRTCStateOnCallController() async throws {
        let context = Call.StateMachine.Stage.Context(
            call: call,
            input: .join(
                .init(
                    create: true,
                    callSettings: .init(audioOn: false),
                    options: .init(memberIds: [.unique]),
                    ring: true,
                    notify: false,
                    source: .inApp,
                    deliverySubject: .init(nil)
                )
            )
        )

        try await assertJoining(
            context,
            joinResponse: JoinCallResponse.dummy(ownCapabilities: [.changeMaxDuration]),
            expectedTransition: .joined
        ) { @MainActor in
            XCTAssertEqual(self.callController.timesCalled(.join), 1)
            XCTAssertEqual(self.callController.timesCalled(.observeWebRTCStateUpdated), 1)
        }
    }

    func test_execute_withoutRetries_joinInterceptorReturns_transitionsToJoined() async throws {
        let joinInterceptor = CallJoinInterceptor_Spy()
        let context = Call.StateMachine.Stage.Context(
            call: call,
            input: .join(
                .init(
                    create: true,
                    callSettings: .init(audioOn: false),
                    options: .init(memberIds: [.unique]),
                    ring: true,
                    notify: false,
                    source: .inApp,
                    deliverySubject: .init(nil),
                    joinInterceptor: joinInterceptor
                )
            )
        )

        try await assertJoining(
            context,
            joinResponse: JoinCallResponse.dummy(),
            expectedTransition: .joined
        ) { @MainActor in
            XCTAssertEqual(joinInterceptor.invocationCount, 1)
            XCTAssertEqual(joinInterceptor.recordedCallCIds, [self.call.cId])
        }
    }

    func test_execute_withoutRetries_joinSourceIsCallKit_completionIsInvokedOnceJoined() async throws {
        let completionInvoked = expectation(
            description: "CallKit joinSource completion was invoked."
        )
        let joinSource = JoinSource.callKit(.init { completionInvoked.fulfill() })
        call.state.joinSource = joinSource
        let context = Call.StateMachine.Stage.Context(
            call: call,
            input: .join(
                .init(
                    create: true,
                    callSettings: .init(audioOn: false),
                    options: .init(memberIds: [.unique]),
                    ring: true,
                    notify: false,
                    source: joinSource,
                    deliverySubject: .init(nil)
                )
            )
        )

        try await assertJoining(
            context,
            joinResponse: JoinCallResponse.dummy(),
            expectedTransition: .joined
        ) { @MainActor in
            await self.fulfillment(of: [completionInvoked], timeout: defaultTimeout)
            XCTAssertEqual(self.streamVideo.state.activeCall?.cId, self.call.cId)
        }
    }

    func test_execute_withoutRetries_joinSourceIsCallKitAndJoinFails_completionIsNotInvoked() async throws {
        let completionInvoked = expectation(
            description: "CallKit joinSource completion should not be invoked."
        )
        completionInvoked.isInverted = true
        let joinSource = JoinSource.callKit(.init { completionInvoked.fulfill() })
        call.state.joinSource = joinSource
        let context = Call.StateMachine.Stage.Context(
            call: call,
            input: .join(
                .init(
                    create: true,
                    callSettings: .init(audioOn: false),
                    options: .init(memberIds: [.unique]),
                    ring: true,
                    notify: false,
                    source: joinSource,
                    deliverySubject: .init(nil),
                    retryPolicy: .init(maxRetries: 0, delay: { _ in 0 })
                )
            )
        )

        try await assertJoining(
            context,
            expectedTransition: .error
        ) { @MainActor in
            await self.fulfillment(of: [completionInvoked], timeout: 1)
        }
    }

    func test_execute_withoutRetries_joinSourceIsCallKitAndInterceptorThrows_completionIsNotInvoked() async throws {
        let completionInvoked = expectation(
            description: "CallKit joinSource completion should not be invoked."
        )
        completionInvoked.isInverted = true
        let joinSource = JoinSource.callKit(.init { completionInvoked.fulfill() })
        call.state.joinSource = joinSource
        let joinInterceptor = CallJoinInterceptor_Spy { _ in
            throw TestError()
        }
        let context = Call.StateMachine.Stage.Context(
            call: call,
            input: .join(
                .init(
                    create: true,
                    callSettings: .init(audioOn: false),
                    options: .init(memberIds: [.unique]),
                    ring: true,
                    notify: false,
                    source: joinSource,
                    deliverySubject: .init(nil),
                    joinInterceptor: joinInterceptor
                )
            )
        )

        try await assertJoining(
            context,
            joinResponse: JoinCallResponse.dummy(),
            expectedTransition: .error
        ) { @MainActor in
            await self.fulfillment(of: [completionInvoked], timeout: 1)
            XCTAssertNil(self.streamVideo.state.activeCall)
        }
    }

    func test_execute_withoutRetries_joinInterceptorThrows_tracesFailureAndTransitionsToError() async throws {
        let deliverySubject = CurrentValueSubject<JoinCallResponse?, Error>(nil)
        let deliveryExpectation = expectation(description: "DeliverySubject delivered failure.")
        var deliveredError: Error?
        let cancellable = deliverySubject
            .receive(on: DispatchQueue.main)
            .sink { completion in
                switch completion {
                case .finished:
                    break
                case let .failure(error):
                    deliveredError = error
                    deliveryExpectation.fulfill()
                }
            } receiveValue: { _ in }
        let joinInterceptor = CallJoinInterceptor_Spy { _ in
            throw TestError()
        }
        let context = Call.StateMachine.Stage.Context(
            call: call,
            input: .join(
                .init(
                    create: true,
                    callSettings: .init(audioOn: false),
                    options: .init(memberIds: [.unique]),
                    ring: true,
                    notify: false,
                    source: .inApp,
                    deliverySubject: deliverySubject,
                    joinInterceptor: joinInterceptor
                )
            )
        )

        try await assertJoining(
            context,
            joinResponse: JoinCallResponse.dummy(),
            expectedTransition: .error
        ) { @MainActor in
            await self.fulfillment(of: [deliveryExpectation], timeout: defaultTimeout)

            let error = try XCTUnwrap(deliveredError as? CallJoinInterceptionError)
            XCTAssertTrue(error.underlyingError is TestError)
            XCTAssertEqual(joinInterceptor.invocationCount, 1)
            XCTAssertNil(self.streamVideo.state.activeCall)
            XCTAssertEqual(self.callController.timesCalled(.observeWebRTCStateUpdated), 0)
            XCTAssertEqual(self.callController.timesCalled(.trace), 1)

            let trace = try XCTUnwrap(
                self.callController.recordedInputPayload(
                    WebRTCTrace.self,
                    for: .trace
                )?.first
            )
            XCTAssertNil(trace.id)
            XCTAssertEqual(trace.tag, "call.join.interception.failed")
            XCTAssertEqual(
                trace.data,
                .init(["error": String(describing: TestError())])
            )
        }

        cancellable.cancel()
    }

    func test_execute_withoutRetries_joinInterceptorExceedsConfiguredTimeout_transitionsToJoined() async throws {
        let originalTimeout = CallConfiguration.timeout
        CallConfiguration.timeout.joinInterception = 0.01
        defer { CallConfiguration.timeout = originalTimeout }

        let joinInterceptor = CallJoinInterceptor_Spy { _ in
            try await Task.sleep(nanoseconds: 2_000_000_000)
        }
        let context = Call.StateMachine.Stage.Context(
            call: call,
            input: .join(
                .init(
                    create: true,
                    callSettings: .init(audioOn: false),
                    options: .init(memberIds: [.unique]),
                    ring: true,
                    notify: false,
                    source: .inApp,
                    deliverySubject: .init(nil),
                    joinInterceptor: joinInterceptor
                )
            )
        )
        let start = Date()

        try await assertJoining(
            context,
            joinResponse: JoinCallResponse.dummy(),
            expectedTransition: .joined
        ) { @MainActor in
            XCTAssertLessThan(Date().timeIntervalSince(start), 2)
            XCTAssertEqual(joinInterceptor.invocationCount, 1)
            XCTAssertEqual(self.streamVideo.state.activeCall?.cId, self.call.cId)
        }
    }

    func test_execute_withoutRetries_joinInterceptorWaitingOnContinuation_transitionsToJoinedAfterTimeout(
    ) async throws {
        let originalTimeout = CallConfiguration.timeout
        CallConfiguration.timeout.joinInterception = 0.1
        defer { CallConfiguration.timeout = originalTimeout }

        // This interceptor suspends on a continuation and does not react to
        // cancellation on its own. It models the exact class of interceptor
        // that used to keep the join flow blocked even after the timeout fired.
        let interceptorStarted = expectation(description: "Join interceptor started.")
        let joinInterceptor = NonCancellableJoinInterceptor_Spy {
            interceptorStarted.fulfill()
        }
        let context = Call.StateMachine.Stage.Context(
            call: call,
            input: .join(
                .init(
                    create: true,
                    callSettings: .init(audioOn: false),
                    options: .init(memberIds: [.unique]),
                    ring: true,
                    notify: false,
                    source: .inApp,
                    deliverySubject: .init(nil),
                    joinInterceptor: joinInterceptor
                )
            )
        )

        callController.stub(for: .join, with: JoinCallResponse.dummy())
        subject.transition = { self.transitionedToStage = $0 }
        subject.context = context

        _ = subject.transition(from: .idle(.init()))

        // First confirm the interceptor actually entered its suspended state.
        await fulfillment(of: [interceptorStarted], timeout: defaultTimeout)

        // The join should now complete because the timeout path stops waiting
        // for the blocked interceptor task, rather than waiting for it to
        // finish cooperatively.
        await fulfilmentInMainActor(timeout: defaultTimeout) {
            self.transitionedToStage?.id == .joined
        }
        XCTAssertEqual(self.streamVideo.state.activeCall?.cId, self.call.cId)

        // Resume the interceptor only to clean up the background task that is
        // still suspended on the continuation; this should not be required for
        // the join transition itself anymore.
        joinInterceptor.resume()
        XCTAssertEqual(joinInterceptor.invocationCount, 1)
    }

    func test_willTransitionAway_whenJoinInterceptorIsSuspended_cancelsPendingJoinTask(
    ) async throws {
        let deliverySubject = CurrentValueSubject<JoinCallResponse?, Error>(nil)
        let interceptorStarted = expectation(description: "Join interceptor started.")
        let unexpectedTransition = expectation(
            description: "Join should not transition after cancellation."
        )
        unexpectedTransition.isInverted = true
        let unexpectedDelivery = expectation(
            description: "Join should not deliver after cancellation."
        )
        unexpectedDelivery.isInverted = true
        let cancellable = deliverySubject
            .receive(on: DispatchQueue.main)
            .compactMap { $0 }
            .sink { _ in
                unexpectedDelivery.fulfill()
            } receiveValue: { _ in
                unexpectedDelivery.fulfill()
            }
        let joinInterceptor = NonCancellableJoinInterceptor_Spy {
            interceptorStarted.fulfill()
        }
        let context = Call.StateMachine.Stage.Context(
            call: call,
            input: .join(
                .init(
                    create: true,
                    callSettings: .init(audioOn: false),
                    options: .init(memberIds: [.unique]),
                    ring: true,
                    notify: false,
                    source: .inApp,
                    deliverySubject: deliverySubject,
                    joinInterceptor: joinInterceptor
                )
            )
        )

        callController.stub(for: .join, with: JoinCallResponse.dummy())
        subject.transition = { _ in
            unexpectedTransition.fulfill()
        }
        subject.context = context

        _ = subject.transition(from: .idle(.init()))

        await fulfillment(of: [interceptorStarted], timeout: defaultTimeout)

        subject.willTransitionAway()
        joinInterceptor.resume()

        await fulfillment(
            of: [unexpectedTransition, unexpectedDelivery],
            timeout: 0.2
        )

        XCTAssertEqual(joinInterceptor.invocationCount, 1)
        XCTAssertNil(streamVideo.state.activeCall)
        XCTAssertEqual(callController.timesCalled(.observeWebRTCStateUpdated), 0)

        cancellable.cancel()
    }

    func test_willTransitionAway_afterTheJoinReturned_doesNotApplyTheResponse() async throws {
        let reachedSessionID = expectation(description: "Join reached the session id.")
        let unexpectedTransition = expectation(
            description: "Join should not transition after cancellation."
        )
        unexpectedTransition.isInverted = true
        callController.sessionIDHandler = {
            reachedSessionID.fulfill()
            // Returns as soon as the leave cancels the join task.
            try? await Task.sleep(nanoseconds: 5_000_000_000)
        }
        callController.stub(for: .join, with: JoinCallResponse.dummyHLSGrant())
        subject.transition = { _ in unexpectedTransition.fulfill() }
        subject.context = Call.StateMachine.Stage.Context(call: call, input: input)

        _ = subject.transition(from: .idle(.init()))
        await fulfillment(of: [reachedSessionID], timeout: defaultTimeout)
        subject.willTransitionAway()
        await fulfillment(of: [unexpectedTransition], timeout: 0.2)

        XCTAssertEqual(call.state.playbackType, .webRTC)
        XCTAssertNil(streamVideo.state.activeCall)
    }

    func test_execute_whenCancelledDuringRetryDelay_doesNotReenterJoining() async throws {
        let unexpectedReentry = expectation(
            description: "Join should not retry after cancellation."
        )
        unexpectedReentry.isInverted = true
        let context = Call.StateMachine.Stage.Context(
            call: call,
            input: .join(
                .init(
                    create: true,
                    callSettings: .init(audioOn: false),
                    options: .init(memberIds: [.unique]),
                    ring: true,
                    notify: false,
                    source: .inApp,
                    deliverySubject: .init(nil),
                    retryPolicy: .init(maxRetries: 3, delay: { _ in 5 })
                )
            )
        )

        callController.stub(for: .join, with: ClientError())
        subject.transition = {
            if $0.id == .joining {
                unexpectedReentry.fulfill()
            }
        }
        subject.context = context

        _ = subject.transition(from: .idle(.init()))

        await fulfilmentInMainActor {
            self.callController.timesCalled(.join) == 1
        }

        subject.willTransitionAway()

        await fulfillment(of: [unexpectedReentry], timeout: 0.5)
        XCTAssertEqual(callController.timesCalled(.join), 1)
    }

    func test_execute_withRetries_whenJoinFailsAndThereAreAvailableRetries_transitionsToJoining() async throws {
        let context = Call.StateMachine.Stage.Context(
            call: call,
            input: .join(
                .init(
                    create: true,
                    callSettings: .init(audioOn: false),
                    options: .init(memberIds: [.unique]),
                    ring: true,
                    notify: false,
                    source: .inApp,
                    deliverySubject: .init(nil),
                    retryPolicy: .init(maxRetries: 2, delay: { _ in 0 })
                )
            )
        )

        try await assertJoining(
            context,
            expectedTransition: .error
        ) {
            await self.fulfilmentInMainActor { self.callController.timesCalled(.join) == 2 }
        }
    }

    func test_execute_withRetries_whenJoinFailsAndThereAreAvailableRetries_afterRetriesFailItDeliversErrorToDeliverySubject(
    ) async throws {
        let deliverySubject = CurrentValueSubject<JoinCallResponse?, Error>(nil)
        let deliveryExpectation = expectation(description: "DeliverySubject delivered value.")
        let cancellable = deliverySubject
            .receive(on: DispatchQueue.main)
            .compactMap { $0 }
            .sink {
                switch $0 {
                case .finished:
                    XCTFail()
                case let .failure(error):
                    XCTAssertTrue(error is ClientError)
                    deliveryExpectation.fulfill()
                }
            } receiveValue: { _ in XCTFail() }

        let context = Call.StateMachine.Stage.Context(
            call: call,
            input: .join(
                .init(
                    create: true,
                    callSettings: .init(audioOn: false),
                    options: .init(memberIds: [.unique]),
                    ring: true,
                    notify: false,
                    source: .inApp,
                    deliverySubject: deliverySubject,
                    retryPolicy: .init(maxRetries: 2, delay: { _ in 0 })
                )
            )
        )

        try await assertJoining(
            context,
            joinResponse: ClientError(),
            expectedTransition: .error
        ) {}

        await fulfillment(of: [deliveryExpectation], timeout: defaultTimeout)
        cancellable.cancel()
    }

    func test_execute_withRetries_joinFailsWithUnrecoverableError_doesNotRetry() async throws {
        let context = makeJoinContext(maxRetries: 3)

        try await assertJoining(
            context,
            joinResponse: APIError(
                code: 109,
                message: "the join must request e2ee",
                statusCode: 400,
                unrecoverable: true
            ),
            expectedTransition: .error
        )

        XCTAssertEqual(callController.timesCalled(.join), 1)
    }

    func test_execute_withRetries_joinFailsAfterAllRetries_removesCallFromCacheWithoutLeaving() async throws {
        let callCache = InjectedValues[\.callCache]
        _ = callCache.call(for: call.cId) { call }
        defer { callCache.remove(for: call.cId) }

        try await assertJoining(
            makeJoinContext(maxRetries: 2),
            expectedTransition: .error
        )

        let cachedCall = callCache.call(for: call.cId) { MockCall(.dummy()) }
        XCTAssertFalse(cachedCall === call)
        XCTAssertEqual(call.timesCalled(.leave), 0)
    }

    // MARK: - Active call replacement

    func test_differentActiveCall_join_leavesPreviousCallBeforeJoinCall() async throws {
        let previous = makeActiveCall()
        callController.joinCallHandler = {
            XCTAssertEqual(previous.controller.timesCalled(.leave), 1)
        }

        try await assertJoining(
            makeJoinContext(maxRetries: 0),
            joinResponse: JoinCallResponse.dummy(),
            expectedTransition: .joined
        ) { @MainActor in
            XCTAssertEqual(self.callController.timesCalled(.join), 1)
            XCTAssertEqual(
                previous.controller.recordedInputPayload(String.self, for: .leave),
                [Call.LeaveReason.activeCallReplaced.rawValue]
            )
            XCTAssertEqual(previous.controller.leaveInitiators, [.unknown])
            XCTAssertEqual(self.streamVideo.state.activeCall?.cId, self.call.cId)
        }
    }

    func test_differentActiveCall_joinFails_leavesPreviousCall() async throws {
        let previous = makeActiveCall()

        try await assertJoining(
            makeJoinContext(maxRetries: 0),
            joinResponse: APIError(
                code: 109,
                message: "the join must request e2ee",
                statusCode: 400,
                unrecoverable: true
            ),
            expectedTransition: .error
        ) { @MainActor in
            XCTAssertEqual(
                previous.controller.recordedInputPayload(String.self, for: .leave),
                [Call.LeaveReason.activeCallReplaced.rawValue]
            )
        }

        await fulfilmentInMainActor { self.streamVideo.state.activeCall == nil }
    }

    func test_differentActiveCall_joinRetries_leavesPreviousCallOnce() async throws {
        let previous = makeActiveCall()

        try await assertJoining(
            makeJoinContext(maxRetries: 2),
            expectedTransition: .error
        ) {
            await self.fulfilmentInMainActor { self.callController.timesCalled(.join) == 2 }
        }

        await fulfilmentInMainActor { self.streamVideo.state.activeCall == nil }
        XCTAssertEqual(previous.controller.timesCalled(.leave), 1)
        XCTAssertEqual(callController.timesCalled(.leave), 0)
    }

    func test_sameCID_joinRetries_doesNotLeaveActiveCall() async throws {
        let previousController = MockCallController()
        let previousCall = MockCall(
            .dummy(
                callType: call.callType,
                callId: call.callId,
                callController: previousController
            )
        )
        streamVideo.state.activeCall = previousCall

        try await assertJoining(
            makeJoinContext(maxRetries: 2),
            expectedTransition: .error
        ) {
            await self.fulfilmentInMainActor { self.callController.timesCalled(.join) == 2 }
        }

        XCTAssertEqual(previousController.timesCalled(.leave), 0)
        XCTAssertTrue(streamVideo.state.activeCall === previousCall)
    }

    // MARK: - Private helpers

    private func makeActiveCall() -> (call: MockCall, controller: MockCallController) {
        let controller = MockCallController()
        let activeCall = MockCall(.dummy(callController: controller))
        streamVideo.state.activeCall = activeCall
        return (activeCall, controller)
    }

    private func makeJoinContext(maxRetries: Int) -> Call.StateMachine.Stage.Context {
        .init(
            call: call,
            input: .join(
                .init(
                    create: true,
                    ring: false,
                    notify: false,
                    source: .inApp,
                    deliverySubject: .init(nil),
                    retryPolicy: .init(maxRetries: maxRetries, delay: { _ in 0 })
                )
            )
        )
    }

    private func assertJoining(
        _ context: Call.StateMachine.Stage.Context,
        transitionFrom: Call.StateMachine.Stage.ID = .idle,
        joinResponse: Any = ClientError(),
        expectedTransition: Call.StateMachine.Stage.ID,
        validationHandler: @escaping () async throws -> Void = {},
        file: StaticString = #file,
        function: StaticString = #function,
        line: UInt = #line
    ) async throws {
        callController.stub(for: .join, with: joinResponse)
        subject.transition = {
            self.transitionedToStage = $0
            if
                $0.id == .joining,
                case let .join(joinInput) = $0.context.input,
                joinInput.currentNumberOfRetries < joinInput.retryPolicy.maxRetries {
                $0.transition = self.subject.transition
                _ = $0.transition(from: self.subject)
            }
        }
        subject.context = context

        _ = subject.transition(from: .init(id: transitionFrom, context: .init()))

        await fulfilmentInMainActor(
            file: file,
            line: line
        ) { self.transitionedToStage?.id == expectedTransition }

        try await validationHandler()
    }

    private func validateCallControllerJoinCall(
        iteration: Int = 0,
        context: Call.StateMachine.Stage.Context
    ) throws {
        let joinInputType = (
            Bool,
            CallSettings?,
            CreateCallOptions?,
            Bool,
            Bool,
            JoinSource,
            WebRTCJoinPolicy,
            Int
        ).self
        let recordedInput = try XCTUnwrap(
            callController.recordedInputPayload(
                joinInputType,
                for: .join
            )?[iteration]
        )
        XCTAssertEqual(context.input.join?.create, recordedInput.0)
        XCTAssertEqual(context.input.join?.callSettings, recordedInput.1)
        XCTAssertEqual(context.input.join?.options, recordedInput.2)
        XCTAssertEqual(context.input.join?.ring, recordedInput.3)
        XCTAssertEqual(context.input.join?.notify, recordedInput.4)
        XCTAssertEqual(context.input.join?.source, recordedInput.5)
        XCTAssertEqual(context.input.join?.currentNumberOfRetries, recordedInput.7)

        switch (context.input.join?.policy, recordedInput.6) {
        case (.default, .default):
            break
        case (.peerConnectionReadinessAware, .peerConnectionReadinessAware):
            break
        default:
            XCTFail()
        }
    }
}

extension Call.StateMachine.Stage.Context.Input {
    var join: Call.StateMachine.Stage.Context.JoinInput? {
        switch self {
        case let .join(input):
            return input
        default:
            return nil
        }
    }
}

private final class CallJoinInterceptor_Spy: CallJoinIntercepting, @unchecked Sendable {
    private let handler: @Sendable (Call) async throws -> Void
    @Atomic private(set) var recordedCallCIds: [String] = []

    init(handler: @escaping @Sendable (Call) async throws -> Void = { _ in }) {
        self.handler = handler
    }

    func callReadyToJoin(_ call: Call) async throws {
        recordedCallCIds.append(call.cId)
        try await handler(call)
    }

    var invocationCount: Int {
        recordedCallCIds.count
    }
}

private final class NonCancellableJoinInterceptor_Spy: CallJoinIntercepting, @unchecked Sendable {
    private let onEntered: @Sendable () -> Void
    @Atomic private(set) var recordedCallCIds: [String] = []
    @Atomic private var continuation: CheckedContinuation<Void, Never>?

    init(onEntered: @escaping @Sendable () -> Void = {}) {
        self.onEntered = onEntered
    }

    func callReadyToJoin(_ call: Call) async throws {
        recordedCallCIds.append(call.cId)
        onEntered()
        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func resume() {
        continuation?.resume()
        continuation = nil
    }

    var invocationCount: Int {
        recordedCallCIds.count
    }
}
