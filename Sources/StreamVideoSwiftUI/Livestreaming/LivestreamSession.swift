//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
import Foundation
import StreamVideo

/// Holds the livestream player's call and state. The call can change.
@MainActor
final class LivestreamSession: ObservableObject {

    private var stateCancellable: AnyCancellable?

    /// The call the player renders.
    var call: Call {
        didSet {
            objectWillChange.send()
            observeCallState()
        }
    }

    /// The state that the player shows.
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
