//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
@testable import StreamVideo

/// Stands in for the audio store: records the batches it receives and
/// fails the ones that match `failing`. A batch that matches `holding`
/// suspends until ``release()``.
final class DispatchRecorder: @unchecked Sendable {
    @Atomic private var recorded: [[RTCAudioStore.Namespace.Action]] = []
    @Atomic private var held: CheckedContinuation<Void, Never>?
    @Atomic private var isReleased = false
    private let failing: ([RTCAudioStore.Namespace.Action]) -> Bool
    private let holding: ([RTCAudioStore.Namespace.Action]) -> Bool

    init(
        failing: @escaping ([RTCAudioStore.Namespace.Action]) -> Bool = { _ in false },
        holding: @escaping ([RTCAudioStore.Namespace.Action]) -> Bool = { _ in false }
    ) {
        self.failing = failing
        self.holding = holding
    }

    /// Lets the held batch, and every later one, go on.
    func release() {
        isReleased = true
        held?.resume()
        held = nil
    }

    var batches: [[RTCAudioStore.Namespace.Action]] { recorded }

    func reset() {
        recorded = []
    }

    var dispatch: HLSAudioSession.Dispatch {
        { [self] actions in
            recorded.append(actions)
            if holding(actions.map(unwrapped)), !isReleased {
                await withCheckedContinuation { continuation in
                    if isReleased {
                        continuation.resume()
                    } else {
                        held = continuation
                    }
                }
            }
            if failing(actions.map(unwrapped)) {
                throw ClientError("Failed.")
            }
        }
    }

    /// The action inside `.conditioned`, so a test can match on it.
    private func unwrapped(_ action: RTCAudioStore.Namespace.Action) -> RTCAudioStore.Namespace.Action {
        if case let .conditioned(_, nested) = action { return nested }
        return action
    }
}
