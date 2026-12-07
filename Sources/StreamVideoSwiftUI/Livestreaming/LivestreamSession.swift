//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
import Foundation
import StreamVideo

/// Holds the call that the livestream player renders and its state.
///
/// Replacing `call` publishes the state of the new call.
@MainActor
final class LivestreamSession: ObservableObject {

    private var stateCancellable: AnyCancellable?

    var call: Call {
        didSet {
            objectWillChange.send()
            observeCallState()
        }
    }

    @Published var livestreamState: LivestreamState

    /// Whether the player joined the call and has not left it.
    var isJoined = false

    init(call: Call, livestreamState: LivestreamState) {
        self.call = call
        self.livestreamState = livestreamState
        observeCallState()
    }

    private func observeCallState() {
        stateCancellable = call.state.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
    }
}
