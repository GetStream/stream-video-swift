//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
import Foundation
import StreamCore

/// Rejoins when the SFU rejects a publisher negotiation and leaves the call
/// after too many consecutive rejections.
///
/// Only the stages that own the session (`joining`, `peerConnectionPreparing`,
/// `joined`) count. Any other stage means the peer connection is being
/// replaced, so the outcome is stale. An acceptance resets the streak.
///
/// A rejection before `joined` waits for that stage. Leaving earlier would not
/// fail the pending join (IOS-2343).
///
/// The lock order is always state machine, then `queue`.
final class PublisherNegotiationFailureHandler: @unchecked Sendable {

    private let queue = UnfairQueue()
    private let disposableBag = DisposableBag()
    private let stateMachine: WebRTCCoordinator.StateMachine
    private var consecutiveFailures = 0
    private var limit = 3
    private var hasPendingRejection = false

    /// - Parameters:
    ///   - stateMachine: The state machine to transition.
    ///   - publisherNegotiationPublisher: Emits `true` when the SFU accepts a
    ///     negotiation and `false` when it rejects one.
    init(
        stateMachine: WebRTCCoordinator.StateMachine,
        publisherNegotiationPublisher: AnyPublisher<Bool, Never>
    ) {
        self.stateMachine = stateMachine
        // No queue hop, so the outcomes keep their order.
        publisherNegotiationPublisher
            .sink { [weak self] in self?.didNegotiatePublisher(accepted: $0) }
            .store(in: disposableBag)
        stateMachine
            .publisher
            .sink { [weak self] in self?.didUpdateStage($0) }
            .store(in: disposableBag)
    }

    /// The number of consecutive rejections that ends the call. Always `>= 1`.
    var maxConsecutiveFailures: Int { queue.sync { limit } }

    /// Values below `1` are clamped to `1`, to prevent a rejoin loop.
    func setMaxConsecutiveFailures(_ count: Int) {
        queue.sync { limit = max(1, count) }
    }

    /// Clears the streak and the pending rejection. Restores the limit `3`.
    func reset() {
        queue.sync {
            consecutiveFailures = 0
            hasPendingRejection = false
            limit = 3
        }
    }

    private func didNegotiatePublisher(accepted: Bool) {
        stateMachine.withLock { stage, transition in
            guard [.joining, .peerConnectionPreparing, .joined]
                .contains(stage.id) else { return }
            if accepted {
                queue.sync {
                    consecutiveFailures = 0
                    hasPendingRejection = false
                }
            } else if stage.id == .joined {
                applyRejection(from: stage, transition: transition)
            } else {
                queue.sync { hasPendingRejection = true }
            }
        }
    }

    /// The state machine publishes while it holds its lock, so `joined`
    /// applies the rejection in a task instead of re-entering the lock.
    private func didUpdateStage(_ stage: WebRTCCoordinator.StateMachine.Stage) {
        switch stage.id {
        case .joined:
            let hasPending = queue.sync { hasPendingRejection }
            guard hasPending else { return }
            Task(disposableBag: disposableBag) { [weak self] in
                self?.applyPendingRejectionIfNeeded()
            }
        case .joining, .peerConnectionPreparing:
            break
        default:
            queue.sync { hasPendingRejection = false }
        }
    }

    private func applyPendingRejectionIfNeeded() {
        stateMachine.withLock { stage, transition in
            let hasPending = queue.sync { hasPendingRejection }
            guard stage.id == .joined, hasPending else { return }
            applyRejection(from: stage, transition: transition)
        }
    }

    /// Counts a rejection. Leaves the call at the limit, else requests a rejoin.
    private func applyRejection(
        from stage: WebRTCCoordinator.StateMachine.Stage,
        transition: (WebRTCCoordinator.StateMachine.Stage) -> Void
    ) {
        let isLimitReached = queue.sync {
            hasPendingRejection = false
            consecutiveFailures += 1
            return consecutiveFailures >= limit
        }
        if isLimitReached {
            log.warning("The SFU rejected too many negotiations. Leaving.")
            transition(
                .leaving(
                    stage.context,
                    reason: Call.LeaveReason
                        .repeatedNegotiationFailures.rawValue,
                    initiator: .sdkError
                )
            )
        } else {
            log.warning("The SFU rejected a negotiation. Rejoining.")
            var context = stage.context
            context.reconnectionStrategy = .rejoin
            transition(.disconnected(context))
        }
    }
}
