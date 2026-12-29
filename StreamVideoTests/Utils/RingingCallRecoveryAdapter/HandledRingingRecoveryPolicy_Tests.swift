//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
import Foundation
@testable import StreamVideo
import XCTest

@MainActor
final class HandledRingingRecoveryPolicy_Tests: XCTestCase, @unchecked Sendable {

    private enum AnsweringStage: CaseIterable { case accepting, accepted, joining }

    private typealias Reason = StreamRejectionReasonProvider.HandledCallReason

    private var mockStreamVideo: MockStreamVideo!
    private var coordinator: MockDefaultAPIEndpoints!
    private var callController: MockCallController!
    private var call: Call!
    private var releases: [AsyncStream<Void>.Continuation] = []

    private let creatorId = "creator"
    private var userId: String { mockStreamVideo.user.id }

    override func setUp() async throws {
        try await super.setUp()
        // Created here so `Call` resolves this instance, not a later test's.
        mockStreamVideo = .init()
        coordinator = .init()
    }

    override func tearDown() async throws {
        releases.forEach { $0.finish() }
        releases = []
        mockStreamVideo?.state.ringingCall = nil
        call = nil
        callController = nil
        coordinator = nil
        mockStreamVideo = nil
        try await super.tearDown()
    }

    // MARK: - Not answered

    func test_incomingRing_handledElsewhere_leavesCall() async {
        let outcomes: [(String, CallSessionResponse, Date?, Reason)] = [
            ("ended", .dummy(), Date(), .callHasEnded),
            ("accepted", .dummy(acceptedBy: [userId: Date()]), nil, .userRespondedElsewhere),
            ("rejected", .dummy(rejectedBy: [userId: Date()]), nil, .userRespondedElsewhere),
            ("missed", .dummy(missedBy: [userId: Date()]), nil, .userRespondedElsewhere),
            ("cancelled", .dummy(rejectedBy: [creatorId: Date()]), nil, .creatorRejected)
        ]

        for (name, session, endedAt, reason) in outcomes {
            makeRingingCall()

            call.state.endedAt = endedAt
            call.state.session = session

            await fulfilmentInMainActor("\(name) keeps ringing") {
                self.mockStreamVideo.state.ringingCall == nil
            }
            XCTAssertEqual(leaveReasons, [reason.rawValue], name)
            XCTAssertEqual(callController.leaveInitiators, [.remoteEvent], name)
            XCTAssertEqual(call.state.callingState, .left, name)
        }
    }

    func test_ringEndsWithoutSession_requestsEvaluation() async {
        makeRingingCall()
        let policy = HandledRingingRecoveryPolicy(mockStreamVideo)
        var actions = 0
        let cancellable = policy.actionPublisher.sink { _ in actions += 1 }
        defer { cancellable.cancel() }
        await fulfilmentInMainActor { actions == 1 }

        call.state.endedAt = Date()

        XCTAssertEqual(actions, 2)
    }

    func test_incomingRing_otherInviteeDeclines_keepsRinging() async throws {
        makeRingingCall()

        call.state.session = .dummy(rejectedBy: ["other": Date()])
        try await runPolicy()

        XCTAssertEqual(leaveReasons, [])
        XCTAssertTrue(mockStreamVideo.state.ringingCall === call)
    }

    func test_outgoingRing_callCreatedByOther_theyDecline_keepsRinging() async throws {
        makeRingingCall(direction: .outgoing)

        call.state.session = .dummy(rejectedBy: [creatorId: Date()])
        try await runPolicy()

        XCTAssertEqual(leaveReasons, [])
        XCTAssertTrue(mockStreamVideo.state.ringingCall === call)
    }

    func test_callReplacedAsRinging_queuedAction_doesNotLeaveIt() async throws {
        makeRingingCall()
        let policy = HandledRingingRecoveryPolicy(mockStreamVideo)
        let action = try await policy.actionPublisher.nextValue(timeout: 1)
        let replacedController = callController!
        call.state.session = .dummy(rejectedBy: [creatorId: Date()])
        mockStreamVideo.state.ringingCall = nil

        try await action()

        XCTAssertTrue(replacedController.stubbedFunctionInput[.leave]?.isEmpty == true)
    }

    // MARK: - Answering

    func test_answering_callerCancels_leavesCall() async throws {
        for stage in AnsweringStage.allCases {
            makeRingingCall()
            try await enter(stage)

            call.state.session = .dummy(
                acceptedBy: [userId: Date()],
                rejectedBy: [creatorId: Date()]
            )

            await fulfilmentInMainActor("\(stage) is not left") {
                !self.leaveReasons.isEmpty
            }
            XCTAssertEqual(leaveReasons, [Reason.creatorRejected.rawValue], "\(stage)")
        }
    }

    func test_answering_otherOutcomes_doesNotLeave() async throws {
        let outcomes: [(String, CallSessionResponse, Date?)] = [
            ("own accept", .dummy(acceptedBy: [userId: Date()]), nil),
            ("call ended", .dummy(), Date()),
            (
                "cancelled after another accept",
                .dummy(
                    acceptedBy: [userId: Date(), "other": Date()],
                    rejectedBy: [creatorId: Date()]
                ),
                nil
            )
        ]

        for stage in AnsweringStage.allCases {
            for (name, session, endedAt) in outcomes {
                makeRingingCall()
                try await enter(stage)

                call.state.endedAt = endedAt
                call.state.session = session
                try await runPolicy()

                XCTAssertEqual(leaveReasons, [], "\(stage): \(name)")
            }
        }
    }

    func test_outgoingRing_joining_ownRejection_doesNotLeave() async throws {
        makeRingingCall(createdBy: userId)
        try await enter(.joining)
        call.state.createdBy = .dummy(id: userId)

        call.state.session = .dummy(rejectedBy: [userId: Date()])
        try await runPolicy()

        XCTAssertEqual(leaveReasons, [])
    }

    // MARK: - Other stages

    func test_rejecting_ownRejectionArrivesFirst_rejectSucceeds() async throws {
        makeRingingCall()
        let release = suspend { coordinator.rejectCallHandler = $0 }
        coordinator.stub(for: .rejectCall, with: RejectCallResponse(duration: "1"))
        let call = self.call!
        let reject = Task { try await call.reject() }
        await fulfilmentInMainActor { call.stageID == .rejecting }

        call.state.session = .dummy(rejectedBy: [userId: Date()])
        try await runPolicy()
        XCTAssertEqual(leaveReasons, [])

        release.yield()
        let response = try await reject.value
        XCTAssertEqual(response.duration, "1")
    }

    func test_failedAnswerOrReject_cancelledByCaller_leavesCall() async {
        let attempts: [(MockDefaultAPIEndpoints.MockFunctionKey, @Sendable (Call) async throws -> Void)] = [
            (.acceptCall, { _ = try await $0.accept() }),
            (.rejectCall, { _ = try await $0.reject() })
        ]

        for (name, attempt) in attempts {
            makeRingingCall()
            coordinator.stub(for: name, with: ClientError("\(name) failed"))
            let call = self.call!
            Task { try? await attempt(call) }
            await fulfilmentInMainActor("\(name) keeps its stage") {
                self.coordinator.stubbedFunctionInput[name]?.isEmpty == false
                    && call.stageID == .idle
            }

            call.state.session = .dummy(rejectedBy: [creatorId: Date()])

            await fulfilmentInMainActor("\(name) is not left") {
                !self.leaveReasons.isEmpty
            }
            XCTAssertEqual(leaveReasons, [Reason.creatorRejected.rawValue], "\(name)")
        }
    }

    // MARK: - Private Helpers

    private var leaveReasons: [String] {
        (callController.stubbedFunctionInput[.leave] ?? []).compactMap {
            guard case let .leave(reason) = $0 else { return nil }
            return reason
        }
    }

    private func makeRingingCall(
        createdBy: String? = nil,
        direction: CallLifecycleState.Direction = .incoming
    ) {
        mockStreamVideo.state.ringingCall = nil
        callController = MockCallController()
        call = Call(
            callType: .default,
            callId: .unique,
            coordinatorClient: coordinator,
            callController: callController
        )
        call.state.createdBy = .dummy(id: createdBy ?? creatorId)
        call.state.members = [creatorId, userId, "other"].map { Member(userId: $0) }
        call.startRinging(direction)
        mockStreamVideo.state.ringingCall = call
    }

    /// Evaluates the current state once, so a test can assert that nothing
    /// happened without waiting for time to pass.
    private func runPolicy() async throws {
        let policy = HandledRingingRecoveryPolicy(mockStreamVideo)
        let action = try await policy.actionPublisher.nextValue(timeout: 1)
        try await action()
    }

    /// Keeps a request in flight until the returned continuation yields.
    private func suspend(
        _ install: (@escaping @Sendable () async throws -> Void) -> Void
    ) -> AsyncStream<Void>.Continuation {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        releases.append(continuation)
        install { for await _ in stream { break } }
        return continuation
    }

    private func enter(_ stage: AnsweringStage) async throws {
        let call = self.call!
        coordinator.stub(for: .acceptCall, with: AcceptCallResponse(duration: "1"))
        switch stage {
        case .accepting:
            _ = suspend { coordinator.acceptCallHandler = $0 }
            Task { try? await call.accept() }
            await fulfilmentInMainActor { call.stageID == .accepting }
        case .accepted:
            coordinator.acceptCallHandler = nil
            // `accept()` can miss an instant answer; only the stage matters.
            Task { try? await call.accept() }
            await fulfilmentInMainActor { call.stageID == .accepted }
        case .joining:
            callController.stub(for: .join, with: JoinCallResponse.dummy())
            let interceptor = SuspendedJoinInterceptor()
            releases.append(interceptor.release)
            Task { try? await call.join(joinInterceptor: interceptor) }
            // The join response replaced the state before the interceptor.
            await fulfilmentInMainActor { interceptor.isSuspended }
            call.state.createdBy = .dummy(id: creatorId)
        }
    }
}

private final class SuspendedJoinInterceptor: CallJoinIntercepting, @unchecked Sendable {
    let release: AsyncStream<Void>.Continuation
    private let stream: AsyncStream<Void>
    @Atomic var isSuspended = false

    init() {
        (stream, release) = AsyncStream<Void>.makeStream()
    }

    func callReadyToJoin(_ call: Call) async throws {
        isSuspended = true
        for await _ in stream { break }
    }
}
