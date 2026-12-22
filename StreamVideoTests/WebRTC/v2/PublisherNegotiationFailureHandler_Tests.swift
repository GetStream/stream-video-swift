//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
@testable import StreamVideo
import XCTest

final class PublisherNegotiationFailureHandler_Tests: XCTestCase, @unchecked Sendable {

    private typealias Stage = WebRTCCoordinator.StateMachine.Stage

    /// A stage that accepts any previous stage, so a test can enter any stage
    /// without running its logic.
    private final class StubStage: Stage, @unchecked Sendable {
        override func transition(from previousStage: Stage) -> Self? { self }
    }

    private var stateMachine: WebRTCCoordinator.StateMachine! = .init(.init(coordinator: nil))
    private var negotiations: PassthroughSubject<Bool, Never>! = .init()
    private let entered = Atomic<[(id: Stage.ID, strategy: WebRTCCoordinator.StateMachine.ReconnectionStrategy)]>(
        wrappedValue: []
    )
    private var stageCancellable: AnyCancellable?
    private var subject: PublisherNegotiationFailureHandler!

    override func setUp() {
        super.setUp()
        stageCancellable = stateMachine.publisher.sink { [entered] stage in
            entered.mutate { $0.append((stage.id, stage.context.reconnectionStrategy)) }
        }
        subject = .init(
            stateMachine: stateMachine,
            publisherNegotiationPublisher: negotiations.eraseToAnyPublisher()
        )
    }

    override func tearDown() {
        stageCancellable = nil
        subject = nil
        negotiations = nil
        stateMachine = nil
        super.tearDown()
    }

    // MARK: - Limit

    func test_maxConsecutiveFailures_defaultsToThreeAndClampsBelowOne() {
        XCTAssertEqual(subject.maxConsecutiveFailures, 3)

        subject.setMaxConsecutiveFailures(5)
        XCTAssertEqual(subject.maxConsecutiveFailures, 5)

        subject.setMaxConsecutiveFailures(0)
        XCTAssertEqual(subject.maxConsecutiveFailures, 1)
        subject.setMaxConsecutiveFailures(-2)
        XCTAssertEqual(subject.maxConsecutiveFailures, 1)
    }

    func test_reset_keepsLimitAndClearsStreakAndPendingRejection() async {
        subject.setMaxConsecutiveFailures(2)
        reject(in: .joined)
        enter(.joining)
        reject()

        subject.reset()

        XCTAssertEqual(subject.maxConsecutiveFailures, 2)
        await assertNoStageChange(whenEntering: .joined)
        XCTAssertEqual(entered.wrappedValue.last?.id, .joined)
        reject()
        XCTAssertEqual(entered.wrappedValue.last?.id, .disconnected)
    }

    // MARK: - Live rejections

    func test_rejection_belowLimit_requestsRejoin() {
        reject(in: .joined)

        XCTAssertEqual(entered.wrappedValue.last?.id, .disconnected)
        XCTAssertEqual(entered.wrappedValue.last?.strategy, .rejoin)
    }

    func test_rejections_atLimit_leave() {
        subject.setMaxConsecutiveFailures(2)

        reject(in: .joined)
        XCTAssertFalse(entered.wrappedValue.map(\.id).contains(.leaving))
        reject(in: .joined)

        XCTAssertTrue(entered.wrappedValue.map(\.id).contains(.leaving))
    }

    func test_acceptance_resetsStreak() {
        for id in [Stage.ID.joined, .joining, .peerConnectionPreparing] {
            subject.reset()
            subject.setMaxConsecutiveFailures(2)
            reject(in: .joined)

            accept(in: id)
            reject(in: .joined)

            XCTAssertFalse(entered.wrappedValue.map(\.id).contains(.leaving), "\(id)")
        }
    }

    func test_outcomes_outsideNegotiationStages_areIgnored() {
        subject.setMaxConsecutiveFailures(2)
        reject(in: .joined)

        for id in [Stage.ID.disconnected, .rejoining, .migrating] {
            accept(in: id)
            let count = entered.wrappedValue.count
            reject(in: id)
            XCTAssertEqual(entered.wrappedValue.count, count + 1, "\(id)")
        }

        // The streak survived the stale acceptances and rejections.
        reject(in: .joined)
        XCTAssertTrue(entered.wrappedValue.map(\.id).contains(.leaving))
    }

    // MARK: - Join-time rejections

    func test_rejectionWhileJoining_appliesOnceJoined() async {
        for (limit, expected) in [(2, Stage.ID.disconnected), (1, .leaving)] {
            for id in [Stage.ID.joining, .peerConnectionPreparing] {
                subject.reset()
                subject.setMaxConsecutiveFailures(limit)
                enter(id)
                let count = entered.wrappedValue.count

                reject()
                XCTAssertEqual(entered.wrappedValue.count, count, "\(id)")
                enter(.joined)

                await fulfillment {
                    self.entered.wrappedValue.dropFirst(count + 1).contains { $0.id == expected }
                }
                if expected == .disconnected {
                    XCTAssertEqual(self.entered.wrappedValue.last { $0.id == expected }?.strategy, .rejoin)
                }
            }
        }
    }

    func test_pendingRejection_isClearedByAcceptanceOrOtherStage() async {
        for id in [Stage.ID.error, .disconnected, .cleanUp, .joining] {
            subject.reset()
            subject.setMaxConsecutiveFailures(1)
            enter(.joining)
            reject()
            if id == .joining { accept() } else { enter(id) }

            await assertNoStageChange(whenEntering: .joined, "\(id)")

            XCTAssertFalse(entered.wrappedValue.map(\.id).contains(.leaving), "\(id)")
        }
    }

    // MARK: - Helpers

    private func enter(_ id: Stage.ID) {
        stateMachine.transition(StubStage(id: id, context: stateMachine.currentStage.context))
    }

    private func reject(in id: Stage.ID? = nil) {
        id.map(enter)
        negotiations.send(false)
    }

    private func accept(in id: Stage.ID? = nil) {
        id.map(enter)
        negotiations.send(true)
    }

    /// Enters `id`, then fails if a stale pending rejection moves the state
    /// machine to another stage. The wait is bounded, because the rejection
    /// is applied in a task that cannot be awaited.
    private func assertNoStageChange(
        whenEntering id: Stage.ID,
        _ message: String = ""
    ) async {
        let moved = expectation(description: "Stage changed. \(message)")
        moved.isInverted = true
        moved.assertForOverFulfill = false
        let cancellable = stateMachine.publisher
            .dropFirst()
            .filter { $0.id != id }
            .sink { _ in moved.fulfill() }
        enter(id)
        await safeFulfillment(of: [moved], timeout: 0.3)
        cancellable.cancel()
    }
}
